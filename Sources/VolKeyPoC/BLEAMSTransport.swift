import Foundation
@preconcurrency import CoreBluetooth

@MainActor
final class BLEAMSTransport: NSObject, ObservableObject {
    // Official Apple Media Service (AMS) UUIDs
    nonisolated static let amsServiceUUID        = CBUUID(string: "89D3502B-0F36-433A-8EF4-C502AD55F8DC")
    nonisolated static let amsRemoteCommandUUID  = CBUUID(string: "9B3C81D8-57B1-4A8A-B8DF-0E56F7CA51C2")
    nonisolated static let amsEntityUpdateUUID   = CBUUID(string: "2F7CABCE-808D-411F-9A0C-BB92BA96C102")
    nonisolated static let amsEntityAttrUUID     = CBUUID(string: "C6B2F38C-23AB-46D8-A6AB-A3A870BBD5D7")

    // Custom pairing-trigger GATT service (encryption-required read prompts iOS BLE pairing)
    nonisolated static let pairingServiceUUID    = CBUUID(string: "E8A10001-6B7D-4C2B-9A1F-2E3D4C5B6A70")
    nonisolated static let pairingCharUUID       = CBUUID(string: "E8A10002-6B7D-4C2B-9A1F-2E3D4C5B6A70")

    // Standard Heart Rate Service (0x180D) for Apple Watch Settings -> Bluetooth -> Health Devices experiment
    nonisolated static let heartRateServiceUUID  = CBUUID(string: "180D")
    nonisolated static let heartRateMeasUUID     = CBUUID(string: "2A37")

    @Published private(set) var centralStateText: String = "Unknown"
    @Published private(set) var peripheralStateText: String = "Unknown"
    @Published private(set) var authorizationText: String = "Unknown"

    @Published private(set) var isAdvertising = false
    @Published private(set) var isScanning = false
    @Published private(set) var connectedPeerName: String?
    @Published private(set) var connectedPeerID: UUID?
    @Published private(set) var isAMSReady = false
    @Published private(set) var lastLatencyMs: Double?
    @Published private(set) var mediaState = AMSMediaState()
    @Published private(set) var discoveredPeers: [DiscoveredBLEPeer] = []
    @Published private(set) var lastFeedbackMessage: String?

    /// When enabled, also advertises Heart Rate Service (0x180D) so Apple Watch's
    /// Settings -> Bluetooth -> Health Devices can discover & bond with this Mac.
    @Published var enableWatchHeartRateExperiment = false

    var isReadyToSend: Bool {
        isAMSReady && activePeripheral?.state == .connected && remoteCommandChar != nil
    }

    private let logger: LogStore
    private var centralManager: CBCentralManager!
    private var peripheralManager: CBPeripheralManager!

    private var discoveredPeripheralMap: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var remoteCommandChar: CBCharacteristic?
    private var entityUpdateChar: CBCharacteristic?
    private var entityAttrChar: CBCharacteristic?

    private var pendingCommandStart: CFAbsoluteTime?
    private var pendingCommandLabel: String?
    private var servicesAddedCount = 0
    private var expectedServicesToAdd = 0
    private var wantAdvertisingWhenPoweredOn = false

    init(logger: LogStore) {
        self.logger = logger
        super.init()
        updateAuthorizationText()
        centralManager = CBCentralManager(delegate: self, queue: nil)
        peripheralManager = CBPeripheralManager(delegate: self, queue: nil)
    }

    func updateAuthorizationText() {
        switch CBManager.authorization {
        case .notDetermined: authorizationText = "Not Determined"
        case .restricted:    authorizationText = "Restricted"
        case .denied:        authorizationText = "Denied"
        case .allowedAlways: authorizationText = "Allowed Always"
        @unknown default:    authorizationText = "Unknown(\(CBManager.authorization.rawValue))"
        }
    }

    // MARK: - BLE Peripheral Advertising (iPhone / Apple Watch connects here)

