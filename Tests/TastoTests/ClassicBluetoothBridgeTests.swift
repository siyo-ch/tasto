import XCTest
@testable import Tasto

private final class MockManager: NSObject {
    @objc var state = 5
    var registrations = 0

    @objc func registerForConnectionEventsWithOptions(_ options: NSDictionary?) {
        dispatchPrecondition(condition: .onQueue(MockCoordinator.sharedInstance.coordinatorQueue))
        XCTAssertNil(options)
        registrations += 1
    }
}

private final class ManagerWithoutRegistration: NSObject {
    @objc let state = 5
}

private final class MockCoordinator: NSObject {
    @objc static let sharedInstance = MockCoordinator()
    @objc let coordinatorQueue = DispatchQueue(label: "TastoTests.coordinator")
    @objc var centralManager: NSObject = MockManager()
}

private final class MockPeer: NSObject {
    @objc let state = 2
}

private final class MockDevice: NSObject {
    @objc let peer = MockPeer()
    @objc var peripheral: NSObject? = NSObject() {
        didSet {
            dispatchPrecondition(condition: .onQueue(MockCoordinator.sharedInstance.coordinatorQueue))
            XCTAssertNil(peripheral)
        }
    }
}

private final class ReadOnlyDevice: NSObject {
    @objc let peripheral = NSObject()
    @objc let peer = NSObject()
}

final class ClassicBluetoothBridgeTests: XCTestCase {
    private let bridge = LiveClassicBluetoothSanitizer(coordinatorClass: MockCoordinator.self)

    @MainActor func testClearsOnlyPeripheralAndReadsClassicState() async {
        let manager = MockManager()
        MockCoordinator.sharedInstance.centralManager = manager
        let device = MockDevice()
        let before = bridge.inspectClassicDevice(device)
        XCTAssertTrue(before.hasPeripheral)
        XCTAssertEqual(before.classicPeerState, 2)
        XCTAssertNotNil(device.peripheral)

        let report = await withCheckedContinuation { continuation in
            bridge.prepareClassicDevice(device) { report in
                MainActor.preconditionIsolated()
                continuation.resume(returning: report)
            }
        }
        XCTAssertEqual(report, ClassicDeviceDetoxReport(
            unregisteredBLEEvents: true, clearedStalePeripheral: true, stillHasPeripheral: false, classicPeerState: 2
        ))
        XCTAssertEqual(manager.registrations, 1)
        XCTAssertNil(device.peripheral)
        XCTAssertFalse(bridge.inspectClassicDevice(device).hasPeripheral)
        XCTAssertEqual(bridge.inspectClassicDevice(device).classicPeerState, 2)
    }

    @MainActor func testOnlyPoweredOnManagerWithRegistrationSelectorReceivesNil() async {
        let manager = MockManager()
        for state in [0, 4, 5] {
            manager.state = state
            MockCoordinator.sharedInstance.centralManager = manager
            let disabled = await withCheckedContinuation { continuation in
                bridge.disableCoordinatorBLEConnectionEvents { continuation.resume(returning: $0) }
            }
            XCTAssertEqual(disabled, state == 5)
        }
        XCTAssertEqual(manager.registrations, 1)
        for incomplete in [NSObject(), ManagerWithoutRegistration()] {
            MockCoordinator.sharedInstance.centralManager = incomplete
            let disabled = await withCheckedContinuation { continuation in
                bridge.disableCoordinatorBLEConnectionEvents { continuation.resume(returning: $0) }
            }
            XCTAssertFalse(disabled)
        }
    }

    @MainActor func testMissingCoordinatorAndDeviceSelectorsDoNotReportSuccess() async {
        let unavailable = LiveClassicBluetoothSanitizer(coordinatorClass: nil)
        let report = await withCheckedContinuation { continuation in
            unavailable.prepareClassicDevice(NSObject()) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(report, ClassicDeviceDetoxReport(
            unregisteredBLEEvents: false, clearedStalePeripheral: false, stillHasPeripheral: false, classicPeerState: nil
        ))
    }

    @MainActor func testMissingSetterAndPeerStateLeavePeripheralVisible() async {
        let unavailable = LiveClassicBluetoothSanitizer(coordinatorClass: NSObject.self)
        let report = await withCheckedContinuation { continuation in
            unavailable.prepareClassicDevice(ReadOnlyDevice()) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(report, ClassicDeviceDetoxReport(
            unregisteredBLEEvents: false, clearedStalePeripheral: false, stillHasPeripheral: true, classicPeerState: nil
        ))
    }
}
