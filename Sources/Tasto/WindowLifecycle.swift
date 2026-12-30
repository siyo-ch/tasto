import AppKit
import Combine

@MainActor
protocol TastoWindow: AnyObject {
    var isVisible: Bool { get }
    var isKeyWindow: Bool { get }
    var isMiniaturized: Bool { get }
    var isOnActiveSpace: Bool { get }
    var frame: NSRect { get }
    func setFrameOrigin(_ point: NSPoint)
    func deminiaturize(_ sender: Any?)
    func makeKeyAndOrderFront(_ sender: Any?)
    func orderFrontRegardless()
    func performClose(_ sender: Any?)
}

extension NSWindow: TastoWindow {}

@MainActor
protocol TastoApplication: AnyObject {
    var isHidden: Bool { get }
    var activeScreenFrame: NSRect? { get }
    func unhide(_ sender: Any?)
    func activate(ignoringOtherApps flag: Bool)
    func terminate(_ sender: Any?)
}

extension NSApplication: TastoApplication {
    var activeScreenFrame: NSRect? {
        let location = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main)?.visibleFrame
    }
}

/// LSUIElement owns the activation policy for the entire process lifetime.
/// Only the two explicitly presented windows participate in reopen and login reminders.
@MainActor
final class WindowLifecycle {
    private let application: any TastoApplication
    private let makeMain: () -> any TastoWindow
    private var main: (any TastoWindow)?
    private var settings: (any TastoWindow)?
    private var closeObserver: AnyCancellable?
    private var terminating = false

    init(application: any TastoApplication, notifications: NotificationCenter = .default,
         makeMain: @escaping () -> any TastoWindow) {
        self.application = application
        self.makeMain = makeMain
        closeObserver = notifications.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? TastoWindow else { return }
                // willClose precedes isVisible changing. A same-turn reopen must
                // create a fresh main window even if the old one still looks visible.
                if self.main === window { self.main = nil }
                if self.settings === window { self.settings = nil }
            }
    }

    private var open: [any TastoWindow] { [main, settings].compactMap { $0 } }

    private var keyWindow: (any TastoWindow)? {
        guard !terminating, !application.isHidden else { return nil }
        return open.first { $0.isKeyWindow && $0.isVisible && !$0.isMiniaturized }
    }

    var hasKeyWindow: Bool { keyWindow != nil }

    private enum Command: String {
        case close = "w", settings = ",", quit = "q"
    }

    func handleKeyEquivalent(_ characters: String?, modifiers: NSEvent.ModifierFlags,
                             isRepeat: Bool, openSettings: () -> Void) -> Bool {
        guard modifiers.intersection([.command, .control, .option, .shift, .function]) == .command,
              let characters, let command = Command(rawValue: characters.lowercased()),
              let window = keyWindow else { return false }
        // Holding Command-W must not also close the window revealed underneath.
        guard !isRepeat else { return true }
        switch command {
        case .close: window.performClose(nil)
        case .settings: openSettings()
        case .quit: application.terminate(nil)
        }
        return true
    }

    func didFinishLaunching(with event: NSAppleEventDescriptor?, onLogin: () -> Void) {
        if LaunchAtLoginController.isLoginLaunch(event) { onLogin() } else { reopen() }
    }

    func showMain(on screen: NSScreen? = nil) {
        guard !terminating else { return }
        let window = main ?? makeMain()
        main = window
        present(window, on: screen)
    }

    func showSettings(_ window: any TastoWindow, on screen: NSScreen? = nil) {
        guard !terminating else { return }
        settings = window
        present(window, on: screen)
    }

    func reopen() {
        guard !terminating else { return }
        let windows = open
        let visible = windows.filter { $0.isVisible && !$0.isMiniaturized }
        if let window = visible.first(where: \.isKeyWindow) ?? visible.last
            ?? windows.last(where: { !$0.isMiniaturized }) ?? windows.last {
            present(window, on: nil)
        } else {
            showMain()
        }
    }

    private func present(_ window: any TastoWindow, on screen: NSScreen?) {
        // Resolve the display before activation can switch back to Tasto's old screen.
        let target = screen?.visibleFrame ?? application.activeScreenFrame
        let needsCenter = !window.isVisible || !window.isOnActiveSpace
        if application.isHidden { application.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let bounds = target, needsCenter || !bounds.contains(NSPoint(x: window.frame.midX, y: window.frame.midY)) {
            window.setFrameOrigin(NSPoint(
                x: (bounds.midX - window.frame.width / 2).rounded(),
                y: (bounds.midY - window.frame.height / 2).rounded()
            ))
        }
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func terminate() {
        terminating = true
        closeObserver = nil
        main = nil
        settings = nil
    }
}
