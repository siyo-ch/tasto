import Foundation
import AppKit
@preconcurrency import IOBluetooth

@MainActor
final class ClassicHIDTransport: NSObject, ObservableObject {
    @Published private(set) var isServicePublished = false
    @Published private(set) var serviceHandle: UInt32 = 0
    @Published private(set) var publishedPSM: UInt16 = 0
    @Published private(set) var hostName: String = "—"
    @Published private(set) var hostAddress: String = "—"
    @Published private(set) var bluetoothPoweredOn: Bool = false {
        didSet {
            if oldValue && !bluetoothPoweredOn {
                invalidateInFlightDiscovery()
            }
        }
    }
    @Published private(set) var hasCheckedBluetooth: Bool = false
    @Published private(set) var currentClassOfDevice: UInt32 = 0
    @Published private(set) var pairedDevices: [PairedClassicDevice] = []
    @Published private(set) var isRefreshingDevices = false
    @Published private(set) var lastRefreshDate: Date?

    /// Per-device live connection snapshots keyed by normalized address.
    @Published private(set) var sessionSnapshots: [String: DeviceSessionSnapshot] = [:]
    /// Ordered list of currently ready-to-send devices (connection order preserved).
    @Published private(set) var connectedDevices: [PairedClassicDevice] = []
    /// Most recent write latency across active devices.
    @Published private(set) var lastLatencyMs: Double?

    @Published var profileMode: HIDProfileMode = .pureConsumerRemote

    // Convenience accessors
    var isReadyToSend: Bool {
        !connectedDevices.isEmpty
    }

    var connectedCount: Int {
        connectedDevices.count
    }

    var isAnyConnecting: Bool {
        sessionSnapshots.values.contains { $0.state.isConnecting }
    }

    func snapshot(for address: String) -> DeviceSessionSnapshot? {
        sessionSnapshots[PairedClassicDevice.normalizeAddress(address)]
    }

    func state(for address: String) -> DeviceConnectionState {
        snapshot(for: address)?.state ?? .disconnected
    }

    func isConnected(address: String) -> Bool {
        state(for: address).isConnected
    }

    func isConnecting(address: String) -> Bool {
        state(for: address).isConnecting
    }

    // MARK: - Per-Device Session State

    @MainActor private final class ACLRequest: NSObject {
        weak var owner: ClassicHIDTransport?
        let sessionKey: String

        init(owner: ClassicHIDTransport, sessionKey: String) {
            self.owner = owner
            self.sessionKey = sessionKey
            super.init()
        }

