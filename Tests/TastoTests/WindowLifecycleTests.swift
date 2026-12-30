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
    var isOnActiveSpace = true
    var frame = NSRect(x: 0, y: 0, width: 344, height: 400)
    var events: [String] = []

    func setFrameOrigin(_ point: NSPoint) {
        events.append("center")
        frame.origin = point
    }

    func deminiaturize(_ sender: Any?) {
        events.append("restore")
        isMiniaturized = false
    }

    func makeKeyAndOrderFront(_ sender: Any?) {
        events.append("key")
        isVisible = true
        isKeyWindow = true
        isOnActiveSpace = true
    }

    func orderFrontRegardless() {
        events.append("front")
    }

    func performClose(_ sender: Any?) {
        events.append("close")
    }
}

@MainActor
private final class TestApplication: TastoApplication {
    var activeScreenFrame: NSRect? = NSRect(x: 100, y: 40, width: 1000, height: 800)
    var activations = 0
    var terminations = 0
    var isHidden = false
    var unhides = 0

    func unhide(_ sender: Any?) {
        isHidden = false
        unhides += 1
    }

    func activate(ignoringOtherApps flag: Bool) {
        XCTAssertTrue(flag)
        activations += 1
    }

    func terminate(_ sender: Any?) {
        terminations += 1
    }
}

@MainActor
private final class WindowFixture {
    let notifications = NotificationCenter()
    let application = TestApplication()
    var created: [TestWindow] = []
    lazy var windows = WindowLifecycle(application: application, notifications: notifications) { [unowned self] in
        let window = TestWindow()
        created.append(window)
        return window
    }

    func close(_ window: TestWindow) {
        notifications.post(name: NSWindow.willCloseNotification, object: window)
    }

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
    func testStandaloneWindowsHaveFixedChromeAndFollowActiveSpaceWithoutShowingUI() {
        let application = NSApplication.shared
        let policy = application.activationPolicy()
        let deck = Color.clear.frame(width: TastoLayout.windowWidth, height: 400)
        let main = TastoAppWindow(deck: deck)
        let settings = TastoAppWindow(title: "Settings", size: SettingsWindowController.size)
        XCTAssertEqual(main.contentView?.frame.size, NSSize(width: TastoLayout.windowWidth, height: 400))
        XCTAssertFalse(main.isOpaque)
        XCTAssertEqual(settings.contentView?.frame.size, SettingsWindowController.size)
        for window in [main, settings] {
            XCTAssertFalse(window.isVisible)
            XCTAssertTrue(window.collectionBehavior.contains(.moveToActiveSpace))
            XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertTrue(window.styleMask.contains([.titled, .closable, .miniaturizable, .fullSizeContentView]))
            XCTAssertFalse(window.styleMask.contains(.resizable))
            XCTAssertEqual(window.titleVisibility, .hidden)
            XCTAssertTrue(window.titlebarAppearsTransparent)
            XCTAssertTrue(window.isMovableByWindowBackground)
            XCTAssertFalse(window.isRestorable)
            XCTAssertFalse(window.isReleasedWhenClosed)
            window.close()
        }
        XCTAssertFalse(AppLifecycleDelegate().applicationShouldTerminateAfterLastWindowClosed(application))
        XCTAssertEqual(application.activationPolicy(), policy)
    }

    @MainActor
    func testTrafficLightsStayInsideFullHeightGlassWhenTheDeckResizes() throws {
        _ = NSApplication.shared
        struct Deck: View {
            let height: CGFloat
            var body: some View {
                Color.white.frame(width: TastoLayout.windowWidth, height: height)
            }
        }
        let window = TastoAppWindow(deck: Deck(height: 400))
        defer { window.close() }
        let backdrop = try XCTUnwrap(window.contentView as? NSVisualEffectView)
        let host = try XCTUnwrap(backdrop.subviews.compactMap { $0 as? NSHostingView<Deck> }.first)
        let frameView = try XCTUnwrap(backdrop.superview)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.hasShadow)
        XCTAssertEqual(backdrop.material, .hudWindow)
        XCTAssertEqual(backdrop.blendingMode, .behindWindow)
        XCTAssertEqual(backdrop.layer?.cornerCurve, .continuous)
        XCTAssertEqual(backdrop.layer?.masksToBounds, true)