    func startAdvertising() {
        wantAdvertisingWhenPoweredOn = true
        guard peripheralManager.state == .poweredOn else {
            logger.log(.ams, "Waiting for CBPeripheralManager poweredOn before advertising (current: \(peripheralStateText))...")
            return
        }

        stopAdvertising()
        peripheralManager.removeAllServices()
        servicesAddedCount = 0

        let pairingService = CBMutableService(type: Self.pairingServiceUUID, primary: true)
        let pairingChar = CBMutableCharacteristic(
            type: Self.pairingCharUUID,
            properties: [.read, .notify],
            value: nil,
            permissions: [.readEncryptionRequired]
        )
        pairingService.characteristics = [pairingChar]

        if enableWatchHeartRateExperiment {
            expectedServicesToAdd = 2
            let hrsService = CBMutableService(type: Self.heartRateServiceUUID, primary: true)
            let hrsChar = CBMutableCharacteristic(
                type: Self.heartRateMeasUUID,
                properties: [.read, .notify],
                value: nil,
                permissions: [.readEncryptionRequired]
            )
            hrsService.characteristics = [hrsChar]
            peripheralManager.add(pairingService)
            peripheralManager.add(hrsService)
            logger.log(.ams, "Publishing custom pairing GATT + Watch Experimental Heart Rate (0x180D)...")
        } else {
            expectedServicesToAdd = 1
            peripheralManager.add(pairingService)
            logger.log(.ams, "Publishing custom pairing GATT (E8A10001...) with encryption-required characteristic...")
        }
    }

    private func beginAdvertisementPacket() {
        var advData: [String: Any] = [
            CBAdvertisementDataLocalNameKey: enableWatchHeartRateExperiment ? "VolKey Watch" : "VolKey BLE",
            CBAdvertisementDataSolicitedServiceUUIDsKey: [Self.amsServiceUUID]
        ]
        // Keep primary 31-byte BLE ADV_IND uncluttered so 128-bit AMS Service Solicitation (18B)
        // fits directly in the primary packet! Only add 16-bit 0x180D (4B) in Watch mode.
        if enableWatchHeartRateExperiment {
            advData[CBAdvertisementDataServiceUUIDsKey] = [Self.heartRateServiceUUID]
        }
        peripheralManager.startAdvertising(advData)
    }

    func stopAdvertising() {
        wantAdvertisingWhenPoweredOn = false
        if peripheralManager.isAdvertising {
            peripheralManager.stopAdvertising()
        }
        isAdvertising = false
    }

    // MARK: - BLE Central Discovery & AMS Connection

    func probeConnectedAMSPeers() {
        guard centralManager.state == .poweredOn else {
            lastFeedbackMessage = "蓝牙 Central 尚未就绪（\(centralStateText)）"
            logger.log(.ams, "CBCentralManager not powered on (\(centralStateText)).")
            return
        }
        let connected = centralManager.retrieveConnectedPeripherals(withServices: [Self.amsServiceUUID])
        logger.log(.ams, "retrieveConnectedPeripherals(withServices: [AMS]) -> found \(connected.count) peer(s)")
        for p in connected {
            logger.log(.ams, "  AMS peer: \(p.name ?? "(Unnamed)") id=\(p.identifier.uuidString) state=\(p.state.rawValue)")
            discoveredPeripheralMap[p.identifier] = p
        }
        if let first = connected.first {
            lastFeedbackMessage = "发现已连 AMS 设备：\(first.name ?? first.identifier.uuidString)，正在连接…"
            connect(to: first)
        } else {
            lastFeedbackMessage = "当前暂无已建立的 AMS 连接（0 台）。可点「扫描附近 BLE」或去 iPhone 蓝牙点 VolKey BLE。"
        }
    }

    func toggleScan() {
        if isScanning {
            stopScan()
        } else {
            startScan()
        }
    }

