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
    @Published private(set) var lastLatencyMs: Double?

    @Published var profileMode: HIDProfileMode = .pureConsumerRemote

    var isReadyToSend: Bool {
        isInterruptChannelOpen && interruptChannel != nil
    }

    private let logger: LogStore
    private var sdpRecord: IOBluetoothSDPServiceRecord?
    private var incomingControlNotification: IOBluetoothUserNotification?
    private var incomingInterruptNotification: IOBluetoothUserNotification?
    private var aclConnectNotification: IOBluetoothUserNotification?
    private var codRefreshTimer: Timer?
    private var originalClassOfDevice: UInt32 = 0

    private var controlChannel: IOBluetoothL2CAPChannel?
    private var interruptChannel: IOBluetoothL2CAPChannel?
    private var targetDeviceForOutgoing: IOBluetoothDevice?
    private var currentHIDProtocol: UInt8 = 0x01 // 0x00 = Boot, 0x01 = Report

    private var writeTimestamps: [Int: CFAbsoluteTime] = [:]
    private var nextWriteToken: Int = 1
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
        let raw = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        pairedDevices = raw.map { dev in
            PairedClassicDevice(
                address: dev.addressString ?? "unknown",
                name: dev.name ?? "(Unnamed Device)",
                isConnected: dev.isConnected(),
                isPaired: dev.isPaired()
            )
        }.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func startService() {
        stopService()
        refreshHostInfo()

        guard bluetoothPoweredOn else {
            logger.log(.hid, "Cannot start HID service: Bluetooth controller is powered OFF.")
            return
        }

        // 1. Register incoming L2CAP notifications for PSM 0x0011 (Control) and 0x0013 (Interrupt)
        incomingControlNotification = IOBluetoothL2CAPChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(handleIncomingL2CAPChannel(_:channel:)),
            withPSM: BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl),
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        incomingInterruptNotification = IOBluetoothL2CAPChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(handleIncomingL2CAPChannel(_:channel:)),
            withPSM: BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt),
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming
        )
        aclConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleACLDeviceConnected(_:device:))
        )

        logger.log(
            .hid,
            "L2CAP incoming listeners registered — PSM 0x11: \(incomingControlNotification != nil ? "OK" : "FAIL"), PSM 0x13: \(incomingInterruptNotification != nil ? "OK" : "FAIL")"
        )

        // 2. Apply Class of Device (periodic refresh required because macOS caps duration at 30–120s)
        applyClassOfDevice(profileMode.classOfDevice)
        codRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isServicePublished else { return }
                self.applyClassOfDevice(self.profileMode.classOfDevice)
            }
        }

        // 3. Publish SDP Service Record for Classic Bluetooth HID (0x1124)
        let sdpDict = buildHIDServiceDictionary(profile: profileMode)
        guard let record = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: sdpDict) else {
            logger.log(.hid, "ERROR: IOBluetoothSDPServiceRecord.publishedServiceRecord(with:) returned nil!")
            cleanupNotificationsAndTimers()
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
        aclConnectNotification?.unregister()
        aclConnectNotification = nil
    }

    private func applyClassOfDevice(_ cod: UInt32) {
        guard let hc = IOBluetoothHostController.default() else { return }
        let ret = hc.setClassOfDevice(cod, forTimeInterval: 90)
        currentClassOfDevice = cod
        logger.log(.hid, String(format: "setClassOfDevice(0x%06X, 90s) -> IOReturn=%d", cod, ret))
    }

    // MARK: - Outgoing Reconnect to Paired Device

    func connectToPairedDevice(address: String) {
        guard !isConnectingOutgoing else {
            logger.log(.hid, "Outgoing connect already in progress; ignoring duplicate click.")
            return
        }
        if !isServicePublished {
            startService()
        }
        guard let device = IOBluetoothDevice(addressString: address) else {
            logger.log(.hid, "Could not instantiate IOBluetoothDevice for \(address)")
            return
        }

        // NOTE: Do NOT use openL2CAPChannelAsync on macOS 27 when baseband is closed —
        // IOBluetooth has an internal 3s infinite retry loop in -[IOBluetoothL2CAPChannel connectionComplete:status:]
        // that causes repeated Bluetooth pairing popups. Instead run a single-shot synchronous open on a worker queue.
        isConnectingOutgoing = true
        let devName = device.name ?? address
        let devAddr = device.addressString ?? address
        logger.log(.hid, "Single-shot outgoing HID connect to \(devName) [\(devAddr)]...")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if !device.isConnected() {
                let aclRet = device.openConnection(nil, withPageTimeout: 6000, authenticationRequired: false)
                if aclRet != kIOReturnSuccess {
                    Task { @MainActor [weak self] in
                        self?.isConnectingOutgoing = false
                        self?.logger.log(.hid, String(format: "ACL connect failed (%d / 0x%08X). Open Mac Bluetooth Settings & pair FROM iPhone instead.", aclRet, UInt32(bitPattern: aclRet)))
                    }
                    return
                }
            }

            var ctrlCh: IOBluetoothL2CAPChannel?
            let ctrlRet = device.openL2CAPChannelSync(&ctrlCh, withPSM: BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl), delegate: self)
            guard ctrlRet == kIOReturnSuccess, let ctrlCh else {
                _ = device.closeConnection()
                Task { @MainActor [weak self] in
                    self?.isConnectingOutgoing = false
                    self?.logger.log(.hid, String(format: "Outgoing PSM 0x11 rejected/timed out (%d). iPhone has not cached this Mac as HID yet — forget Mac on iPhone, open Mac Bluetooth Settings, then pair FROM iPhone.", ctrlRet))
                }
                return
            }

            var intrCh: IOBluetoothL2CAPChannel?
            let intrRet = device.openL2CAPChannelSync(&intrCh, withPSM: BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt), delegate: self)
            guard intrRet == kIOReturnSuccess, let intrCh else {
                _ = ctrlCh.close()
                _ = device.closeConnection()
                Task { @MainActor [weak self] in
                    self?.isConnectingOutgoing = false
                    self?.logger.log(.hid, String(format: "Outgoing PSM 0x13 failed (%d).", intrRet))
                }
                return
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnectingOutgoing = false
                self.controlChannel = ctrlCh
                self.interruptChannel = intrCh
                self.isControlChannelOpen = true
                self.isInterruptChannelOpen = true
                self.connectedDeviceName = devName
                self.connectedDeviceAddress = devAddr
                self.logger.log(.hid, "Outgoing HID L2CAP 0x11 + 0x13 OPEN & READY with \(devName)!")
                self.refreshPairedDevices()
            }
        }
    }

    func disconnectChannels() {
        pendingReleaseWorkItem?.cancel()
        pendingReleaseWorkItem = nil

        if let ch = interruptChannel {
            _ = ch.close()
            interruptChannel = nil
        }
        if let ch = controlChannel {
            _ = ch.close()
            controlChannel = nil
        }
        targetDeviceForOutgoing = nil
        isControlChannelOpen = false
        isInterruptChannelOpen = false
        connectedDeviceName = nil
        connectedDeviceAddress = nil
    }

    // MARK: - Send HID Consumer Control Command

    func send(_ command: MediaCommand) {
        guard let interrupt = interruptChannel, isInterruptChannelOpen else {
            logger.log(.hid, "Cannot send \(command.rawValue): HID Interrupt channel (PSM 0x13) is not open.")
            return
        }

        pendingReleaseWorkItem?.cancel()

        // HIDP DATA (0xA0) | INPUT (0x01) = 0xA1, Report ID = 0x01, Consumer bitmask
        let pressPacket: [UInt8] = [0xA1, 0x01, command.consumerBitmask]
        let sentOK = writeReport(pressPacket, on: interrupt, label: "PRESS \(command.rawValue)")
        guard sentOK else { return }

        // Release all consumer buttons after 35ms (clean single step on iOS)
        let releaseItem = DispatchWorkItem { [weak self] in
            guard let self, let ch = self.interruptChannel, self.isInterruptChannelOpen else { return }
            let releasePacket: [UInt8] = [0xA1, 0x01, 0x00]
            _ = self.writeReport(releasePacket, on: ch, label: "RELEASE \(command.rawValue)")
        }
        pendingReleaseWorkItem = releaseItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: releaseItem)
    }

    private func writeReport(_ bytes: [UInt8], on channel: IOBluetoothL2CAPChannel, label: String) -> Bool {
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
                guard let self else { return }
                self.lastLatencyMs = ms
                if ret == kIOReturnSuccess {
                    self.logger.log(.hid, String(format: "Write OK PSM 0x%02X [%@] (%.1f ms)", psm, label, ms))
                } else {
                    self.logger.log(.hid, String(format: "Write FAILED [%@] (%@): IOReturn=%d (0x%08X) (%.1f ms)", label, hex, ret, UInt32(bitPattern: ret), ms))
                }
            }
        }
        return true
    }

    // MARK: - Objective-C Callbacks (Incoming Connections — invoked on IOBluetooth background XPC queue!)

    @objc nonisolated private func handleACLDeviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let name = device.name ?? "(Unnamed)"
        let addr = device.addressString ?? "?"
        let paired = device.isPaired()
        DispatchQueue.main.async { [weak self] in
            self?.logger.log(.hid, "Baseband ACL connected: \(name) [\(addr)] paired=\(paired)")
        }
    }

    @objc nonisolated private func handleIncomingL2CAPChannel(_ notification: IOBluetoothUserNotification, channel: IOBluetoothL2CAPChannel) {
        let psm = channel.psm
        let devName = channel.device?.name ?? "(Unknown)"
        let devAddr = channel.device?.addressString ?? "?"
        let incoming = channel.isIncoming()

        // CRITICAL: Register delegate immediately so L2CAP configuration completes!
        let delRet = channel.setDelegate(self)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.logger.log(.hid, String(format: "Incoming L2CAP channel! PSM=0x%04X from %@ [%@] incoming=%@ setDelegate=%d", psm, devName, devAddr, incoming ? "YES" : "NO", delRet))

            self.connectedDeviceName = devName
            self.connectedDeviceAddress = devAddr

            if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl) {
                self.controlChannel = channel
                self.isControlChannelOpen = true
            } else if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt) {
                self.interruptChannel = channel
                self.isInterruptChannelOpen = true
                self.logger.log(.hid, "HID Interrupt channel READY! You can now send Volume / Media commands.")
            }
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
        let psm = l2capChannel.psm
        let devName = l2capChannel.device?.name ?? "(Unknown)"
        let devAddr = l2capChannel.device?.addressString ?? "?"

        Task { @MainActor [weak self] in
            guard let self else { return }
            if error != kIOReturnSuccess {
                self.logger.log(
                    .hid,
                    String(
                        format: "l2capChannelOpenComplete FAILED PSM=0x%04X (%@): IOReturn=%d (0x%08X). Tip: If iPhone was paired before starting VolKey, Forget this Mac on iPhone and re-pair.",
                        psm, devName, error, UInt32(bitPattern: error)
                    )
                )
                if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl) {
                    self.controlChannel = nil
                    self.isControlChannelOpen = false
                } else if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt) {
                    self.interruptChannel = nil
                    self.isInterruptChannelOpen = false
                }
                return
            }

            self.connectedDeviceName = devName
            self.connectedDeviceAddress = devAddr
            self.logger.log(.hid, String(format: "l2capChannelOpenComplete OK! PSM=0x%04X (%@ [%@]) outMTU=%d", psm, devName, devAddr, l2capChannel.outgoingMTU))

            if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl) {
                self.controlChannel = l2capChannel
                self.isControlChannelOpen = true
                // If this was an outgoing connect and Interrupt isn't open yet, open PSM 0x0013 next!
                if let dev = self.targetDeviceForOutgoing, !self.isInterruptChannelOpen {
                    self.logger.log(.hid, "Control channel (0x11) open; now opening Interrupt channel (0x13)...")
                    var intCh: IOBluetoothL2CAPChannel?
                    let ret = dev.openL2CAPChannelAsync(&intCh, withPSM: BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt), delegate: self)
                    if ret == kIOReturnSuccess, let intCh {
                        self.interruptChannel = intCh
                    } else {
                        self.logger.log(.hid, String(format: "openL2CAPChannelAsync(0x0013) failed: IOReturn=%d (0x%08X)", ret, UInt32(bitPattern: ret)))
                    }
                }
            } else if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt) {
                self.interruptChannel = l2capChannel
                self.isInterruptChannelOpen = true
                self.targetDeviceForOutgoing = nil
                self.logger.log(.hid, "HID Interrupt channel (0x13) OPEN & READY!")
            }
        }
    }

    nonisolated func l2capChannelClosed(_ l2capChannel: IOBluetoothL2CAPChannel!) {
        let psm = l2capChannel.psm
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logger.log(.hid, String(format: "L2CAP channel CLOSED: PSM=0x%04X", psm))
            if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl) {
                self.controlChannel = nil
                self.isControlChannelOpen = false
            } else if psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDInterrupt) {
                self.interruptChannel = nil
                self.isInterruptChannelOpen = false
            }
            if !self.isControlChannelOpen && !self.isInterruptChannelOpen {
                self.connectedDeviceName = nil
                self.connectedDeviceAddress = nil
            }
        }
    }

    nonisolated func l2capChannelData(_ l2capChannel: IOBluetoothL2CAPChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let psm = l2capChannel.psm
        let bytes = Array(UnsafeBufferPointer(start: dataPointer.assumingMemoryBound(to: UInt8.self), count: dataLength))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            self.logger.log(.hid, String(format: "RX PSM 0x%02X (%dB): %@", psm, bytes.count, hex))
            guard psm == BluetoothL2CAPPSM(kBluetoothL2CAPPSMHIDControl), let header = bytes.first else { return }
            self.handleHIDControlPacket(header: header, bytes: bytes, channel: l2capChannel)
        }
    }

    nonisolated func l2capChannelWriteComplete(_ l2capChannel: IOBluetoothL2CAPChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        let psm = l2capChannel.psm
        let token = Int(bitPattern: refcon)
        let now = CFAbsoluteTimeGetCurrent()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let start = self.writeTimestamps.removeValue(forKey: token) {
                let ms = (now - start) * 1000.0
                self.lastLatencyMs = ms
                if error == kIOReturnSuccess {
                    self.logger.log(.hid, String(format: "Write ACK PSM 0x%02X OK (%.1f ms)", psm, ms))
                } else {
                    self.logger.log(.hid, String(format: "Write ACK PSM 0x%02X ERROR=%d (0x%08X) (%.1f ms)", psm, error, UInt32(bitPattern: error), ms))
                }
            }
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
            _ = writeReport([0xA1, 0x01, 0x00], on: channel, label: "GET_REPORT_RESP")
        case 0x50: // SET_REPORT
            _ = writeReport([0x00], on: channel, label: "SET_REPORT_ACK")
        case 0x60: // GET_PROTOCOL
            _ = writeReport([0xA0, currentHIDProtocol], on: channel, label: "GET_PROTOCOL_RESP")
        case 0x70: // SET_PROTOCOL
            currentHIDProtocol = param & 0x01
            logger.log(.hid, "SET_PROTOCOL -> \(currentHIDProtocol == 1 ? "Report" : "Boot")")
            _ = writeReport([0x00], on: channel, label: "SET_PROTOCOL_ACK")
        case 0x80: // GET_IDLE
            _ = writeReport([0xA0, 0x00], on: channel, label: "GET_IDLE_RESP")
        case 0x90: // SET_IDLE
            _ = writeReport([0x00], on: channel, label: "SET_IDLE_ACK")
        default:
            logger.log(.hid, String(format: "Unhandled HIDP transaction 0x%02X", header))
            _ = writeReport([0x03], on: channel, label: "HANDSHAKE_UNSUPPORTED")
        }
    }
}