        @objc nonisolated func connectionComplete(_ device: IOBluetoothDevice?, status: IOReturn) {
            let key = sessionKey
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let owner = self.owner,
                      let session = owner.sessions[key],
                      session.pendingACL === self else { return }
                session.pendingACL = nil
                guard status == kIOReturnSuccess, let device,
                      device === session.targetDeviceForOutgoing else {
                    owner.failConnection(for: key, reason: "ACL failed (\(status))")
                    return
                }
                owner.openChannel(ClassicHIDTransport.control, device: device, for: session)
            }
        }
    }

    @MainActor private final class HIDSession {
        let key: String
        let rawAddress: String
        var name: String
        let createdAt = Date()

        var targetDeviceForOutgoing: IOBluetoothDevice?
        var controlChannel: IOBluetoothL2CAPChannel?
        var interruptChannel: IOBluetoothL2CAPChannel?
        var isControlChannelOpen = false
        var isInterruptChannelOpen = false
        var isConnectingOutgoing = false
        var connectionFailed = false
        var failureReason: String?
        var currentHIDProtocol: UInt8 = 0x01 // 0x00 = Boot, 0x01 = Report
        var lastLatencyMs: Double?

        var connectionTimeout: DispatchWorkItem?
        var pendingACL: ACLRequest?
        var commandQueue: [MediaCommand] = []
        var isDrainingQueue = false
        var pulseWorkItem: DispatchWorkItem?
        let writeQueue: DispatchQueue

        var isReadyToSend: Bool {
            isControlChannelOpen && isInterruptChannelOpen && interruptChannel != nil
        }

        var snapshot: DeviceSessionSnapshot {
            let state: DeviceConnectionState
            if isReadyToSend {
                state = .connected
            } else if isConnectingOutgoing || controlChannel != nil || interruptChannel != nil {
                state = .connecting
            } else if connectionFailed {
                state = .failed(failureReason ?? "Connection failed")
            } else {
                state = .disconnected
            }
            return DeviceSessionSnapshot(
                address: key,
                name: name,
                state: state,
                lastLatencyMs: lastLatencyMs
            )
        }

        init(key: String, rawAddress: String, name: String) {
            self.key = key
            self.rawAddress = rawAddress
            self.name = name
            self.writeQueue = DispatchQueue(label: "com.tasto.hid.write.\(key)", qos: .userInteractive)
        }
    }

    private let logger: LogStore
    private var lifecycle = HIDServiceLifecycleState()
    private var sdpRecord: IOBluetoothSDPServiceRecord?
    private var incomingControlNotification: IOBluetoothUserNotification?
    private var incomingInterruptNotification: IOBluetoothUserNotification?
    private var deviceConnectNotification: IOBluetoothUserNotification?
    private var codRefreshTimer: Timer?
    private var pairingWatchTimer: Timer?
    private var pairingWatchDeadline: Date?
    private var restartTask: Task<Void, Never>?
    private var pendingForcedRefresh = false
    private var pendingRefreshShouldLog = false
    private var refreshGeneration: UInt64 = 0
    private(set) var preferredHydrationAddresses: Set<String> = []
    private var pendingDeviceConnectRefresh: DispatchWorkItem?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var hydratedClassicDevices: [String: IOBluetoothDevice] = [:]
    private var originalClassOfDevice: UInt32 = 0

    private static let control = BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl)
    private static let interrupt = BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt)

    /// Concurrent multi-device Classic HID sessions keyed by normalized Bluetooth address.
    private var sessions: [String: HIDSession] = [:]

    init(logger: LogStore) {
        self.logger = logger
        super.init()
        installSystemLifecycleObservers()
    }

    isolated deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Bluetooth Power & Sleep/Wake Lifecycle Observers

    private func installSystemLifecycleObservers() {
        let nc = NotificationCenter.default
        let powerOffName = NSNotification.Name.IOBluetoothHostControllerPoweredOff
        let powerOnName = NSNotification.Name.IOBluetoothHostControllerPoweredOn

        lifecycleObservers.append(
            nc.addObserver(forName: powerOffName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleBluetoothPowerChanged(isOn: false, source: "HCI notification")
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: powerOnName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleBluetoothPowerChanged(isOn: true, source: "HCI notification")
                }
            }
        )

        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemWillSleep()
                }
            }
        )
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemDidWake()
                }
            }
        )
    }

    private func handleBluetoothPowerChanged(isOn: Bool, source: String) {
        bluetoothPoweredOn = isOn
        let action = lifecycle.bluetoothPowerDidChange(isOn: isOn)
        if !isOn {
            logger.log(.hid, "Bluetooth controller powered OFF (\(source)); clearing sessions and waiting for power-on.")
        } else {
            logger.log(.hid, "Bluetooth controller powered ON (\(source)).")
        }
        applyLifecycleAction(action)
    }

    private func handleSystemWillSleep() {
        invalidateInFlightDiscovery()
        // Sleep can interrupt a pending retry even when there is no published record to tear down.
        restartTask?.cancel()
        restartTask = nil
        let action = lifecycle.systemWillSleep()
        if case .teardown = action {
            logger.log(.hid, "System entering sleep — pausing HID SDP service cleanly.")
        }
        applyLifecycleAction(action)
    }

    private func handleSystemDidWake() {
        refreshHostInfo(checkRecovery: false)
        logger.log(.hid, "System woke from sleep (Bluetooth \(bluetoothPoweredOn ? "ON" : "OFF")).")
        let action = lifecycle.systemDidWake(bluetoothPoweredOn: bluetoothPoweredOn)
        applyLifecycleAction(action)
    }

    private func applyLifecycleAction(_ action: HIDServiceLifecycleAction) {
        switch action {
        case .none:
            break
        case .publishNow:
            restartTask?.cancel()
            restartTask = nil
            publishServiceNow(reason: nil)
        case .schedulePublish(let delay, let reason):
            scheduleServicePublish(after: delay, reason: reason)
        case .teardown(let removeSDPRecord, let restoreCoD):
            restartTask?.cancel()
            restartTask = nil
            teardownPublishedService(removeSDPRecord: removeSDPRecord, restoreCoD: restoreCoD)
        case .refreshPairedDevices:
            refreshPairedDevices(force: true)
        }
    }

    private func scheduleServicePublish(after delay: TimeInterval, reason: String) {
        restartTask?.cancel()
        logger.log(.hid, String(format: "Scheduling HID SDP republish in %.1fs (%@).", delay, reason))
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.restartTask = nil
            self.lifecycle.beginScheduledPublish()
            self.refreshHostInfo(checkRecovery: false)
            guard self.bluetoothPoweredOn else {
                let action = self.lifecycle.bluetoothPowerDidChange(isOn: false)
                self.applyLifecycleAction(action)
                return
            }
            guard self.lifecycle.desiredActive, !self.lifecycle.isSystemSleeping else { return }
            self.publishServiceNow(reason: reason)
        }
    }

    // MARK: - Host & Paired Discovery

    func refreshHostInfo(checkRecovery: Bool = true) {
        hasCheckedBluetooth = true
        guard let hc = IOBluetoothHostController.default() else {
            bluetoothPoweredOn = false
            hostName = "(No HCI Controller)"
            hostAddress = "—"
            logger.log(.hid, "IOBluetoothHostController.default() returned nil")
            if checkRecovery {
                applyLifecycleAction(lifecycle.bluetoothPowerDidChange(isOn: false))
            }
            return
        }
        hostName = hc.nameAsString() ?? "Unknown Mac"
        hostAddress = hc.addressAsString() ?? "—"
        let poweredOn = (hc.powerState == kBluetoothHCIPowerStateON)
        bluetoothPoweredOn = poweredOn
        currentClassOfDevice = hc.classOfDevice()
        if originalClassOfDevice == 0 && currentClassOfDevice != 0 {
            originalClassOfDevice = currentClassOfDevice
        }
        if checkRecovery {
            let action = lifecycle.bluetoothPowerDidChange(isOn: poweredOn)
            applyLifecycleAction(action)
        }
    }

    /// Polls paired devices briefly after opening macOS Bluetooth Settings so newly-paired phones/tablets
    /// are discovered and hydrated in Classic Bluetooth even while Tasto stays in the background.
    func beginPairingWatch(duration: TimeInterval = 60.0) {
        pairingWatchDeadline = Date().addingTimeInterval(duration)
        if pairingWatchTimer == nil {
            logger.log(.hid, "Started pairing watch (\(Int(duration))s) for newly-paired devices.")
            pairingWatchTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let deadline = self.pairingWatchDeadline, Date() > deadline {
                        self.stopPairingWatch()
                        return
                    }
                    guard self.bluetoothPoweredOn else { return }
                    self.refreshPairedDevices(force: true)
                }
            }
        }
        refreshPairedDevices(force: true)
    }

    func stopPairingWatch() {
        pairingWatchTimer?.invalidate()
        pairingWatchTimer = nil
        pairingWatchDeadline = nil
    }

    func updatePreferredHydrationAddresses(_ addresses: [String]) {
        preferredHydrationAddresses = Set(addresses.map(PairedClassicDevice.normalizeAddress))
    }

    private func invalidateInFlightDiscovery() {
        refreshGeneration &+= 1
    }

    func refreshPairedDevices(logResult: Bool = false, force: Bool = false) {
        refreshHostInfo()
        if isRefreshingDevices {
            if force {
                pendingForcedRefresh = true
                if logResult { pendingRefreshShouldLog = true }
            }
            return
        }
        if !force, let last = lastRefreshDate, Date().timeIntervalSince(last) < 2.0 {
            return
        }
        isRefreshingDevices = true
        let generation = refreshGeneration
        Task {
            defer {
                isRefreshingDevices = false
                if pendingForcedRefresh {
                    let shouldLog = pendingRefreshShouldLog
                    pendingForcedRefresh = false
                    pendingRefreshShouldLog = false
                    refreshPairedDevices(logResult: shouldLog, force: true)
                }
            }
            do {
                let devices = try await Task.detached { try TastoEntry.pairedDevices() }.value
                pairedDevices = devices
                lastRefreshDate = Date()
                syncPublishedSnapshots()

                guard generation == refreshGeneration else {
                    if !lifecycle.isSystemSleeping && bluetoothPoweredOn {
                        pendingForcedRefresh = true
                        if logResult { pendingRefreshShouldLog = true }
                    }
                    return
                }
                // A pending publish tears down the peer cache and forces its own discovery.
                if !lifecycle.isSystemSleeping, !lifecycle.isPublishScheduled {
                    let activeKeys = Set(devices.map(\.id))
                    hydratedClassicDevices = hydratedClassicDevices.filter { activeKeys.contains($0.key) }
                    let toHydrate = lifecycle.recordDiscoveredPairedDevices(
                        devices,
                        preferredAddresses: preferredHydrationAddresses,
                        canHydrate: bluetoothPoweredOn
                    )
                    if !toHydrate.isEmpty {
                        hydrateClassicPeers(toHydrate)
                    }
                }
                if logResult {
                    logger.log(.hid, "Refreshed paired Bluetooth devices (\(devices.count) found).")
                }
            } catch {
                logger.log(.hid, "Paired device discovery failed: \(error)")
            }
        }
    }

    /// Hydrates newly-paired Classic peers via `IOBluetoothDevice(addressString:)` (Classic-only lookup)
    /// without invoking in-process `IOBluetoothDevice.pairedDevices()`, so macOS 27 `CBClassicManager`
    /// recognizes incoming HID L2CAP channels from freshly paired phones/tablets.
    private func hydrateClassicPeers(_ devices: [PairedClassicDevice]) {
        guard bluetoothPoweredOn else { return }
        var hydratedNames: [String] = []
        for device in devices {
            if let btDevice = IOBluetoothDevice(addressString: device.address) {
                hydratedClassicDevices[device.id] = btDevice
                hydratedNames.append(device.name)
            }
        }
        if !hydratedNames.isEmpty {
            logger.log(.hid, "Hydrated Classic peer cache for: \(hydratedNames.joined(separator: ", ")).")
        }
    }

    // MARK: - SDP Service Lifecycle

    func startService() {
        refreshHostInfo(checkRecovery: false)
        let action = lifecycle.requestStart(bluetoothPoweredOn: bluetoothPoweredOn)
        guard bluetoothPoweredOn else {
            teardownPublishedService(removeSDPRecord: false, restoreCoD: false)
            logger.log(.hid, "Bluetooth controller is powered OFF — HID service will auto-publish when Bluetooth turns ON.")
            return
        }
        applyLifecycleAction(action)
    }

    private func publishServiceNow(reason: String?) {
        teardownPublishedService(removeSDPRecord: true, restoreCoD: false)
        refreshHostInfo(checkRecovery: false)

        guard bluetoothPoweredOn else {
            logger.log(.hid, "Cannot publish HID service: Bluetooth controller is powered OFF.")
            return
        }

        if let reason {
            logger.log(.hid, "Republishing HID SDP service (\(reason))…")
        }

        // 1. Apply Class of Device (periodic refresh required because macOS caps duration at 30–120s)
        applyClassOfDevice(profileMode.classOfDevice)
        codRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshHostInfo(checkRecovery: true)
                guard self.isServicePublished, self.bluetoothPoweredOn else { return }
                self.applyClassOfDevice(self.profileMode.classOfDevice)
            }
        }

        // 2. Publish SDP Service Record FIRST so bluetoothd creates the L2CAP PSM 0x11 / 0x13 listeners
        let sdpDict = buildHIDServiceDictionary(profile: profileMode)
        guard let record = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: sdpDict) else {
            logger.log(.hid, "ERROR: IOBluetoothSDPServiceRecord.publishedServiceRecord(with:) returned nil!")
            teardownPublishedService(removeSDPRecord: false, restoreCoD: false)
            applyLifecycleAction(lifecycle.didPublish(succeeded: false))
            return
        }

        var handle: BluetoothSDPServiceRecordHandle = 0
        var psm: BluetoothL2CAPPSM = 0
        let hRet = record.getHandle(&handle)
        let pRet = record.getL2CAPPSM(&psm)

        self.sdpRecord = record
        self.serviceHandle = handle
        self.publishedPSM = psm
        self.isServicePublished = true

        // Restrict incoming claims to HID. A wildcard also matches our outgoing channels.
        incomingControlNotification = IOBluetoothL2CAPChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(handleIncomingL2CAPChannel(_:channel:)),
            withPSM: Self.control,
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        incomingInterruptNotification = IOBluetoothL2CAPChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(handleIncomingL2CAPChannel(_:channel:)),
            withPSM: Self.interrupt,
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        guard incomingControlNotification != nil, incomingInterruptNotification != nil else {
            logger.log(.hid, "Could not register both HID listeners.")
            teardownPublishedService(removeSDPRecord: true, restoreCoD: false)
            applyLifecycleAction(lifecycle.didPublish(succeeded: false))
            return
        }

        deviceConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleBluetoothDeviceConnected(_:device:))
        )

        let descHex = profileMode.reportDescriptor.map { String(format: "%02X", $0) }.joined(separator: " ")
        logger.log(
            .hid,
            String(
                format: "Published HID SDP OK! handle=0x%08X (ret=%d) primaryPSM=0x%04X (ret=%d) CoD=0x%06X subclass=0x%02X mode=%@",
                handle, hRet, psm, pRet, profileMode.classOfDevice, profileMode.hidSubclass, profileMode.rawValue
            )
        )
        logger.log(.hid, "HID Report Descriptor (\(profileMode.reportDescriptor.count)B): \(descHex)")
        applyLifecycleAction(lifecycle.didPublish(succeeded: true))
    }

    func stopService() {
        stopPairingWatch()
        restartTask?.cancel()
        restartTask = nil

        let action = lifecycle.requestStop()
        if case .teardown(let removeSDPRecord, let restoreCoD) = action {
            teardownPublishedService(removeSDPRecord: removeSDPRecord, restoreCoD: restoreCoD)
        } else {
            teardownPublishedService(removeSDPRecord: sdpRecord != nil, restoreCoD: originalClassOfDevice != 0)
        }
    }

    private func teardownPublishedService(removeSDPRecord: Bool, restoreCoD: Bool) {
        invalidateInFlightDiscovery()
        pendingDeviceConnectRefresh?.cancel()
        pendingDeviceConnectRefresh = nil
        disconnectAll()
        if let record = sdpRecord {
            if removeSDPRecord {
                let ret = record.remove()
                logger.log(.hid, "Removed HID SDP record (handle=0x\(String(format: "%08X", serviceHandle))) -> IOReturn=\(ret)")
            }
            sdpRecord = nil
        }
        cleanupNotificationsAndTimers()
        hydratedClassicDevices.removeAll()
        if restoreCoD, originalClassOfDevice != 0, let hc = IOBluetoothHostController.default(),
           hc.powerState == kBluetoothHCIPowerStateON {
            _ = hc.setClassOfDevice(originalClassOfDevice, forTimeInterval: 30)
        }
        isServicePublished = false
        serviceHandle = 0
        publishedPSM = 0
    }

    private func cleanupNotificationsAndTimers() {
        codRefreshTimer?.invalidate()
        codRefreshTimer = nil
        incomingControlNotification?.unregister()
        incomingControlNotification = nil
        incomingInterruptNotification?.unregister()
        incomingInterruptNotification = nil
        deviceConnectNotification?.unregister()
        deviceConnectNotification = nil
    }

    private func applyClassOfDevice(_ cod: UInt32) {
        guard let hc = IOBluetoothHostController.default() else { return }
        let ret = hc.setClassOfDevice(cod, forTimeInterval: 90)
        currentClassOfDevice = cod
        logger.log(.hid, String(format: "setClassOfDevice(0x%06X, 90s) -> IOReturn=%d", cod, ret))
    }

    @objc nonisolated func handleBluetoothDeviceConnected(_ notification: IOBluetoothUserNotification?, device: IOBluetoothDevice?) {
        guard notification != nil else { return }
        let rawAddress = device?.addressString
        let normalizedKey = rawAddress.map(PairedClassicDevice.normalizeAddress)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.bluetoothPoweredOn else { return }
            guard notification === self.deviceConnectNotification else { return }
            if let key = normalizedKey, self.pairedDevices.contains(where: { $0.id == key }) {
                return
            }
            // A device not yet in our paired list connected ACL (e.g., freshly paired in System Settings).
            // Refresh immediately and once more shortly after pairing completes so its Classic peer is hydrated.
            self.refreshPairedDevices(force: true)
            self.pendingDeviceConnectRefresh?.cancel()
            let followUp = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, notification === self.deviceConnectNotification else { return }
                    self.refreshPairedDevices(force: true)
                }
            }
            self.pendingDeviceConnectRefresh = followUp
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: followUp)
        }
    }

    // MARK: - Multi-Device Classic HID Session Management

    func connectToPairedDevice(address: String) {
        refreshHostInfo()
        guard bluetoothPoweredOn else {
            logger.log(.hid, "Cannot connect to \(address): Bluetooth controller is powered OFF.")
            return
        }
        let key = PairedClassicDevice.normalizeAddress(address)
        if let existing = sessions[key], existing.isConnectingOutgoing || existing.isReadyToSend {
            return
        }
        if !isServicePublished { startService() }
        guard isServicePublished,
              let device = IOBluetoothDevice(addressString: address),
              device.isPaired() else {
            logger.log(.hid, "Select a paired device before connecting (\(address)).")
            return
        }

        // Clean up only this device's prior state; keep all other devices connected!
        teardownSession(for: key, keepFailedState: false)

        let displayName = pairedDevices.first(where: { $0.id == key })?.name ?? device.name ?? address
        let session = HIDSession(key: key, rawAddress: device.addressString ?? address, name: displayName)
        session.targetDeviceForOutgoing = device
        session.isConnectingOutgoing = true
        sessions[key] = session

        scheduleTimeout(for: session)
        let request = ACLRequest(owner: self, sessionKey: key)
        session.pendingACL = request
        syncPublishedSnapshots()

        logger.log(.hid, "[\(displayName)] Opening Classic ACL (\(key))")
        let result = device.openConnection(request, withPageTimeout: 0x1000, authenticationRequired: false)
        if result != kIOReturnSuccess {
            failConnection(for: key, reason: "ACL request failed (\(result))")
        }
    }

    func disconnectDevice(address: String) {
        let key = PairedClassicDevice.normalizeAddress(address)
        teardownSession(for: key, keepFailedState: false)
        syncPublishedSnapshots()
    }

    func disconnectAll() {
        let keys = Array(sessions.keys)
        for key in keys {
            teardownSession(for: key, keepFailedState: false)
        }
        lastLatencyMs = nil
        syncPublishedSnapshots()
    }

    private func openChannel(_ psm: BluetoothL2CAPPSM, device: IOBluetoothDevice, for session: HIDSession) {
        // Opening L2CAP while the framework sees no ACL can recursively trigger
        // its synchronous baseband retry path. Never call it in that state.
        guard device.isConnected() else {
            failConnection(for: session.key, reason: "Classic ACL unavailable before PSM \(psm)")
            return
        }
        var channel: IOBluetoothL2CAPChannel?
        let ret = device.openL2CAPChannelAsync(&channel, withPSM: psm, delegate: self)
        guard ret == kIOReturnSuccess, let channel else {
            failConnection(for: session.key, reason: "PSM \(psm) request failed (\(ret))")
            return
        }
        attach(channel, to: session)
    }

    private func attach(_ channel: IOBluetoothL2CAPChannel, to session: HIDSession) {
        if channel.psm == Self.control {
            session.controlChannel = channel
        } else {
            session.interruptChannel = channel
        }
        // macOS 27 may return a different channel from the one initially
        // configured with the async open's delegate.
        let ret = channel.setDelegate(self)
        guard ret == kIOReturnSuccess else {
            failConnection(for: session.key, reason: "PSM \(channel.psm) delegate failed (\(ret))")
            return
        }
        logger.log(.hid, "[\(session.name)] Attached PSM \(channel.psm) incoming=\(channel.isIncoming())")
        syncPublishedSnapshots()
    }

    private func scheduleTimeout(for session: HIDSession) {
        session.connectionTimeout?.cancel()
        let key = session.key
        let timeout = DispatchWorkItem { [weak self] in
            self?.failConnection(for: key, reason: "HID connection timed out")
        }
        session.connectionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: timeout)
    }

    private func failConnection(for key: String, reason: String) {
        let name = sessions[key]?.name ?? key
        logger.log(.hid, "[\(name)] \(reason)")
        teardownSession(for: key, keepFailedState: true, failureReason: reason)
        syncPublishedSnapshots()
    }

    private func teardownSession(for key: String, keepFailedState: Bool, failureReason: String? = nil) {
        guard let session = sessions[key] else { return }
        session.connectionTimeout?.cancel()
        session.connectionTimeout = nil
        session.pendingACL = nil
        session.pulseWorkItem?.cancel()
        session.pulseWorkItem = nil
        session.commandQueue.removeAll()
        session.isDrainingQueue = false

        let channels = [session.interruptChannel, session.controlChannel].compactMap { $0 }
        session.interruptChannel = nil
        session.controlChannel = nil
        session.targetDeviceForOutgoing = nil
        session.isConnectingOutgoing = false
        session.isControlChannelOpen = false
        session.isInterruptChannelOpen = false
        session.currentHIDProtocol = 1
        session.lastLatencyMs = nil

        if keepFailedState {
            session.connectionFailed = true
            session.failureReason = failureReason
        } else {
            session.connectionFailed = false
            session.failureReason = nil
            sessions.removeValue(forKey: key)
        }

        for channel in channels {
            _ = channel.setDelegate(nil)
            _ = channel.close()
        }
    }

    private func session(for channel: IOBluetoothL2CAPChannel) -> HIDSession? {
        sessions.values.first { $0.controlChannel === channel || $0.interruptChannel === channel }
    }

    private func syncPublishedSnapshots() {
        var snaps: [String: DeviceSessionSnapshot] = [:]
        for (key, session) in sessions {
            snaps[key] = session.snapshot
        }
        sessionSnapshots = snaps

        connectedDevices = sessions.values
            .filter { $0.isReadyToSend }
            .sorted { $0.createdAt < $1.createdAt }
            .map { session in
                PairedClassicDevice(address: session.rawAddress, name: session.name)
            }

        if connectedDevices.isEmpty {
            lastLatencyMs = nil
        }
    }

    // MARK: - Send HID Consumer Control Command (Single or Multi-Device Broadcast)

    @discardableResult
    func send(_ command: MediaCommand, to addresses: [String]) -> [String] {
        var delivered: [String] = []
        for addr in addresses {
            let key = PairedClassicDevice.normalizeAddress(addr)
            guard let session = sessions[key], session.isReadyToSend else { continue }
            send(command, to: session)
            delivered.append(key)
        }
        if delivered.isEmpty {
            logger.log(.hid, "Cannot send \(command.rawValue): no targeted HID Interrupt channel (PSM 0x13) is open.")
        }
        return delivered
    }

    private static let hidPressDuration: TimeInterval = 0.028
    private static let hidReleaseGap: TimeInterval = 0.032
    private static let maxQueuedVolumeSteps = 12

    private func send(_ command: MediaCommand, to session: HIDSession) {
        guard session.isReadyToSend else { return }

        // Drop opposite-direction queued volume steps so direction reversal feels instant.
        if command == .volumeUp {
            session.commandQueue.removeAll { $0 == .volumeDown }
        } else if command == .volumeDown {
            session.commandQueue.removeAll { $0 == .volumeUp }
        } else if command == .mute {
            session.commandQueue.removeAll { $0 == .volumeUp || $0 == .volumeDown }
        }

        if command == .volumeUp || command == .volumeDown {
            let queuedSame = session.commandQueue.filter { $0 == command }.count
            guard queuedSame < Self.maxQueuedVolumeSteps else { return }
        }

        session.commandQueue.append(command)
        if !session.isDrainingQueue {
            drainNextCommand(for: session.key)
        }
    }

    private func drainNextCommand(for key: String) {
        guard let session = sessions[key],
              let interrupt = session.interruptChannel,
              session.isReadyToSend else {
            sessions[key]?.isDrainingQueue = false
            sessions[key]?.commandQueue.removeAll()
            return
        }

        guard !session.commandQueue.isEmpty else {
            session.isDrainingQueue = false
            return
        }

        session.isDrainingQueue = true
        let command = session.commandQueue.removeFirst()

        // HIDP DATA (0xA0) | INPUT (0x01) = 0xA1, Report ID = 0x01, Consumer bitmask
        let pressPacket: [UInt8] = [0xA1, 0x01, command.consumerBitmask]
        writeReport(pressPacket, on: interrupt, session: session, label: "PRESS \(command.rawValue)")

        // Hold PRESS for 28ms, then send RELEASE and wait 32ms before the next PRESS so iOS/Android
        // always sees a distinct 0 -> 1 rising edge across Bluetooth ACL intervals (critical for knobs).
        let releaseWork = DispatchWorkItem { [weak self] in
            guard let self,
                  let liveSession = self.sessions[key],
                  let ch = liveSession.interruptChannel,
                  liveSession.isInterruptChannelOpen else { return }

            let releasePacket: [UInt8] = [0xA1, 0x01, 0x00]
            self.writeReport(releasePacket, on: ch, session: liveSession, label: "RELEASE \(command.rawValue)")

            let nextWork = DispatchWorkItem { [weak self] in
                guard let self, let s = self.sessions[key] else { return }
                s.pulseWorkItem = nil
                self.drainNextCommand(for: key)
            }
            liveSession.pulseWorkItem = nextWork
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hidReleaseGap, execute: nextWork)
        }
        session.pulseWorkItem = releaseWork
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hidPressDuration, execute: releaseWork)
    }

    private func writeReport(
        _ bytes: [UInt8],
        on channel: IOBluetoothL2CAPChannel,
        session: HIDSession,
        label: String
    ) {
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        let psm = channel.psm
        let sessionKey = session.key
        let deviceLabel = session.name
        logger.log(.hid, "[\(deviceLabel)] TX PSM 0x\(String(format: "%02X", psm)) [\(label)]: \(hex)")

        session.writeQueue.async { [weak self] in
            var buf = bytes
            let start = CFAbsoluteTimeGetCurrent()
            let ret: IOReturn = buf.withUnsafeMutableBytes { rawBuf in
                guard let ptr = rawBuf.baseAddress else { return kIOReturnBadArgument }
                return channel.writeSync(ptr, length: UInt16(rawBuf.count))
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            Task { @MainActor [weak self] in
                guard let self,
                      let liveSession = self.sessions[sessionKey],
                      channel === liveSession.controlChannel || channel === liveSession.interruptChannel else { return }
                liveSession.lastLatencyMs = ms
                self.lastLatencyMs = ms
                self.syncPublishedSnapshots()
                if ret == kIOReturnSuccess {
                    self.logger.log(.hid, String(format: "[%@] Write OK PSM 0x%02X [%@] (%.1f ms)", deviceLabel, psm, label, ms))
                } else {
                    self.failConnection(
                        for: sessionKey,
                        reason: String(format: "Write FAILED [%@] (%@): IOReturn=%d (0x%08X) (%.1f ms)", label, hex, ret, UInt32(bitPattern: ret), ms)
                    )
                }
            }
        }
    }

    // MARK: - Incoming L2CAP Notification

    @objc nonisolated func handleIncomingL2CAPChannel(_ notification: IOBluetoothUserNotification?, channel: IOBluetoothL2CAPChannel?) {
        guard let channel, let notification else { return }
        logger.logAsync(.hid, "Incoming L2CAP notification PSM \(channel.psm)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isServicePublished else {
                self.logger.log(.hid, "Ignored incoming PSM \(channel.psm): HID service is not published.")
                return
            }
            guard channel.isIncoming() else { return }
            let control = channel.psm == Self.control
            guard notification === (control ? self.incomingControlNotification : self.incomingInterruptNotification) else { return }
            guard let device = channel.device, let rawAddress = device.addressString, !rawAddress.isEmpty else {
                self.logger.log(.hid, "Incoming PSM \(channel.psm) missing device/address; refreshing paired peers.")
                self.refreshPairedDevices(force: true)
                return
            }

            let key = PairedClassicDevice.normalizeAddress(rawAddress)
            let known = self.pairedDevices.first(where: { $0.id == key })
            guard device.isPaired() || known != nil else {
                self.logger.log(.hid, "Ignored incoming PSM \(channel.psm) from unpaired peer (\(key)); refreshing paired peers.")
                self.refreshPairedDevices(force: true)
                return
            }

            self.hydratedClassicDevices[key] = device

            let session: HIDSession
            if let existing = self.sessions[key] {
                guard existing.targetDeviceForOutgoing == nil,
                      (control ? existing.controlChannel : existing.interruptChannel) == nil else { return }
                existing.connectionFailed = false
                existing.failureReason = nil
                session = existing
            } else {
                let displayName = known?.name ?? device.name ?? rawAddress
                session = HIDSession(key: key, rawAddress: rawAddress, name: displayName)
                self.sessions[key] = session
                if known == nil {
                    self.refreshPairedDevices(force: true)
                }
            }

            self.scheduleTimeout(for: session)
            self.attach(channel, to: session)
        }
    }

    // MARK: - SDP Service Dictionary Builder

    private func buildHIDServiceDictionary(profile: HIDProfileMode) -> [String: Any] {
        func uint8Elem(_ v: UInt8) -> [String: Any] {
            ["DataElementType": 1, "DataElementSize": 1, "DataElementValue": NSNumber(value: v)]
        }
        func uint16Elem(_ v: UInt16) -> [String: Any] {
            ["DataElementType": 1, "DataElementSize": 2, "DataElementValue": NSNumber(value: v)]
        }
        func boolElem(_ v: Bool) -> [String: Any] {
            ["DataElementType": 5, "DataElementSize": 1, "DataElementValue": NSNumber(value: v)]
        }
        func uuid16Elem(_ v: UInt16) -> [String: Any] {
            ["DataElementType": 3, "DataElementSize": 2, "DataElementValue": Data([UInt8(v >> 8), UInt8(v & 0xFF)])]
        }

        let rawDescriptor = profile.reportDescriptor

        return [
            "0001 - ServiceClassIDList": [uuid16Elem(0x1124)],
            "0004 - ProtocolDescriptorList": [
                [uuid16Elem(0x0100), uint16Elem(0x0011)],
                [uuid16Elem(0x0011)]
            ],
            "0005 - BrowseGroupList": [uuid16Elem(0x1002)],
            "0006 - LanguageBaseAttributeIDList": [uint16Elem(0x656E), uint16Elem(0x006A), uint16Elem(0x0100)],
            "0009 - BluetoothProfileDescriptorList": [
                [uuid16Elem(0x1124), uint16Elem(0x0100)]
            ],
            "000D - AdditionalProtocolDescriptorLists": [
                [
                    [uuid16Elem(0x0100), uint16Elem(0x0013)],
                    [uuid16Elem(0x0011)]
                ]
            ],
            "0100 - ServiceName": "Tasto Media Remote",
            "0101 - ServiceDescription": "Consumer Control Volume & Media Remote",
            "0102 - ProviderName": "Tasto",
            "0200 - HIDDeviceReleaseNumber": uint16Elem(0x0100),
            "0201 - HIDParserVersion": uint16Elem(0x0111),
            "0202 - HIDDeviceSubclass": uint8Elem(profile.hidSubclass),
            "0203 - HIDCountryCode": uint8Elem(0x00),
            "0204 - HIDVirtualCable": boolElem(true),
            "0205 - HIDReconnectInitiate": boolElem(true),
            "0206 - HIDDescriptorList": [
                [
                    uint8Elem(0x22),
                    [
                        "DataElementType": 4,
                        "DataElementSize": rawDescriptor.count,
                        "DataElementValue": rawDescriptor
                    ] as [String: Any]
                ]
            ],
            "0207 - HIDLANGIDBaseList": [
                [uint16Elem(0x0409), uint16Elem(0x0100)]
            ],
            "0208 - HIDSDPDisable": boolElem(false),
            "0209 - HIDBatteryPower": boolElem(false),
            "020A - HIDRemoteWake": boolElem(true),
            "020B - HIDProfileVersion": uint16Elem(0x0100),
            "020C - HIDSupervisionTimeout": uint16Elem(0x0C80),
            "020D - HIDNormallyConnectable": boolElem(true),
            "020E - HIDBootDevice": boolElem(false)
        ]
    }
}