    func startScan() {
        guard centralManager.state == .poweredOn else {
            lastFeedbackMessage = "无法扫描：蓝牙状态为 \(centralStateText)"
            logger.log(.ams, "Cannot scan: CBCentralManager is \(centralStateText).")
            return
        }
        discoveredPeers.removeAll()
        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        isScanning = true
        lastFeedbackMessage = "正在扫描附近可连接的 BLE 设备…"
        logger.log(.ams, "Scanning nearby BLE peripherals (unfiltered)...")
    }

    func stopScan() {
        centralManager.stopScan()
        isScanning = false
        lastFeedbackMessage = "已停止扫描（共发现 \(discoveredPeers.count) 台附近设备）"
        logger.log(.ams, "Stopped BLE scan.")
    }

    func connectToPeer(id: UUID) {
        if let existing = discoveredPeripheralMap[id] {
            connect(to: existing)
            return
        }
        let retrieved = centralManager.retrievePeripherals(withIdentifiers: [id])
        if let p = retrieved.first {
            discoveredPeripheralMap[id] = p
            connect(to: p)
        } else {
            logger.log(.ams, "No CBPeripheral found for UUID \(id.uuidString)")
        }
    }

    private func attachCentralToIncomingPeer(identifier: UUID) {
        logger.log(.ams, "Incoming BLE central interacted (id=\(identifier.uuidString)); attempting dual-role GATT client attach for AMS...")
        let peers = centralManager.retrievePeripherals(withIdentifiers: [identifier])
        if let peer = peers.first {
            discoveredPeripheralMap[identifier] = peer
            connect(to: peer)
        } else {
            logger.log(.ams, "retrievePeripherals(withIdentifiers:) empty; falling back to retrieveConnectedPeripherals(AMS)...")
            probeConnectedAMSPeers()
        }
    }

