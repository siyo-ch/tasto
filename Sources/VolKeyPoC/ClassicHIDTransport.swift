import Foundation
@preconcurrency import IOBluetooth

@MainActor
final class ClassicHIDTransport: NSObject, ObservableObject {
    @Published private(set) var isServicePublished = false
    @Published private(set) var serviceHandle: UInt32 = 0
    @Published private(set) var publishedPSM: UInt16 = 0
    @Published private(set) var hostName: String = "—"
    @Published private(set) var hostAddress: String = "—"
    @Published private(set) var bluetoothPoweredOn: Bool = false
    @Published private(set) var currentClassOfDevice: UInt32 = 0
    @Published private(set) var pairedDevices: [PairedClassicDevice] = []

    @Published private(set) var connectedDeviceName: String?
    @Published private(set) var connectedDeviceAddress: String?
    @Published private(set) var isControlChannelOpen = false
    @Published private(set) var isInterruptChannelOpen = false
    @Published private(set) var isConnectingOutgoing = false
    @Published private(set) var connectionFailed = false
    @Published private(set) var lastLatencyMs: Double?

    @Published var profileMode: HIDProfileMode = .pureConsumerRemote

    var isReadyToSend: Bool {
        isControlChannelOpen && isInterruptChannelOpen && interruptChannel != nil
    }

