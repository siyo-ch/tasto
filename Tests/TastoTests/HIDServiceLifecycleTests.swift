import XCTest
@testable import Tasto

final class HIDServiceLifecycleTests: XCTestCase {
    func testBluetoothPowerCycleTearsDownRepublishesAndHydratesMediaTargets() {
        var state = HIDServiceLifecycleState()
        let ipad = PairedClassicDevice(address: "7c-c0-6f-d0-fd-64", name: "HUAWEI bPad Pro")
        let mouse = PairedClassicDevice(address: "dc-2c-26-0b-31-01", name: "SANWA Mouse BT18")

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        // Initial discovery should not touch pre-existing dual-mode peers.
        XCTAssertEqual(state.recordDiscoveredPairedDevices([ipad, mouse]), [])

        // Bluetooth turned OFF while Tasto stays running.
        XCTAssertEqual(
            state.bluetoothPowerDidChange(isOn: false),
            .teardown(removeSDPRecord: false, restoreCoD: false)
        )
        XCTAssertFalse(state.isPublished)
        XCTAssertTrue(state.desiredActive)

        // Bluetooth turned back ON -> schedules republish after stack settles.
        XCTAssertEqual(
            state.bluetoothPowerDidChange(isOn: true),
            .schedulePublish(delay: state.powerOnRestartDelay, reason: "Bluetooth powered ON")
        )
        // Redundant host-info refresh while republish is already pending must not reschedule.
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: true), .none)
        state.beginScheduledPublish()
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)

        // After a power-cycle reset, media targets (not mice/keyboards) are hydrated.
        XCTAssertEqual(state.recordDiscoveredPairedDevices([ipad, mouse]), [ipad])
        // Subsequent refreshes with no new devices do not re-hydrate.
        XCTAssertEqual(state.recordDiscoveredPairedDevices([ipad, mouse]), [])
    }

    func testNewlyPairedDeviceAfterLaunchIsHydratedImmediately() {
        var state = HIDServiceLifecycleState()
        let mouse = PairedClassicDevice(address: "dc-2c-26-0b-31-01", name: "SANWA Mouse BT18")
        let newlyPairedIPad = PairedClassicDevice(address: "7c-c0-6f-d0-fd-64", name: "HUAWEI bPad Pro")

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(state.recordDiscoveredPairedDevices([mouse]), [])

        // User pairs a brand-new iPad while Tasto is already running.
        XCTAssertEqual(
            state.recordDiscoveredPairedDevices([mouse, newlyPairedIPad]),
            [newlyPairedIPad]
        )
        // Next refresh sees no new devices.
        XCTAssertEqual(state.recordDiscoveredPairedDevices([mouse, newlyPairedIPad]), [])
    }

    func testStartWhileBluetoothOffAutoPublishesWhenTurnedOn() {
        var state = HIDServiceLifecycleState()

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: false), .none)
        XCTAssertTrue(state.desiredActive)
        XCTAssertFalse(state.isPublished)

        XCTAssertEqual(
            state.bluetoothPowerDidChange(isOn: true),
            .schedulePublish(delay: state.powerOnRestartDelay, reason: "Bluetooth powered ON")
        )
    }

    func testSleepAndWakePausesAndRepublishesCleanly() {
        var state = HIDServiceLifecycleState()
        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)

        XCTAssertEqual(
            state.systemWillSleep(),
            .teardown(removeSDPRecord: true, restoreCoD: false)
        )
        // Power notifications arriving while asleep must not publish early.
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: true), .none)

        XCTAssertEqual(
            state.systemDidWake(bluetoothPoweredOn: true),
            .schedulePublish(delay: state.wakeRestartDelay, reason: "System woke from sleep")
        )
        XCTAssertEqual(state.systemDidWake(bluetoothPoweredOn: true), .none)
        XCTAssertTrue(state.isPublishScheduled)
    }

    func testWakeWithBluetoothOffDefersInitialHydrationUntilPowerOn() {
        var state = HIDServiceLifecycleState()
        let custom = PairedClassicDevice(address: "aa-bb-cc-dd-ee-01", name: "Luna")
        let phone = PairedClassicDevice(address: "aa-bb-cc-dd-ee-02", name: "iPhone")
        let mouse = PairedClassicDevice(address: "aa-bb-cc-dd-ee-03", name: "Mouse")
        let keyboard = PairedClassicDevice(address: "aa-bb-cc-dd-ee-04", name: "Keyboard")
        let devices = [mouse, custom, keyboard, phone, custom]
        let preferred: Set<String> = [" AA:BB:CC:DD:EE:01 "]

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(state.systemWillSleep(), .teardown(removeSDPRecord: true, restoreCoD: false))
        XCTAssertEqual(state.systemDidWake(bluetoothPoweredOn: false), .none)
        XCTAssertFalse(state.isPublishScheduled)
        XCTAssertEqual(
            state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred, canHydrate: false),
            []
        )
        XCTAssertFalse(state.hasCompletedInitialDiscovery)
        XCTAssertTrue(state.knownPairedAddresses.isEmpty)
        XCTAssertTrue(state.needsPeerHydrationAfterReset)

        XCTAssertEqual(
            state.bluetoothPowerDidChange(isOn: true),
            .schedulePublish(delay: state.powerOnRestartDelay, reason: "Bluetooth powered ON")
        )
        state.beginScheduledPublish()
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(
            state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred),
            [custom, phone]
        )
        XCTAssertFalse(state.needsPeerHydrationAfterReset)
        XCTAssertEqual(state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred), [])
    }

    func testOfflineRefreshPreservesKnownPeersAndNewPairingsAcrossPowerCycle() {
        var state = HIDServiceLifecycleState()
        let custom = PairedClassicDevice(address: "aa-bb-cc-dd-ee-01", name: "Luna")
        let mouse = PairedClassicDevice(address: "aa-bb-cc-dd-ee-02", name: "Mouse")
        let newPeer = PairedClassicDevice(address: "aa-bb-cc-dd-ee-03", name: "Orion")
        let newTablet = PairedClassicDevice(address: "aa-bb-cc-dd-ee-04", name: "iPad")
        let preferred: Set<String> = ["AA:BB:CC:DD:EE:01", newTablet.id]

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(state.recordDiscoveredPairedDevices([custom, mouse], preferredAddresses: preferred), [])
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: false), .teardown(removeSDPRecord: false, restoreCoD: false))
        XCTAssertEqual(state.recordDiscoveredPairedDevices([newPeer, newTablet], canHydrate: false), [])
        XCTAssertTrue(state.hasCompletedInitialDiscovery)
        XCTAssertEqual(state.knownPairedAddresses, [custom.id, mouse.id])
        XCTAssertTrue(state.needsPeerHydrationAfterReset)

        XCTAssertEqual(
            state.bluetoothPowerDidChange(isOn: true),
            .schedulePublish(delay: state.powerOnRestartDelay, reason: "Bluetooth powered ON")
        )
        state.beginScheduledPublish()
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        let devices = [custom, mouse, newPeer, newTablet]
        XCTAssertEqual(
            state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred, canHydrate: true),
            [newPeer, newTablet, custom]
        )
        XCTAssertEqual(state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred), [])
    }

    func testProfileRestartRestoresMediaAndPreferredPeersOnlyOnce() {
        var state = HIDServiceLifecycleState()
        let custom = PairedClassicDevice(address: "aa-bb-cc-dd-ee-01", name: "Luna")
        let tablet = PairedClassicDevice(address: "aa-bb-cc-dd-ee-02", name: "iPad")
        let keyboard = PairedClassicDevice(address: "aa-bb-cc-dd-ee-03", name: "Keyboard")
        let devices = [tablet, keyboard, custom]
        let preferred: Set<String> = [custom.id]

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertFalse(state.needsPeerHydrationAfterReset)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred), [])

        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertTrue(state.needsPeerHydrationAfterReset)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)
        XCTAssertEqual(state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred), [tablet, custom])
        XCTAssertEqual(state.recordDiscoveredPairedDevices(devices, preferredAddresses: preferred), [])
    }

    func testPublishFailureRetriesUpToMaxAttempts() {
        var state = HIDServiceLifecycleState(maxPublishRetries: 2, retryPublishDelay: 1.5)
        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)

        XCTAssertEqual(
            state.didPublish(succeeded: false),
            .schedulePublish(delay: 1.5, reason: "Retry HID SDP publish (1/2)")
        )
        XCTAssertEqual(
            state.didPublish(succeeded: false),
            .schedulePublish(delay: 1.5, reason: "Retry HID SDP publish (2/2)")
        )
        XCTAssertFalse(state.publishRetriesExhausted)
        XCTAssertEqual(state.didPublish(succeeded: false), .none)
        XCTAssertTrue(state.publishRetriesExhausted)
        // A device refresh polls power too. It must not restart exhausted SDP retries.
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: true), .none)
        XCTAssertTrue(state.publishRetriesExhausted)
    }

    func testExhaustionClearsOnRestartSuccessPowerOffSleepAndWake() {
        var exhausted = HIDServiceLifecycleState(maxPublishRetries: 0)
        _ = exhausted.requestStart(bluetoothPoweredOn: true)
        _ = exhausted.didPublish(succeeded: false)
        XCTAssertTrue(exhausted.publishRetriesExhausted)

        var state = exhausted
        _ = state.requestStart(bluetoothPoweredOn: true)
        XCTAssertFalse(state.publishRetriesExhausted)
        state = exhausted
        _ = state.didPublish(succeeded: true)
        XCTAssertFalse(state.publishRetriesExhausted)
        state = exhausted
        _ = state.systemDidWake(bluetoothPoweredOn: true)
        XCTAssertFalse(state.publishRetriesExhausted)

        let pauseActions: [(inout HIDServiceLifecycleState) -> HIDServiceLifecycleAction] = [
            { $0.requestStop() }, { $0.bluetoothPowerDidChange(isOn: false) }, { $0.systemWillSleep() }
        ]
        for pause in pauseActions {
            state = exhausted
            _ = pause(&state)
            XCTAssertFalse(state.publishRetriesExhausted)
            XCTAssertEqual(state.didPublish(succeeded: false), .none)
            XCTAssertFalse(state.publishRetriesExhausted)
        }
    }

    func testExplicitStopPreventsAutoRepublishOnPowerOnOrWake() {
        var state = HIDServiceLifecycleState()
        XCTAssertEqual(state.requestStart(bluetoothPoweredOn: true), .publishNow)
        XCTAssertEqual(state.didPublish(succeeded: true), .refreshPairedDevices)

        XCTAssertEqual(
            state.requestStop(),
            .teardown(removeSDPRecord: true, restoreCoD: true)
        )
        XCTAssertFalse(state.desiredActive)
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: false), .teardown(removeSDPRecord: false, restoreCoD: false))
        XCTAssertEqual(state.bluetoothPowerDidChange(isOn: true), .none)
        XCTAssertEqual(state.systemDidWake(bluetoothPoweredOn: true), .none)
    }
}