    private func connect(to peripheral: CBPeripheral) {
        if isScanning {
            stopScan()
        }
        activePeripheral = peripheral
        peripheral.delegate = self
        connectedPeerName = peripheral.name ?? "BLE Peer"
        connectedPeerID = peripheral.identifier
        logger.log(.ams, "Connecting CBCentralManager to \(peripheral.name ?? "(Unnamed)") [\(peripheral.identifier.uuidString)]...")
        centralManager.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
        ])
    }

    func disconnect() {
        if let p = activePeripheral {
            centralManager.cancelPeripheralConnection(p)
        }
        resetConnectionState()
    }

    private func resetConnectionState() {
        activePeripheral = nil
        remoteCommandChar = nil
        entityUpdateChar = nil
        entityAttrChar = nil
        isAMSReady = false
        connectedPeerName = nil
        connectedPeerID = nil
        mediaState = AMSMediaState()
    }

    // MARK: - Send AMS Remote Command

    func send(_ command: MediaCommand) {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected,
              let rcChar = remoteCommandChar else {
            logger.log(.ams, "Cannot send \(command.rawValue): AMS Remote Command characteristic is not ready.")
            return
        }
        guard let opcode = command.amsCommandID else {
            logger.log(.ams, "AMS protocol has no native opcode for '\(command.rawValue)' (AMS supports Volume Up/Down, Play/Pause, Next/Prev).")
            return
        }

        let payload = Data([opcode])
        pendingCommandStart = CFAbsoluteTimeGetCurrent()
        pendingCommandLabel = command.rawValue
        logger.log(.ams, String(format: "TX AMS Remote Command [%@]: 0x%02X", command.rawValue, opcode))
        peripheral.writeValue(payload, for: rcChar, type: .withResponse)
    }

    func refreshAMSState() {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected,
              let euChar = entityUpdateChar else {
            logger.log(.ams, "Cannot subscribe/refresh AMS Entity Updates: not connected.")
            return
        }
        // Entity 0 (Player): Attr 0 = Name, 1 = PlaybackInfo, 2 = Volume
        let playerSub = Data([0x00, 0x00, 0x01, 0x02])
        // Entity 2 (Track): Attr 0 = Artist, 1 = Album, 2 = Title
        let trackSub = Data([0x02, 0x00, 0x01, 0x02])
        peripheral.writeValue(playerSub, for: euChar, type: .withResponse)
        peripheral.writeValue(trackSub, for: euChar, type: .withResponse)
        logger.log(.ams, "Subscribed to AMS Player (Name/State/Volume) and Track (Artist/Title) Entity Updates.")
    }

    // MARK: - Helpers

    private static func stateDescription(_ state: CBManagerState) -> String {
        switch state {
        case .unknown:      return "Unknown"
        case .resetting:    return "Resetting"
        case .unsupported:  return "Unsupported"
        case .unauthorized: return "Unauthorized"
        case .poweredOff:   return "Powered Off"
        case .poweredOn:    return "Powered On"
        @unknown default:   return "State(\(state.rawValue))"
        }
    }

    private func parseAMSEntityUpdate(_ data: Data) {
        guard data.count >= 3 else { return }
        let entityID = data[0]
        let attrID = data[1]
        let flags = data[2]
        let valueData = data.subdata(in: 3..<data.count)
        let valueStr = String(data: valueData, encoding: .utf8) ?? valueData.map { String(format: "%02X", $0) }.joined(separator: " ")

        switch (entityID, attrID) {
        case (0, 0): // Player Name
            mediaState.playerName = valueStr.isEmpty ? "—" : valueStr
        case (0, 1): // PlaybackInfo: "state,rate,elapsed"
            let parts = valueStr.split(separator: ",")
            if let first = parts.first {
                switch first {
                case "0": mediaState.playbackState = "Paused"
                case "1": mediaState.playbackState = "Playing"
                case "2": mediaState.playbackState = "Rewinding"
                case "3": mediaState.playbackState = "FastForwarding"
                default:  mediaState.playbackState = String(first)
                }
            }
        case (0, 2): // Volume float "0.0"..."1.0"
            if let v = Float(valueStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
                mediaState.volume = v
                logger.log(.ams, String(format: "AMS Live Volume Update: %.0f%% (raw='%@')", v * 100.0, valueStr))
                return
            }
        case (2, 0): // Track Artist
            mediaState.trackArtist = valueStr.isEmpty ? "—" : valueStr
        case (2, 2): // Track Title
            mediaState.trackTitle = valueStr.isEmpty ? "—" : valueStr
        default:
            break
        }
        logger.log(.ams, "AMS EntityUpdate(entity=\(entityID), attr=\(attrID), flags=\(flags)): \"\(valueStr)\"")
    }

    private func parseAMSSupportedCommands(_ data: Data) {
        let names: [UInt8: String] = [
            0: "Play", 1: "Pause", 2: "TogglePlayPause", 3: "Next", 4: "Prev",
            5: "Vol+", 6: "Vol-", 7: "Repeat", 8: "Shuffle", 9: "SkipFwd", 10: "SkipBack"
        ]
        let list = data.map { names[$0] ?? "0x\(String(format: "%02X", $0))" }
        mediaState.supportedCommands = list
        logger.log(.ams, "AMS Supported Commands: [\(list.joined(separator: ", "))]")
    }
}

// MARK: - CBPeripheralManagerDelegate