    private let logger: LogStore
    private var sdpRecord: IOBluetoothSDPServiceRecord?
    private var incomingControlNotification: IOBluetoothUserNotification?
    private var incomingInterruptNotification: IOBluetoothUserNotification?
    private var discovering = false
    private var connectionTimeout: DispatchWorkItem?
    private var pendingACL: ACLRequest?
    private static let control = BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl)
    private static let interrupt = BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt)
    private var codRefreshTimer: Timer?
    private var originalClassOfDevice: UInt32 = 0

    private var controlChannel: IOBluetoothL2CAPChannel?
    private var interruptChannel: IOBluetoothL2CAPChannel?
    private var targetDeviceForOutgoing: IOBluetoothDevice?
    private var currentHIDProtocol: UInt8 = 0x01 // 0x00 = Boot, 0x01 = Report

    private var pendingReleaseWorkItem: DispatchWorkItem?
    private let writeQueue = DispatchQueue(label: "com.volkey.hid.write", qos: .userInteractive)

    init(logger: LogStore) {
        self.logger = logger
        super.init()
        refreshHostInfo()
        refreshPairedDevices()
    }

    func refreshHostInfo() {
        guard let hc = IOBluetoothHostController.default() else {
            bluetoothPoweredOn = false
            hostName = "(No HCI Controller)"
            hostAddress = "—"
            logger.log(.hid, "IOBluetoothHostController.default() returned nil")
            return
        }
        hostName = hc.nameAsString() ?? "Unknown Mac"
        hostAddress = hc.addressAsString() ?? "—"
        bluetoothPoweredOn = (hc.powerState == kBluetoothHCIPowerStateON)
        currentClassOfDevice = hc.classOfDevice()
        if originalClassOfDevice == 0 && currentClassOfDevice != 0 {
            originalClassOfDevice = currentClassOfDevice
        }
    }

    func refreshPairedDevices() {
        guard !discovering else { return }
        discovering = true
        Task {
            defer { discovering = false }
            do {
                pairedDevices = try await Task.detached { try VolKeyEntry.pairedDevices() }.value
            } catch {
                logger.log(.hid, "Paired device discovery failed: \(error)")
            }
        }
    }

    func startService() {
        stopService()
        refreshHostInfo()

        guard bluetoothPoweredOn else {
            logger.log(.hid, "Cannot start HID service: Bluetooth controller is powered OFF.")
            return
        }

        // 1. Apply Class of Device (periodic refresh required because macOS caps duration at 30–120s)
        applyClassOfDevice(profileMode.classOfDevice)
        codRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isServicePublished else { return }
                self.applyClassOfDevice(self.profileMode.classOfDevice)
            }
        }

        // 2. Publish SDP Service Record FIRST so bluetoothd creates the L2CAP PSM 0x11 / 0x13 listeners
        let sdpDict = buildHIDServiceDictionary(profile: profileMode)
        guard let record = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: sdpDict) else {
            logger.log(.hid, "ERROR: IOBluetoothSDPServiceRecord.publishedServiceRecord(with:) returned nil!")
            stopService()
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
            stopService()
            return
        }

        let descHex = profileMode.reportDescriptor.map { String(format: "%02X", $0) }.joined(separator: " ")
        logger.log(
            .hid,
            String(
                format: "Published HID SDP OK! handle=0x%08X (ret=%d) primaryPSM=0x%04X (ret=%d) CoD=0x%06X subclass=0x%02X mode=%@",
                handle, hRet, psm, pRet, profileMode.classOfDevice, profileMode.hidSubclass, profileMode.rawValue
            )
        )
        logger.log(.hid, "HID Report Descriptor (\(profileMode.reportDescriptor.count)B): \(descHex)")
    }

    func stopService() {
        disconnectChannels()
        if let record = sdpRecord {
            let ret = record.remove()
            logger.log(.hid, "Removed HID SDP record (handle=0x\(String(format: "%08X", serviceHandle))) -> IOReturn=\(ret)")
            sdpRecord = nil
        }
        cleanupNotificationsAndTimers()
        if originalClassOfDevice != 0, let hc = IOBluetoothHostController.default() {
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
    }

    private func applyClassOfDevice(_ cod: UInt32) {
        guard let hc = IOBluetoothHostController.default() else { return }
        let ret = hc.setClassOfDevice(cod, forTimeInterval: 90)
        currentClassOfDevice = cod
        logger.log(.hid, String(format: "setClassOfDevice(0x%06X, 90s) -> IOReturn=%d", cod, ret))
    }

    // MARK: - Classic HID session

    // A separate target per request prevents a delayed completion from starting
    // another channel pair after a timeout or a switch to BLE.
    @MainActor private final class ACLRequest: NSObject {
        weak var owner: ClassicHIDTransport?

        @objc nonisolated func connectionComplete(_ device: IOBluetoothDevice?, status: IOReturn) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let owner = self.owner, owner.pendingACL === self else { return }
                owner.pendingACL = nil
                guard status == kIOReturnSuccess, let device,
                      device === owner.targetDeviceForOutgoing else {
                    owner.failConnection("ACL failed (\(status))")
                    return
                }
                owner.openChannel(ClassicHIDTransport.control, device: device)
            }
        }
    }

    func connectToPairedDevice(address: String) {
        guard !isConnectingOutgoing, !isReadyToSend else { return }
        if !isServicePublished { startService() }
        guard isServicePublished, let device = IOBluetoothDevice(addressString: address),
              device.isPaired() else {
            logger.log(.hid, "Select a paired device before connecting.")
            return
        }
        disconnectChannels()
        targetDeviceForOutgoing = device
        isConnectingOutgoing = true
        scheduleTimeout()
        let request = ACLRequest()
        request.owner = self
        pendingACL = request
        logger.log(.hid, "Opening Classic ACL for \(device.name ?? address)")
        let result = device.openConnection(request, withPageTimeout: 0x1000, authenticationRequired: false)
        if result != kIOReturnSuccess { failConnection("ACL request failed (\(result))") }
    }

    private func openChannel(_ psm: BluetoothL2CAPPSM, device: IOBluetoothDevice) {
        // Opening L2CAP while the framework sees no ACL can recursively trigger
        // its synchronous baseband retry path. Never call it in that state.
        guard device.isConnected() else {
            failConnection("Classic ACL unavailable before PSM \(psm)")
            return
        }
        var channel: IOBluetoothL2CAPChannel?
        let ret = device.openL2CAPChannelAsync(&channel, withPSM: psm, delegate: self)
        guard ret == kIOReturnSuccess, let channel else {
            failConnection("PSM \(psm) request failed (\(ret))")
            return
        }
        attach(channel)
    }

    private func attach(_ channel: IOBluetoothL2CAPChannel) {
        if channel.psm == Self.control { controlChannel = channel }
        else { interruptChannel = channel }
        // macOS 27 may return a different channel from the one initially
        // configured with the async open's delegate.
        let ret = channel.setDelegate(self)
        guard ret == kIOReturnSuccess else {
            failConnection("PSM \(channel.psm) delegate failed (\(ret))")
            return
        }
        logger.log(.hid, "Attached PSM \(channel.psm) incoming=\(channel.isIncoming())")
    }

    private func scheduleTimeout() {
        connectionTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.failConnection("HID connection timed out")
        }
        connectionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: timeout)
    }

    private func failConnection(_ reason: String) {
        logger.log(.hid, reason)
        disconnectChannels()
        connectionFailed = true
    }

    func disconnectChannels() {
        connectionTimeout?.cancel()
        connectionTimeout = nil
        pendingACL = nil
        pendingReleaseWorkItem?.cancel()
        pendingReleaseWorkItem = nil
        let channels = [interruptChannel, controlChannel].compactMap { $0 }
        interruptChannel = nil
        controlChannel = nil
        targetDeviceForOutgoing = nil
        isConnectingOutgoing = false
        connectionFailed = false
        isControlChannelOpen = false
        isInterruptChannelOpen = false
        connectedDeviceName = nil
        connectedDeviceAddress = nil
        currentHIDProtocol = 1
        lastLatencyMs = nil
        for channel in channels {
            _ = channel.setDelegate(nil)
            _ = channel.close()
        }
    }

    // MARK: - Send HID Consumer Control Command

    func send(_ command: MediaCommand) {
        guard let interrupt = interruptChannel, isReadyToSend else {
            logger.log(.hid, "Cannot send \(command.rawValue): HID Interrupt channel (PSM 0x13) is not open.")
            return
        }

        if let pendingReleaseWorkItem {
            pendingReleaseWorkItem.cancel()
            writeReport([0xA1, 0x01, 0x00], on: interrupt, label: "RELEASE before repeat")
        }

        // HIDP DATA (0xA0) | INPUT (0x01) = 0xA1, Report ID = 0x01, Consumer bitmask
        let pressPacket: [UInt8] = [0xA1, 0x01, command.consumerBitmask]
        writeReport(pressPacket, on: interrupt, label: "PRESS \(command.rawValue)")

        // Release all consumer buttons after 35ms (clean single step on iOS)
        let releaseItem = DispatchWorkItem { [weak self] in
            guard let self, let ch = self.interruptChannel, self.isInterruptChannelOpen else { return }
            self.pendingReleaseWorkItem = nil
            let releasePacket: [UInt8] = [0xA1, 0x01, 0x00]
            self.writeReport(releasePacket, on: ch, label: "RELEASE \(command.rawValue)")
        }
        pendingReleaseWorkItem = releaseItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: releaseItem)
    }

    private func writeReport(_ bytes: [UInt8], on channel: IOBluetoothL2CAPChannel, label: String) {
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        let psm = channel.psm
        logger.log(.hid, "TX PSM 0x\(String(format: "%02X", psm)) [\(label)]: \(hex)")

        writeQueue.async { [weak self] in
            var buf = bytes
            let start = CFAbsoluteTimeGetCurrent()
            let ret: IOReturn = buf.withUnsafeMutableBytes { rawBuf in
                guard let ptr = rawBuf.baseAddress else { return kIOReturnBadArgument }
                return channel.writeSync(ptr, length: UInt16(rawBuf.count))
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            Task { @MainActor [weak self] in
                guard let self, channel === self.controlChannel || channel === self.interruptChannel else { return }
                self.lastLatencyMs = ms
                if ret == kIOReturnSuccess {
                    self.logger.log(.hid, String(format: "Write OK PSM 0x%02X [%@] (%.1f ms)", psm, label, ms))
                } else {
                    self.failConnection(String(format: "Write FAILED [%@] (%@): IOReturn=%d (0x%08X) (%.1f ms)", label, hex, ret, UInt32(bitPattern: ret), ms))
                }
            }
        }
    }

    @objc nonisolated func handleIncomingL2CAPChannel(_ notification: IOBluetoothUserNotification?, channel: IOBluetoothL2CAPChannel?) {
        guard let channel, let notification else { return }
        logger.logAsync(.hid, "Incoming L2CAP notification PSM \(channel.psm)")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isServicePublished, channel.isIncoming(),
                  let device = channel.device, device.isPaired() else { return }
            let control = channel.psm == Self.control
            guard notification === (control ? self.incomingControlNotification : self.incomingInterruptNotification),
                  (control ? self.controlChannel : self.interruptChannel) == nil,
                  self.targetDeviceForOutgoing == nil,
                  let address = device.addressString,
                  self.connectedDeviceAddress == nil || self.connectedDeviceAddress == address else { return }
            self.connectionFailed = false
            self.connectedDeviceAddress = address
            self.scheduleTimeout()
            self.attach(channel)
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
            "0100 - ServiceName": "VolKey Media Remote",
            "0101 - ServiceDescription": "Consumer Control Volume & Media Remote",
            "0102 - ProviderName": "VolKey",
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
            guard let self, channel === self.controlChannel || channel === self.interruptChannel else { return }
            guard error == kIOReturnSuccess, let device = channel.device else {
                self.failConnection("PSM \(channel.psm) open failed (\(error))")
                return
            }
            self.connectedDeviceName = device.name
            self.connectedDeviceAddress = device.addressString
            self.logger.log(.hid, "Open PSM \(channel.psm) MTU=\(channel.outgoingMTU)")
            if channel === self.controlChannel {
                self.isControlChannelOpen = true
                if let target = self.targetDeviceForOutgoing, self.interruptChannel == nil {
                    self.openChannel(Self.interrupt, device: target)
                }
            } else {
                self.isInterruptChannelOpen = true
            }
            if self.isReadyToSend {
                self.connectionTimeout?.cancel()
                self.connectionTimeout = nil
                self.isConnectingOutgoing = false
                self.logger.log(.hid, "HID ready: both channels open")
            }
        }
    }

    nonisolated func l2capChannelClosed(_ l2capChannel: IOBluetoothL2CAPChannel!) {
        guard let channel = l2capChannel else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, channel === self.controlChannel || channel === self.interruptChannel else { return }
            if channel === self.controlChannel { self.controlChannel = nil }
            else { self.interruptChannel = nil }
            self.logger.log(.hid, "Closed PSM \(channel.psm)")
            self.disconnectChannels()
        }
    }

    nonisolated func l2capChannelData(_ l2capChannel: IOBluetoothL2CAPChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let l2capChannel, let dataPointer, dataLength > 0 else { return }
        let psm = l2capChannel.psm
        let bytes = Array(UnsafeBufferPointer(start: dataPointer.assumingMemoryBound(to: UInt8.self), count: dataLength))
        Task { @MainActor [weak self] in
            guard let self, l2capChannel === self.controlChannel || l2capChannel === self.interruptChannel else { return }
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            self.logger.log(.hid, String(format: "RX PSM 0x%02X (%dB): %@", psm, bytes.count, hex))
            guard psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl), let header = bytes.first else { return }
            self.handleHIDControlPacket(header: header, bytes: bytes, channel: l2capChannel)
        }
    }

    private func handleHIDControlPacket(header: UInt8, bytes: [UInt8], channel: IOBluetoothL2CAPChannel) {
        let transType = header & 0xF0
        let param = header & 0x0F

        switch transType {
        case 0x10: // HID_CONTROL
            switch param {
            case 0x00: logger.log(.hid, "HID_CONTROL: NOP")
            case 0x01: logger.log(.hid, "HID_CONTROL: HARD_RESET")
            case 0x02: logger.log(.hid, "HID_CONTROL: SOFT_RESET")
            case 0x03: logger.log(.hid, "HID_CONTROL: SUSPEND")
            case 0x04: logger.log(.hid, "HID_CONTROL: EXIT_SUSPEND")
            case 0x05:
                logger.log(.hid, "HID_CONTROL: VIRTUAL_CABLE_UNPLUG -> closing channels")
                disconnectChannels()
            default:
                logger.log(.hid, String(format: "HID_CONTROL: unknown param 0x%02X", param))
            }
        case 0x40: // GET_REPORT
            // Return idle Consumer Control Input report (Report ID 1, value 0)
            writeReport([0xA1, 0x01, 0x00], on: channel, label: "GET_REPORT_RESP")
        case 0x50: // SET_REPORT
            writeReport([0x00], on: channel, label: "SET_REPORT_ACK")
        case 0x60: // GET_PROTOCOL
            writeReport([0xA0, currentHIDProtocol], on: channel, label: "GET_PROTOCOL_RESP")
        case 0x70: // SET_PROTOCOL
            currentHIDProtocol = param & 0x01
            logger.log(.hid, "SET_PROTOCOL -> \(currentHIDProtocol == 1 ? "Report" : "Boot")")
            writeReport([0x00], on: channel, label: "SET_PROTOCOL_ACK")
        case 0x80: // GET_IDLE
            writeReport([0xA0, 0x00], on: channel, label: "GET_IDLE_RESP")
        case 0x90: // SET_IDLE
            writeReport([0x00], on: channel, label: "SET_IDLE_ACK")
        default:
            logger.log(.hid, String(format: "Unhandled HIDP transaction 0x%02X", header))
            writeReport([0x03], on: channel, label: "HANDSHAKE_UNSUPPORTED")
        }
    }
}
