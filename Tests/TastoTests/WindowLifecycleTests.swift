import AppKit
import CoreServices
import SwiftUI
import XCTest
@testable import Tasto

private final class RecordingMenuDefaults: UserDefaults {
    var writes: [Bool] = []

    override func set(_ value: Bool, forKey key: String) {
        if key == "tasto.showInMenuBar" { writes.append(value) }
        super.set(value, forKey: key)
    }
}

@MainActor
private final class TestWindow: NSObject, TastoWindow {
    var isVisible = false
    var isKeyWindow = false
    var isMiniaturized = false
    var presentations = 0

    func deminiaturize(_ sender: Any?) { isMiniaturized = false }

    func makeKeyAndOrderFront(_ sender: Any?) {
        presentations += 1
        isVisible = true
        isKeyWindow = true
    }
}

@MainActor
private final class TestApplication: TastoApplication {
    var policies: [NSApplication.ActivationPolicy] = []
    var activations = 0
    var isHidden = false
    var unhides = 0

    func unhide(_ sender: Any?) {
        isHidden = false
        unhides += 1
    }

    func activationPolicy() -> NSApplication.ActivationPolicy { policies.last ?? .accessory }
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        policies.append(policy)
        return true
    }
    func activate(ignoringOtherApps flag: Bool) { activations += 1 }
}

@MainActor
private final class WindowFixture {
    let notifications = NotificationCenter()
    let application = TestApplication()
    lazy var windows = WindowLifecycle(application: application, notifications: notifications)
    var policies: [NSApplication.ActivationPolicy] { application.policies }
    var activations: Int { application.activations }