extension BLEAMSTransport: CBPeripheralManagerDelegate {
    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let state = peripheral.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.peripheralStateText = Self.stateDescription(state)
            self.updateAuthorizationText()
            self.logger.log(.ams, "CBPeripheralManager state -> \(self.peripheralStateText) (auth=\(self.authorizationText))")
            if state == .poweredOn && self.wantAdvertisingWhenPoweredOn && !self.isAdvertising {
                self.startAdvertising()
            }
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        let uuidStr = service.uuid.uuidString
        let errDesc = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errDesc {
                self.logger.log(.ams, "didAdd service \(uuidStr) ERROR: \(errDesc)")
                return
            }
            self.servicesAddedCount += 1
            self.logger.log(.ams, "Added GATT service \(uuidStr) (\(self.servicesAddedCount)/\(self.expectedServicesToAdd))")
            if self.servicesAddedCount >= self.expectedServicesToAdd {
                self.beginAdvertisementPacket()
            }
        }
    }

    nonisolated func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        let errDesc = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errDesc {
                self.isAdvertising = false
                self.logger.log(.ams, "startAdvertising ERROR: \(errDesc)")
            } else {
                self.isAdvertising = true
                let mode = self.enableWatchHeartRateExperiment ? "Watch Health Device (0x180D + AMS solicitation)" : "Custom Pairing + AMS solicitation"
                self.logger.log(.ams, "BLE Peripheral advertising started [\(mode)]!")
            }
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let peerID = central.identifier
        let charUUID = characteristic.uuid.uuidString
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logger.log(.ams, "Central subscribed to \(charUUID)! peerID=\(peerID.uuidString)")
            self.attachCentralToIncomingPeer(identifier: peerID)
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let peerID = request.central.identifier
        let charUUID = request.characteristic.uuid
        let responseValue = (charUUID == Self.heartRateMeasUUID) ? Data([0x00, 72]) : Data([0x01])
        request.value = responseValue
        peripheral.respond(to: request, withResult: .success)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logger.log(.ams, "Central read \(charUUID.uuidString) (encrypted pairing succeeded!), peerID=\(peerID.uuidString)")
            self.attachCentralToIncomingPeer(identifier: peerID)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEAMSTransport: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.centralStateText = Self.stateDescription(state)
            self.updateAuthorizationText()
            self.logger.log(.ams, "CBCentralManager state -> \(self.centralStateText)")
            if state == .poweredOn {
                self.probeConnectedAMSPeers()
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = peripheral.name ?? localName ?? "(Unnamed BLE)"
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true
        let svcUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let rssiVal = RSSI.intValue
        // In Bluetooth Core Spec, RSSI == 127 (0x7F) means "RSSI unavailable", NOT +127 dBm!
        guard rssiVal != 127 && rssiVal < 0 else { return }
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let isAppleDevice = (mfgData?.count ?? 0) >= 2 && mfgData![0] == 0x4C && mfgData![1] == 0x00

        // Show named peripherals OR strong nearby connectable Apple devices (e.g. iPhone/Watch Continuity)
        let hasName = (peripheral.name != nil || localName != nil)
        guard connectable && (hasName || (isAppleDevice && rssiVal > -62)) else { return }
        let displayName = hasName ? name : "Nearby Apple BLE (\(id.uuidString.prefix(6)))"

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.discoveredPeripheralMap[id] = peripheral
            let peer = DiscoveredBLEPeer(
                identifier: id,
                name: displayName,
                rssi: rssiVal,
                isConnectable: connectable,
                advertisedServices: svcUUIDs
            )
            if let idx = self.discoveredPeers.firstIndex(where: { $0.identifier == id }) {
                self.discoveredPeers[idx] = peer
            } else {
                self.discoveredPeers.append(peer)
            }
            self.discoveredPeers.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let name = peripheral.name ?? "(Unnamed)"
        let id = peripheral.identifier
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.connectedPeerName = name
            self.connectedPeerID = id
            self.logger.log(.ams, "Connected to BLE peer \(name) [\(id.uuidString)]. Discovering ALL GATT services (looking for AMS 89D3502B...)...")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let err = error?.localizedDescription ?? "unknown error"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logger.log(.ams, "Failed to connect to BLE peer \(peripheral.name ?? peripheral.identifier.uuidString): \(err)")
            self.resetConnectionState()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let err = error?.localizedDescription ?? "clean disconnect"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logger.log(.ams, "Disconnected from BLE peer \(peripheral.name ?? peripheral.identifier.uuidString): \(err)")
            self.resetConnectionState()
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEAMSTransport: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let err = error?.localizedDescription
        let services = peripheral.services ?? []
        let serviceUUIDs = services.map { $0.uuid.uuidString }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let err {
                self.logger.log(.ams, "didDiscoverServices ERROR: \(err)")
                return
            }
            self.logger.log(.ams, "Discovered \(services.count) GATT service(s): [\(serviceUUIDs.joined(separator: ", "))]")

            if let amsService = services.first(where: { $0.uuid == Self.amsServiceUUID }) {
                self.lastFeedbackMessage = "已发现 Apple Media Service (AMS)，正在建立控制通道…"
                self.logger.log(.ams, "FOUND Apple Media Service (AMS)! Discovering characteristics...")
                peripheral.discoverCharacteristics(
                    [Self.amsRemoteCommandUUID, Self.amsEntityUpdateUUID, Self.amsEntityAttrUUID],
                    for: amsService
                )
            } else {
                self.lastFeedbackMessage = "已连上，但该设备未暴露 AMS（发现 \(services.count) 个服务：\(serviceUUIDs.prefix(4).joined(separator: ", "))）"
                self.logger.log(.ams, "AMS (89D3502B-...) NOT found on this peer. (Requires bonded/encrypted BLE link with iOS; on watchOS, watchOS may omit AMS.)")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let err = error?.localizedDescription
        let chars = service.characteristics ?? []
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let err {
                self.logger.log(.ams, "didDiscoverCharacteristics ERROR: \(err)")
                return
            }
            for c in chars {
                switch c.uuid {
                case Self.amsRemoteCommandUUID:
                    self.remoteCommandChar = c
                    peripheral.setNotifyValue(true, for: c)
                    self.logger.log(.ams, "AMS Remote Command characteristic READY (subscribing to supported commands)!")
                case Self.amsEntityUpdateUUID:
                    self.entityUpdateChar = c
                    peripheral.setNotifyValue(true, for: c)
                    self.logger.log(.ams, "AMS Entity Update characteristic READY (enabling notifications)!")
                case Self.amsEntityAttrUUID:
                    self.entityAttrChar = c
                    self.logger.log(.ams, "AMS Entity Attribute characteristic READY.")
                default:
                    break
                }
            }
            self.isAMSReady = (self.remoteCommandChar != nil)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        let isNotifying = characteristic.isNotifying
        let err = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let err {
                self.logger.log(.ams, "Notify state ERROR for \(uuid.uuidString): \(err) (If 'Encryption is insufficient', ensure BLE pairing is accepted on iPhone!)")
                return
            }
            self.logger.log(.ams, "Notifications \(isNotifying ? "ENABLED" : "DISABLED") for \(uuid.uuidString)")
            if uuid == Self.amsEntityUpdateUUID && isNotifying {
                self.refreshAMSState()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        let data = characteristic.value
        let err = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let err {
                self.logger.log(.ams, "didUpdateValue ERROR for \(uuid.uuidString): \(err)")
                return
            }
            guard let data else { return }
            if uuid == Self.amsEntityUpdateUUID {
                self.parseAMSEntityUpdate(data)
            } else if uuid == Self.amsRemoteCommandUUID {
                self.parseAMSSupportedCommands(data)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        let err = error?.localizedDescription
        let now = CFAbsoluteTimeGetCurrent()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if uuid == Self.amsRemoteCommandUUID {
                let label = self.pendingCommandLabel ?? "Command"
                if let start = self.pendingCommandStart {
                    let ms = (now - start) * 1000.0
                    self.lastLatencyMs = ms
                    if let err {
                        self.logger.log(.ams, String(format: "AMS ACK [%@] ERROR: %@ (%.1f ms)", label, err, ms))
                    } else {
                        self.logger.log(.ams, String(format: "AMS ACK [%@] OK (%.1f ms)", label, ms))
                    }
                }
                self.pendingCommandStart = nil
                self.pendingCommandLabel = nil
            } else if let err {
                self.logger.log(.ams, "AMS write ERROR on \(uuid.uuidString): \(err)")
            }
        }
    }
}
