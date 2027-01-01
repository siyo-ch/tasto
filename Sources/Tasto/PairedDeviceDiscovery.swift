import Foundation
import IOBluetooth

// On macOS 27, enumerating dual-mode peers can make isConnected() report
// the LE state even after a successful Classic connection. Keep enumeration
// out of the process that owns the channels. Only value types cross the pipe.
@main
enum TastoEntry {
    private static let listArgument = "--list-paired-devices"

    private static let resolveArgument = "--resolve-classic-names"

    @MainActor static func main() throws {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return PanelPreviewHost.main()
        }
        #endif
        switch CommandLine.arguments.dropFirst().first {
        case listArgument:
            alarm(10)
            let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
            let peers = devices.compactMap { device -> PairedClassicDevice? in
                guard let address = device.addressString, device.isPaired() else { return nil }
                return PairedClassicDevice(address: address, name: device.name ?? address)
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(PairedClassicDevice.uniquePeers(peers)))
        case resolveArgument:
            // Enumerating paired devices can replace Classic names with stale BLE names.
            alarm(10)
            var names: [String: String] = [:]
            for address in CommandLine.arguments.dropFirst(2) {
                guard let name = PairedClassicDevice.classicDisplayName(
                    IOBluetoothDevice(addressString: address)?.name, address: address
                ) else { continue }
                names[PairedClassicDevice.normalizeAddress(address)] = name
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(names))
        default:
            // Read the previous installation before SwiftUI, shortcuts or Sparkle can write defaults.
            LegacyMigration.run()
            TastoApp.main()
        }
    }

    static func pairedDevices() throws -> [PairedClassicDevice] {
        let fallbackPeers: [PairedClassicDevice] = try runHelper([listArgument])
        guard !fallbackPeers.isEmpty else { return [] }
        let names: [String: String] = (try? runHelper([resolveArgument] + fallbackPeers.map(\.address))) ?? [:]
        return fallbackPeers.map { peer in
            PairedClassicDevice(address: peer.address, name: peer.preferredDisplayName(classicName: names[peer.id]))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func runHelper<Result: Decodable>(_ arguments: [String]) throws -> Result {
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = arguments
        let pipe = Pipe()
        child.standardOutput = pipe
        try child.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return try JSONDecoder().decode(Result.self, from: data)
    }
}

extension PairedClassicDevice {
    static func uniquePeers(_ peers: [Self]) -> [Self] {
        var seen = Set<String>()
        return peers.filter { seen.insert($0.id).inserted }
    }

    static func classicDisplayName(_ name: String?, address: String) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, normalizeAddress(name) != normalizeAddress(address) else { return nil }
        return name
    }

    func preferredDisplayName(classicName: String?) -> String {
        if let live = Self.classicDisplayName(classicName, address: address) { return live }
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : name
    }
}
