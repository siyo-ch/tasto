import Foundation
import IOBluetooth

// On macOS 27, enumerating dual-mode peers can make isConnected() report
// the LE state even after a successful Classic connection. Keep enumeration
// out of the process that owns the channels. Only value types cross the pipe.
@main
enum VolKeyEntry {
    private static let listArgument = "--list-paired-devices"

    @MainActor static func main() throws {
        if CommandLine.arguments.dropFirst().first == listArgument {
            alarm(10)
            let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
            var seen = Set<String>()
            let peers = devices.compactMap { device -> PairedClassicDevice? in
                guard let address = device.addressString, device.isPaired(), seen.insert(address).inserted else { return nil }
                return PairedClassicDevice(address: address, name: device.name ?? address)
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(peers))
            return
        }
        VolKeyPoCApp.main()
    }

    static func pairedDevices() throws -> [PairedClassicDevice] {
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [listArgument]
        let pipe = Pipe()
        child.standardOutput = pipe
        try child.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return try JSONDecoder().decode([PairedClassicDevice].self, from: data)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
