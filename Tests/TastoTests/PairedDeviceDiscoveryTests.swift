import XCTest
@testable import Tasto

final class PairedDeviceDiscoveryTests: XCTestCase {
    private let address = "aa-bb-cc-dd-ee-01"

    func testClassicNameOverridesStaleBLEName() {
        let peer = PairedClassicDevice(address: address, name: "Legacy Tablet")
        XCTAssertEqual(peer.preferredDisplayName(classicName: " Studio iPad Pro "), "Studio iPad Pro")
    }

    func testWatchKeepsFallbackName() {
        let peer = PairedClassicDevice(address: address, name: "Smart Watch")
        for name in ["", " \n", nil] {
            XCTAssertEqual(peer.preferredDisplayName(classicName: name), "Smart Watch")
        }
    }

    func testAddressIsNotAClassicName() {
        let peer = PairedClassicDevice(address: address, name: "Studio iPhone")
        XCTAssertEqual(peer.preferredDisplayName(classicName: "AA:BB:CC:DD:EE:01"), "Studio iPhone")
    }

    func testMissingNamesUseAddress() {
        let peer = PairedClassicDevice(address: address, name: " ")
        XCTAssertEqual(peer.preferredDisplayName(classicName: nil), address)
    }

    func testDuplicateAddressFormatsKeepOnePeer() {
        let peer = PairedClassicDevice(address: address, name: "Smart Watch")
        let duplicate = PairedClassicDevice(address: "AA:BB:CC:DD:EE:01", name: "Watch")
        let other = PairedClassicDevice(address: "aa-bb-cc-dd-ee-02", name: "Watch")
        XCTAssertEqual(PairedClassicDevice.uniquePeers([peer, duplicate, other]), [peer, other])
    }
}