        for height: CGFloat in [400, 507, 405] {
            host.rootView = Deck(height: height)
            window.layoutIfNeeded()
            frameView.layoutSubtreeIfNeeded()
            let glass = backdrop.convert(backdrop.bounds, to: nil)
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(glass, NSRect(x: 0, y: 0, width: TastoLayout.windowWidth, height: height))
            XCTAssertEqual(glass.size, window.frame.size)
            XCTAssertEqual(host.frame, backdrop.bounds)
            XCTAssertGreaterThan(glass.maxY, window.contentLayoutRect.maxY)

            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try XCTUnwrap(window.standardWindowButton(type))
                let rect = button.convert(button.bounds, to: nil)
                XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(rect.isEmpty)
                XCTAssertTrue(glass.insetBy(dx: 8, dy: 8).contains(rect))
                XCTAssertEqual(glass.maxY - rect.midY, 26, accuracy: 2)
            }
            let settings = NSPoint(x: glass.maxX - 26, y: glass.maxY - 26)
            XCTAssertTrue(try XCTUnwrap(frameView.hitTest(settings)).isDescendant(of: host))
        }
    }

    @MainActor
    func testGlassWindowBitmapClipsAllFourCornersWithoutClippingEdges() throws {
        _ = NSApplication.shared
        let window = TastoAppWindow(deck: Color.white.frame(width: TastoLayout.windowWidth, height: 400))
        defer { window.close() }
        let frame = try XCTUnwrap(window.contentView?.superview)
        window.layoutIfNeeded()
        frame.displayIfNeeded()
        // This window never goes onscreen, so commit the hosting view's pending layer updates here.
        CATransaction.flush()
        let width = Int(frame.bounds.width)
        let height = Int(frame.bounds.height)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Render the actual window layer tree, including AppKit's titlebar and the material mask.
        try XCTUnwrap(frame.layer).render(in: context)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        for x in [0, width - 1] {
            for y in [0, height - 1] {
                XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: x, y: y)).alphaComponent, 0)
            }
            XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: x, y: height / 2)).alphaComponent, 0.9)
        }
        for y in [0, height - 1] {
            XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: width / 2, y: y)).alphaComponent, 0.9)
        }
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testColdLaunchAndImmediateRepeatedCloseReopenWithoutMenuBar() throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let menuBar = MenuBarVisibility(defaults: defaults)
        menuBar.showInMenuBar = false
        let app = WindowFixture()
        app.windows.didFinishLaunching(with: launchEvent(nil)) { XCTFail("Finder launches are interactive") }
        for iteration in 1...10 {
            XCTAssertEqual(app.created.count, iteration)
            let main = try XCTUnwrap(app.created.last)
            XCTAssertEqual(main.events, ["center", "key", "front"])
            XCTAssertEqual(main.frame.origin, NSPoint(x: 428, y: 240))
            XCTAssertTrue(app.windows.hasKeyWindow)
            app.close(main)
            // willClose arrives while AppKit may still report this window as key.
            XCTAssertTrue(main.isVisible)
            XCTAssertFalse(app.windows.hasKeyWindow)
            app.windows.reopen()
            XCTAssertFalse(app.created.last === main)
            XCTAssertFalse(menuBar.isInserted)
        }
        XCTAssertEqual(app.application.activations, 11)
    }

    @MainActor
    func testLoginIsSilentUntilExplicitReopen() {
        let app = WindowFixture()
        var logins = 0
        app.windows.didFinishLaunching(with: launchEvent(keyAELaunchedAsLogInItem)) { logins += 1 }
        XCTAssertEqual(logins, 1)
        XCTAssertTrue(app.created.isEmpty)
        XCTAssertEqual(app.application.activations, 0)
        XCTAssertFalse(app.windows.hasKeyWindow)
        app.windows.reopen()
        XCTAssertEqual(app.created.count, 1)
        XCTAssertTrue(app.windows.hasKeyWindow)
    }

    @MainActor
    func testUnrelatedWindowsCannotSatisfyReopenOrResumeLoginAlerts() {
        let app = WindowFixture()
        let auxiliary = TestWindow()
        auxiliary.isVisible = true
        auxiliary.isKeyWindow = true
        app.notifications.post(name: NSWindow.didBecomeKeyNotification, object: auxiliary)
        XCTAssertFalse(app.windows.hasKeyWindow)
        app.windows.reopen()
        app.close(auxiliary)
        app.windows.reopen()
        XCTAssertEqual(app.created.count, 1)
        XCTAssertTrue(auxiliary.events.isEmpty)
        XCTAssertTrue(app.windows.hasKeyWindow)
    }

    @MainActor
    func testReopenPreservesPositionOnSameScreenAndCentersAcrossDisplaysAndSpaces() throws {
        let app = WindowFixture()
        app.windows.reopen()
        let main = try XCTUnwrap(app.created.first)
        main.frame.origin = NSPoint(x: 150, y: 150)
        main.events = []
        app.windows.reopen()
        XCTAssertEqual(main.frame.origin, NSPoint(x: 150, y: 150))
        XCTAssertEqual(main.events, ["key", "front"])

        main.isOnActiveSpace = false
        main.events = []
        app.windows.reopen()
        XCTAssertEqual(main.frame.origin, NSPoint(x: 428, y: 240))
        XCTAssertEqual(main.events, ["center", "key", "front"])

        app.application.activeScreenFrame = NSRect(x: -1200, y: 0, width: 1200, height: 900)
        app.windows.reopen()
        XCTAssertEqual(main.frame.origin, NSPoint(x: -772, y: 250))
        XCTAssertEqual(app.application.activations, 4)
        XCTAssertEqual(app.created.count, 1)
    }

    @MainActor
    func testFinderPrefersKeyWindowWhileMenuBarCanExplicitlyOpenMain() throws {
        let app = WindowFixture()
        let settings = TestWindow()
        app.windows.showSettings(settings)
        app.windows.reopen()
        XCTAssertTrue(app.created.isEmpty)
        XCTAssertEqual(settings.events, ["center", "key", "front", "key", "front"])

        settings.isKeyWindow = false
        app.windows.showMain()
        let main = try XCTUnwrap(app.created.first)
        app.windows.reopen()
        XCTAssertEqual(main.events, ["center", "key", "front", "key", "front"])
        app.close(main)
        app.windows.reopen()
        XCTAssertTrue(settings.isKeyWindow)
        XCTAssertEqual(app.created.count, 1)
        app.close(settings)
        app.windows.reopen()
        XCTAssertEqual(app.created.count, 2)
    }

    @MainActor
    func testReusedSettingsWindowRegistersAgainAfterClose() {
        let app = WindowFixture()
        let settings = TestWindow()
        for _ in 0..<2 {
            app.windows.showSettings(settings)
            XCTAssertTrue(app.windows.hasKeyWindow)
            app.close(settings)
            XCTAssertFalse(app.windows.hasKeyWindow)
            settings.isVisible = false
        }
        XCTAssertTrue(app.created.isEmpty)
        XCTAssertEqual(app.application.activations, 2)
    }

    @MainActor
    func testReopenPrefersVisibleWindowToMinimizedWindow() throws {
        let app = WindowFixture()
        app.windows.reopen()
        let main = try XCTUnwrap(app.created.first)
        let settings = TestWindow()
        app.windows.showSettings(settings)
        settings.isMiniaturized = true
        main.isKeyWindow = false
        app.windows.reopen()
        XCTAssertTrue(settings.isMiniaturized)
        XCTAssertTrue(main.isKeyWindow)
        app.close(main)
        app.windows.reopen()
        XCTAssertFalse(settings.isMiniaturized)
        XCTAssertEqual(settings.events.suffix(3), ["restore", "key", "front"])
        XCTAssertEqual(app.created.count, 1)
    }

    @MainActor
    func testHiddenMinimizedMainRestoresOnlyOnExplicitReopen() throws {
        let app = WindowFixture()
        app.windows.reopen()
        let main = try XCTUnwrap(app.created.first)
        app.application.isHidden = true
        main.isMiniaturized = true
        main.isVisible = false
        main.events = []
        app.notifications.post(name: NSWindow.didChangeOcclusionStateNotification, object: main)
        XCTAssertFalse(app.windows.hasKeyWindow)
        XCTAssertEqual(app.application.unhides, 0)
        XCTAssertEqual(app.application.activations, 1)
        app.windows.reopen()
        XCTAssertEqual(app.application.unhides, 1)
        XCTAssertEqual(app.application.activations, 2)
        XCTAssertEqual(main.events, ["restore", "center", "key", "front"])
        XCTAssertTrue(app.windows.hasKeyWindow)
        XCTAssertEqual(app.created.count, 1)
    }

    @MainActor
    func testWindowCommandsTargetOnlyTheKeyStandaloneWindow() throws {
        let app = WindowFixture()
        let settings = TestWindow()
        var settingsRequests = 0
        func send(_ characters: String?, _ flags: NSEvent.ModifierFlags = .command,
                  repeated: Bool = false) -> Bool {
            app.windows.handleKeyEquivalent(characters, modifiers: flags, isRepeat: repeated) {
                settingsRequests += 1
                app.windows.showSettings(settings)
            }
        }
        for key in ["w", ",", "q"] { XCTAssertFalse(send(key)) }
        app.windows.showMain()
        let main = try XCTUnwrap(app.created.first)
        XCTAssertFalse(send(nil))
        XCTAssertFalse(send("c"))
        XCTAssertFalse(send("w", []))
        XCTAssertFalse(send("q", [.shift, .command]))
        XCTAssertFalse(send(",", [.option, .command]))
        XCTAssertFalse(send("w", [.control, .command]))
        XCTAssertEqual(settingsRequests, 0)
        XCTAssertEqual(app.application.terminations, 0)

        XCTAssertTrue(send(","))
        main.isKeyWindow = false
        XCTAssertTrue(send(","))
        XCTAssertEqual(settingsRequests, 2)
        XCTAssertTrue(send("w"))
        XCTAssertEqual(settings.events.last, "close")
        XCTAssertFalse(main.events.contains("close"))
        app.close(settings)
        main.isKeyWindow = true
        XCTAssertTrue(send("w", repeated: true))
        XCTAssertFalse(main.events.contains("close"))
        XCTAssertTrue(send("W", [.command, .capsLock]))
        XCTAssertEqual(main.events.last, "close")
        app.close(main)
        XCTAssertFalse(send("q"))
        XCTAssertEqual(app.application.terminations, 0)
    }

    @MainActor
    func testCommandQRequiresAVisibleKeyWindowAndDoesNotRepeat() {
        for isSettings in [true, false] {
            let app = WindowFixture()
            if isSettings { app.windows.showSettings(TestWindow()) } else { app.windows.showMain() }
            func quit(repeated: Bool = false) -> Bool {
                app.windows.handleKeyEquivalent("q", modifiers: .command, isRepeat: repeated) { XCTFail() }
            }
            app.application.isHidden = true
            XCTAssertFalse(quit())
            app.application.isHidden = false
            XCTAssertTrue(quit(repeated: true))
            XCTAssertEqual(app.application.terminations, 0)
            XCTAssertTrue(quit())
            XCTAssertEqual(app.application.terminations, 1)
        }
    }

    @MainActor
    func testQuitRejectsLatePresentations() {
        let app = WindowFixture()
        app.windows.reopen()
        app.windows.terminate()
        app.windows.reopen()
        app.windows.showMain()
        let settings = TestWindow()
        app.windows.showSettings(settings)
        XCTAssertFalse(app.windows.hasKeyWindow)
        XCTAssertTrue(settings.events.isEmpty)
        XCTAssertEqual(app.created.count, 1)
        XCTAssertEqual(app.application.activations, 1)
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