// MARK: - IOBluetoothL2CAPChannelDelegate

extension ClassicHIDTransport: IOBluetoothL2CAPChannelDelegate {
    nonisolated func l2capChannelOpenComplete(_ l2capChannel: IOBluetoothL2CAPChannel!, status error: IOReturn) {
        guard let channel = l2capChannel else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let session = self.session(for: channel) else { return }
            guard error == kIOReturnSuccess, let device = channel.device else {
                self.failConnection(for: session.key, reason: "PSM \(channel.psm) open failed (\(error))")
                return
            }
            if let liveName = device.name, !liveName.isEmpty {
                session.name = liveName
            }
            self.logger.log(.hid, "[\(session.name)] Open PSM \(channel.psm) MTU=\(channel.outgoingMTU)")
            if channel === session.controlChannel {
                session.isControlChannelOpen = true
                if let target = session.targetDeviceForOutgoing, session.interruptChannel == nil {
                    self.openChannel(Self.interrupt, device: target, for: session)
                }
            } else {
                session.isInterruptChannelOpen = true
            }
            if session.isReadyToSend {
                session.connectionTimeout?.cancel()
                session.connectionTimeout = nil
                session.isConnectingOutgoing = false
                self.logger.log(.hid, "[\(session.name)] HID ready: both channels open (active sessions: \(self.sessions.values.filter(\.isReadyToSend).count))")
            }
            self.syncPublishedSnapshots()
        }
    }

    nonisolated func l2capChannelClosed(_ l2capChannel: IOBluetoothL2CAPChannel!) {
        guard let channel = l2capChannel else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let session = self.session(for: channel) else { return }
            if channel === session.controlChannel { session.controlChannel = nil }
            else { session.interruptChannel = nil }
            self.logger.log(.hid, "[\(session.name)] Closed PSM \(channel.psm)")
            self.teardownSession(for: session.key, keepFailedState: false)
            self.syncPublishedSnapshots()
        }
    }

    nonisolated func l2capChannelData(_ l2capChannel: IOBluetoothL2CAPChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let l2capChannel, let dataPointer, dataLength > 0 else { return }
        let psm = l2capChannel.psm
        let bytes = Array(UnsafeBufferPointer(start: dataPointer.assumingMemoryBound(to: UInt8.self), count: dataLength))
        Task { @MainActor [weak self] in
            guard let self, let session = self.session(for: l2capChannel) else { return }
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            self.logger.log(.hid, String(format: "[%@] RX PSM 0x%02X (%dB): %@", session.name, psm, bytes.count, hex))
            guard psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl), let header = bytes.first else { return }
            self.handleHIDControlPacket(header: header, bytes: bytes, channel: l2capChannel, session: session)
        }
    }

    private func handleHIDControlPacket(
        header: UInt8,
        bytes: [UInt8],
        channel: IOBluetoothL2CAPChannel,
        session: HIDSession
    ) {
        let transType = header & 0xF0
        let param = header & 0x0F

        switch transType {
        case 0x10: // HID_CONTROL
            switch param {
            case 0x00: logger.log(.hid, "[\(session.name)] HID_CONTROL: NOP")
            case 0x01: logger.log(.hid, "[\(session.name)] HID_CONTROL: HARD_RESET")
            case 0x02: logger.log(.hid, "[\(session.name)] HID_CONTROL: SOFT_RESET")
            case 0x03: logger.log(.hid, "[\(session.name)] HID_CONTROL: SUSPEND")
            case 0x04: logger.log(.hid, "[\(session.name)] HID_CONTROL: EXIT_SUSPEND")
            case 0x05:
                logger.log(.hid, "[\(session.name)] HID_CONTROL: VIRTUAL_CABLE_UNPLUG -> closing session")
                disconnectDevice(address: session.key)
            default:
                logger.log(.hid, String(format: "[%@] HID_CONTROL: unknown param 0x%02X", session.name, param))
            }
        case 0x40: // GET_REPORT
            writeReport([0xA1, 0x01, 0x00], on: channel, session: session, label: "GET_REPORT_RESP")
        case 0x50: // SET_REPORT
            writeReport([0x00], on: channel, session: session, label: "SET_REPORT_ACK")
        case 0x60: // GET_PROTOCOL
            writeReport([0xA0, session.currentHIDProtocol], on: channel, session: session, label: "GET_PROTOCOL_RESP")
        case 0x70: // SET_PROTOCOL
            session.currentHIDProtocol = param & 0x01
            logger.log(.hid, "[\(session.name)] SET_PROTOCOL -> \(session.currentHIDProtocol == 1 ? "Report" : "Boot")")
            writeReport([0x00], on: channel, session: session, label: "SET_PROTOCOL_ACK")
        case 0x80: // GET_IDLE
            writeReport([0xA0, 0x00], on: channel, session: session, label: "GET_IDLE_RESP")
        case 0x90: // SET_IDLE
            writeReport([0x00], on: channel, session: session, label: "SET_IDLE_ACK")
        default:
            logger.log(.hid, String(format: "[%@] Unhandled HIDP transaction 0x%02X", session.name, header))
            writeReport([0x03], on: channel, session: session, label: "HANDSHAKE_UNSUPPORTED")
        }
    }
}