    func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

final class WindowLifecycleTests: XCTestCase {
    private func launchEvent(_ source: AEKeyword?, id: AEEventID = kAEOpenApplication) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: 0)
        if let source {
            event.setParam(NSAppleEventDescriptor(enumCode: source), forKeyword: keyAEPropData)
        }
        return event
    }

    func testOnlyExplicitLoginItemOpenEventsAreSilent() {
        XCTAssertTrue(LaunchAtLoginController.isLoginLaunch(launchEvent(keyAELaunchedAsLogInItem)))
        XCTAssertFalse(LaunchAtLoginController.isLoginLaunch(launchEvent(nil)))
        XCTAssertFalse(LaunchAtLoginController.isLoginLaunch(nil))
        XCTAssertFalse(LaunchAtLoginController.isLoginLaunch(launchEvent(keyAELaunchedAsServiceItem)))
        XCTAssertFalse(LaunchAtLoginController.isLoginLaunch(launchEvent(keyAELaunchedAsLogInItem,
                                                                      id: kAEReopenApplication)))
    }

    func testBundleStartsWithoutDockBeforeAppKitLaunches() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(info?["LSUIElement"] as? Bool, true)
    }

    @MainActor
    func testMenuBarExtraFeedbackPublishesOnlyRealChangesAfterViewUpdate() async throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(RecordingMenuDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = WindowFixture()
        for initial in [true, false] {
            defaults.tastoShowInMenuBar = initial
            defaults.writes = []
            let preference = MenuBarVisibility(defaults: defaults)
            let bindings = ObservedObject(wrappedValue: preference).projectedValue
            let setting = bindings.showInMenuBar
            let insertion = bindings.isInserted
            var publications = 0
            let token = preference.objectWillChange.sink { publications += 1 }
            defer { token.cancel() }

            // SwiftUI synchronizes the status item while updating the scene.
            for _ in 0..<50 { insertion.wrappedValue = initial }
            setting.wrappedValue = initial
            await app.settle()
            XCTAssertEqual(publications, 0)
            XCTAssertEqual(defaults.writes, [])
            insertion.wrappedValue = !initial
            insertion.wrappedValue = initial
            for _ in 0..<5 { insertion.wrappedValue = !initial }
            XCTAssertEqual(publications, 0, "Do not publish inside a scene update")
            XCTAssertEqual(defaults.writes, [])
            XCTAssertEqual(defaults.tastoShowInMenuBar, initial)
            await app.settle()
            XCTAssertEqual(publications, 1)
            XCTAssertEqual(defaults.tastoShowInMenuBar, !initial)
            XCTAssertEqual(defaults.writes, [!initial])
            for _ in 0..<50 { insertion.wrappedValue = insertion.wrappedValue }
            await app.settle()
            XCTAssertEqual(publications, 1, "The changed value must settle without another refresh")
            setting.wrappedValue = initial
            XCTAssertEqual(defaults.tastoShowInMenuBar, initial, "Settings must still apply immediately")
            insertion.wrappedValue = initial
            await app.settle()
            XCTAssertEqual(publications, 2)
            XCTAssertEqual(defaults.writes, [!initial, initial])
        }
    }

    @MainActor
    func testLatestMenuBarWriteWinsAcrossRecreatedBindingsAndSettings() async throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(RecordingMenuDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = WindowFixture()
        for initial in [true, false] {
            for viaSettings in [false, true] {
                defaults.tastoShowInMenuBar = initial
                defaults.writes = []
                let preference = MenuBarVisibility(defaults: defaults)
                let setting = ObservedObject(wrappedValue: preference).projectedValue.showInMenuBar
                var publications = 0
                let token = preference.objectWillChange.sink { publications += 1 }
                defer { token.cancel() }

                ObservedObject(wrappedValue: preference).projectedValue.isInserted.wrappedValue = !initial
                if viaSettings {
                    setting.wrappedValue = !initial
                    setting.wrappedValue = initial
                } else {
                    ObservedObject(wrappedValue: preference).projectedValue.isInserted.wrappedValue = initial
                }
                XCTAssertEqual(publications, viaSettings ? 2 : 0)
                await app.settle()
                XCTAssertEqual(setting.wrappedValue, initial)
                XCTAssertEqual(defaults.tastoShowInMenuBar, initial)
                XCTAssertEqual(publications, viaSettings ? 2 : 0)
                XCTAssertEqual(defaults.writes, viaSettings ? [!initial, initial] : [])

                // A preference selection also takes precedence if it repeats the saved value.
                ObservedObject(wrappedValue: preference).projectedValue.isInserted.wrappedValue = !initial
                setting.wrappedValue = initial
                await app.settle()
                XCTAssertEqual(publications, viaSettings ? 2 : 0)
                XCTAssertEqual(defaults.writes, viaSettings ? [!initial, initial] : [])
            }
        }
    }

    @MainActor
    func testFinderColdLaunchThenSystemReopenAfterLastWindowCloses() async {
        let app = WindowFixture()
        let windows = app.windows
        windows.didFinishLaunching(with: launchEvent(nil)) { XCTFail("Finder launches are interactive") }
        for request in 1...2 {
            let main = TestWindow()
            XCTAssertEqual(windows.mainWindowRequest, request)
            windows.openMainIfNeeded {
                windows.registerMain(main)
                main.isVisible = true
            }
            await app.settle()
            XCTAssertTrue(windows.hasKeyWindow)
            XCTAssertEqual(app.policies.last, .regular)
            windows.reopen()
            XCTAssertEqual(windows.mainWindowRequest, request)
            app.notifications.post(name: NSWindow.willCloseNotification, object: main)
            await app.settle()
            XCTAssertEqual(app.policies.last, .accessory)
            if request == 1 { windows.reopen() }
        }
    }

    @MainActor
    func testLoginLaunchWaitsForSystemReopenBeforeOpeningMain() {
        let windows = WindowFixture().windows
        var logins = 0
        windows.didFinishLaunching(with: launchEvent(keyAELaunchedAsLogInItem)) { logins += 1 }
        XCTAssertEqual(logins, 1)
        windows.openMainIfNeeded { XCTFail("Login must be silent") }
        windows.reopen()
        XCTAssertEqual(windows.mainWindowRequest, 1)
    }

    @MainActor
    func testUnregisteredWindowsNeverPromoteOrBlockReopen() async {
        let app = WindowFixture()
        let windows = app.windows
        let auxiliary = TestWindow()
        auxiliary.isVisible = true
        auxiliary.isKeyWindow = true
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSApplication.didBecomeActiveNotification] {
            app.notifications.post(name: name, object: auxiliary)
        }
        await app.settle()
        XCTAssertTrue(app.policies.isEmpty)
        XCTAssertEqual(windows.mainWindowRequest, 0)
        XCTAssertFalse(windows.hasKeyWindow)
        windows.reopen()
        windows.reopen()
        XCTAssertEqual(windows.mainWindowRequest, 1)
        XCTAssertEqual(auxiliary.presentations, 0)
        XCTAssertEqual(app.activations, 0)

        var opens = 0
        windows.openMainIfNeeded { opens += 1 }
        windows.openMainIfNeeded { opens += 1 }
        XCTAssertEqual(opens, 1)
        let main = TestWindow()
        windows.registerMain(main)
        await app.settle()
        XCTAssertTrue(app.policies.isEmpty)
        main.isVisible = true
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: main)
        await app.settle()
        XCTAssertEqual(windows.mainWindowRequest, 1)
        XCTAssertTrue(windows.hasKeyWindow)
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(app.activations, 1)
        app.notifications.post(name: NSWindow.willCloseNotification, object: main)
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: main)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular, .accessory])
        windows.reopen()
        XCTAssertEqual(windows.mainWindowRequest, 2)
    }

    @MainActor
    func testCloseBeforeFirstVisibilityDoesNotBlockNextReopen() async {
        let app = WindowFixture()
        let main = TestWindow()
        app.windows.reopen()
        app.windows.openMainIfNeeded { app.windows.registerMain(main) }
        app.notifications.post(name: NSWindow.willCloseNotification, object: main)
        await app.settle()
        XCTAssertTrue(app.policies.isEmpty)
        app.windows.reopen()
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
        let settings = TestWindow()
        app.windows.showSettings(settings)
        app.windows.openMainIfNeeded { XCTFail("Settings already handled the reopen") }
        app.windows.openMainIfNeeded { XCTFail("Request should be consumed only once") }
        XCTAssertEqual(settings.presentations, 1)
    }

    @MainActor
    func testClosingEitherWindowFirstKeepsDockUntilLastClose() async {
        for closeMainFirst in [false, true] {
            let app = WindowFixture()
            let main = TestWindow()
            let settings = TestWindow()
            main.isVisible = true
            app.windows.registerMain(main)
            await app.settle()
            app.windows.showSettings(settings)
            await app.settle()
            let first = closeMainFirst ? main : settings
            let last = closeMainFirst ? settings : main
            // willClose can precede orderOut, even across another key change.
            app.notifications.post(name: NSWindow.willCloseNotification, object: first)
            app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: last)
            await app.settle()
            XCTAssertEqual(app.policies, [.regular])
            let previous = last.presentations
            app.windows.reopen()
            XCTAssertEqual(last.presentations, previous + 1)
            XCTAssertEqual(app.windows.mainWindowRequest, 0)
            app.notifications.post(name: NSWindow.willCloseNotification, object: last)
            await app.settle()
            XCTAssertEqual(app.policies, [.regular, .accessory])
        }
    }

    @MainActor
    func testImmediateSettingsReuseSupersedesDeferredClose() async {
        let app = WindowFixture()
        let settings = TestWindow()
        app.windows.showSettings(settings)
        app.notifications.post(name: NSWindow.willCloseNotification, object: settings)
        app.windows.showSettings(settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        app.notifications.post(name: NSWindow.willCloseNotification, object: settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular, .accessory])
    }

    @MainActor
    func testReopenRestoresMinimizedWindowWithoutCreatingAnother() async {
        let app = WindowFixture()
        let settings = TestWindow()
        app.windows.showSettings(settings)
        settings.isVisible = false
        settings.isMiniaturized = true
        app.notifications.post(name: NSWindow.didMiniaturizeNotification, object: settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(app.activations, 1)
        XCTAssertFalse(app.windows.hasKeyWindow)
        app.windows.reopen()
        XCTAssertFalse(settings.isMiniaturized)
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(settings.presentations, 2)
        XCTAssertEqual(app.windows.mainWindowRequest, 0)
        app.notifications.post(name: NSWindow.willCloseNotification, object: settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular, .accessory])
    }

    @MainActor
    func testHidingKeepsDockWithoutReactivatingUntilExplicitReopen() async {
        let app = WindowFixture()
        let main = TestWindow()
        main.isVisible = true
        app.windows.registerMain(main)
        await app.settle()
        app.application.isHidden = true
        main.isVisible = false
        app.notifications.post(name: NSWindow.didChangeOcclusionStateNotification, object: main)
        app.windows.registerMain(main)
        await app.settle()
        XCTAssertFalse(app.windows.hasKeyWindow)
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(app.activations, 1)
        XCTAssertEqual(app.application.unhides, 0)
        app.windows.reopen()
        XCTAssertFalse(app.application.isHidden)
        XCTAssertEqual(app.application.unhides, 1)
        XCTAssertEqual(main.presentations, 2)
        XCTAssertTrue(app.windows.hasKeyWindow)
        XCTAssertEqual(app.windows.mainWindowRequest, 0)
    }

    @MainActor
    func testClosingLastWindowWhileHiddenDropsDockEvenWithUnshownMainView() async {
        let app = WindowFixture()
        let main = TestWindow()
        let settings = TestWindow()
        let neverShown = TestWindow()
        main.isVisible = true
        app.windows.registerMain(main)
        app.windows.showSettings(settings)
        app.windows.registerMain(neverShown)
        app.application.isHidden = true
        main.isVisible = false
        settings.isVisible = false
        app.notifications.post(name: NSWindow.willCloseNotification, object: settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        app.notifications.post(name: NSWindow.willCloseNotification, object: main)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular, .accessory])
        XCTAssertEqual(app.application.unhides, 0)
        app.windows.reopen()
        var opened = false
        app.windows.openMainIfNeeded { opened = true }
        XCTAssertTrue(opened)
        XCTAssertEqual(neverShown.presentations, 0)
        XCTAssertEqual(app.application.unhides, 1)
    }

    @MainActor
    func testHiddenAndMinimizedWindowSurvivesOtherWindowClosing() async {
        let app = WindowFixture()
        let main = TestWindow()
        let settings = TestWindow()
        main.isVisible = true
        app.windows.registerMain(main)
        app.windows.showSettings(settings)
        main.isMiniaturized = true
        main.isVisible = false
        app.application.isHidden = true
        app.notifications.post(name: NSWindow.willCloseNotification, object: settings)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(main.presentations, 0)
        app.windows.reopen()
        XCTAssertFalse(app.application.isHidden)
        XCTAssertFalse(main.isMiniaturized)
        XCTAssertEqual(main.presentations, 1)
        XCTAssertEqual(app.windows.mainWindowRequest, 0)
    }

    @MainActor
    func testLaunchAndReopenCoalesceUntilWindowAppearsAndImmediateReopenHasNewID() async {
        let app = WindowFixture()
        let main = TestWindow()
        var opens = 0
        app.windows.openMainIfNeeded { XCTFail("A silent launch must not open a window") }
        app.windows.reopen()
        app.windows.openMainIfNeeded { opens += 1 }
        app.windows.reopen()
        await app.settle()
        app.windows.openMainIfNeeded { opens += 1 }
        app.windows.registerMain(main)
        app.windows.reopen()
        app.windows.openMainIfNeeded { opens += 1 }
        XCTAssertEqual(app.windows.mainWindowRequest, 1)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(main.presentations, 0)
        main.isVisible = true
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: main)
        app.notifications.post(name: NSWindow.willCloseNotification, object: main)
        app.windows.reopen()
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
        app.windows.openMainIfNeeded { opens += 1 }
        XCTAssertEqual(opens, 2)
        await app.settle()
        XCTAssertTrue(app.policies.isEmpty)
    }

    @MainActor
    func testExplicitReopenRetriesLostOpenOnceAndReusesAttachedWindow() async {
        let app = WindowFixture()
        let main = TestWindow()
        var opens = 0
        app.windows.reopen()
        app.windows.openMainIfNeeded { opens += 1 } // SwiftUI never attaches a window.
        app.windows.reopen(at: .now + .milliseconds(100))
        await app.settle()
        app.windows.openMainIfNeeded { XCTFail("A burst must not launch another scene") }
        XCTAssertEqual(app.windows.mainWindowRequest, 1)
        XCTAssertTrue(app.policies.isEmpty)

        let later = ContinuousClock.now + .seconds(2)
        app.windows.reopen(at: later)
        app.windows.reopen(at: later)
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
        app.windows.openMainIfNeeded {
            opens += 1
            app.windows.registerMain(main)
        }
        app.windows.reopen(at: later + .seconds(2))
        app.windows.openMainIfNeeded { XCTFail("The scene is attached but not visible yet") }
        main.isVisible = true
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: main)
        await app.settle()
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertTrue(app.windows.hasKeyWindow)
        app.windows.reopen(at: later + .seconds(4))
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
        XCTAssertEqual(main.presentations, 2)
    }

    @MainActor
    func testLateAttachmentCancelsQueuedRetryBeforeSwiftUIOpensAnotherWindow() async {
        let app = WindowFixture()
        let main = TestWindow()
        app.windows.reopen()
        app.windows.openMainIfNeeded {}
        app.windows.reopen(at: .now + .seconds(2))
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
        app.windows.registerMain(main)
        app.windows.openMainIfNeeded { XCTFail("The first request was only delayed") }
        main.isVisible = true
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(main.presentations, 1)
    }

    @MainActor
    func testMainViewAttachedBeforeLaunchCanServeTheRequestAndReopenAfterClose() async {
        let app = WindowFixture()
        let main = TestWindow()
        app.windows.registerMain(main)
        await app.settle()
        XCTAssertTrue(app.policies.isEmpty)
        app.windows.reopen()
        app.windows.openMainIfNeeded { main.isVisible = true }
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: main)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        app.notifications.post(name: NSWindow.willCloseNotification, object: main)
        app.windows.reopen()
        XCTAssertEqual(app.windows.mainWindowRequest, 2)
    }

    @MainActor
    func testUnrelatedCloseCannotCancelAnOutstandingMainRequest() async {
        let app = WindowFixture()
        let neverShown = TestWindow()
        let main = TestWindow()
        app.windows.registerMain(neverShown)
        var opens = 0
        app.windows.reopen()
        app.windows.openMainIfNeeded { opens += 1 }
        let sameBurst = ContinuousClock.now + .milliseconds(100)
        app.notifications.post(name: NSWindow.willCloseNotification, object: neverShown)
        await app.settle()
        app.windows.reopen(at: sameBurst)
        app.windows.openMainIfNeeded { opens += 1 }
        XCTAssertEqual(opens, 1)
        main.isVisible = true
        app.windows.registerMain(main)
        await app.settle()
        XCTAssertEqual(app.policies, [.regular])
        XCTAssertEqual(main.presentations, 1)
    }

    @MainActor
    func testQuitCancelsPendingPresentationAndIgnoresLateEvents() async {
        let app = WindowFixture()
        app.windows.reopen()
        let main = TestWindow()
        main.isVisible = true
        app.windows.registerMain(main)
        app.windows.terminate()
        app.windows.reopen()
        app.windows.showSettings(TestWindow())
        app.windows.openMainIfNeeded { XCTFail("Quit must discard a queued reopen") }
        await app.settle()
        XCTAssertEqual(app.windows.mainWindowRequest, 1)
        XCTAssertTrue(app.policies.isEmpty)
        XCTAssertEqual(app.activations, 0)
    }

    func testMenuBarPreferenceDefaultsOnAndPersistsBothChoices() throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(defaults.tastoShowInMenuBar)
        XCTAssertNil(defaults.object(forKey: "tasto.showInMenuBar"))
        for enabled in [false, true] {
            defaults.tastoShowInMenuBar = enabled
            XCTAssertEqual(UserDefaults(suiteName: suite)?.tastoShowInMenuBar, enabled)
        }
    }
}
