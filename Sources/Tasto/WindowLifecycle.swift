import AppKit
import Combine

@MainActor
protocol TastoWindow: AnyObject {
    var isVisible: Bool { get }
    var isKeyWindow: Bool { get }
    var isMiniaturized: Bool { get }
    func deminiaturize(_ sender: Any?)
    func makeKeyAndOrderFront(_ sender: Any?)
}

extension NSWindow: TastoWindow {}

@MainActor
protocol TastoApplication: AnyObject {
    var isHidden: Bool { get }
    func unhide(_ sender: Any?)
    func activationPolicy() -> NSApplication.ActivationPolicy
    @discardableResult func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool
    func activate(ignoringOtherApps flag: Bool)
}

extension NSApplication: TastoApplication {}

/// Only the main scene's configurator and SettingsWindowController register windows.
/// In particular, becoming key never registers a menu, HUD, sheet or Sparkle window.
@MainActor
final class WindowLifecycle: ObservableObject {
    private struct Entry {
        weak var window: (any TastoWindow)?
        var presented: Bool
    }

    private enum MainPresentation {
        case idle, requested, opening, retryRequested
        var isRequested: Bool { self == .requested || self == .retryRequested }
    }
    private var mainPresentation = MainPresentation.idle
    private var retryAfter = ContinuousClock.now
    private weak var openingMainWindow: (any TastoWindow)?
    // A close and a fresh reopen can both happen before SwiftUI renders again.
    @Published private(set) var mainWindowRequest = 0

    private var entries: [Entry] = []
    private var observers = Set<AnyCancellable>()
    private var refreshPending = false
    private var terminating = false
    private let application: any TastoApplication

    init(application: any TastoApplication, notifications: NotificationCenter = .default) {
        self.application = application
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            notifications.publisher(for: name)
                .sink { [weak self] note in
                    guard let self, let window = note.object as? TastoWindow,
                          let index = self.entries.firstIndex(where: { $0.window === window }) else { return }
                    if name == NSWindow.willCloseNotification {
                        // willClose runs before isVisible changes. Remove this instance
                        // immediately, including when Settings reuses it next turn.
                        self.entries.remove(at: index)
                        if self.openingMainWindow === window {
                            self.openingMainWindow = nil
                            self.mainPresentation = .idle
                        }
                    } else {
                        self.noteFirstPresentation(at: index)
                    }
                    self.scheduleRefresh()
                }
                .store(in: &observers)
        }
    }

    func registerMain(_ window: any TastoWindow) {
        guard !terminating else { return }
        // A late attachment can satisfy the first request before SwiftUI consumes the retry.
        if mainPresentation == .retryRequested { mainPresentation = .opening }
        if mainPresentation == .opening && openingMainWindow == nil { openingMainWindow = window }
        register(window, presented: window.isVisible)
        scheduleRefresh()
    }

    func showSettings(_ window: any TastoWindow) {
        guard !terminating else { return }
        if mainPresentation.isRequested { mainPresentation = .idle }
        if application.isHidden { application.unhide(nil) }
        register(window, presented: true)
        focus(window)
    }

    private func register(_ window: any TastoWindow, presented: Bool) {
        entries.removeAll { $0.window == nil }
        if let index = entries.firstIndex(where: { $0.window === window }) {
            if presented { entries[index].presented = true }
        } else {
            entries.append(Entry(window: window, presented: presented))
        }
    }

    var hasKeyWindow: Bool {
        !terminating && !application.isHidden && entries.contains { entry in
            guard let window = entry.window else { return false }
            return window.isKeyWindow && window.isVisible && !window.isMiniaturized
        }
    }

    // Visibility is evidence of the first presentation only. Cmd-H, Hide Others
    // and minimization don't close an already presented window.
    private func noteFirstPresentation(at index: Int) {
        guard !entries[index].presented, let window = entries[index].window, window.isVisible else { return }
        entries[index].presented = true
        // SwiftUI can present a main view that attached before openWindow.
        if mainPresentation == .opening && openingMainWindow == nil { openingMainWindow = window }
    }

    private func preferredOpenWindow() -> (any TastoWindow)? {
        for index in entries.indices { noteFirstPresentation(at: index) }
        let open = entries.filter(\.presented).compactMap(\.window)
        let visible = open.filter { $0.isVisible && !$0.isMiniaturized }
        return visible.first(where: \.isKeyWindow) ?? visible.last
            ?? open.last(where: { !$0.isMiniaturized }) ?? open.last
    }

    func didFinishLaunching(with event: NSAppleEventDescriptor?, onLogin: () -> Void) {
        if LaunchAtLoginController.isLoginLaunch(event) { onLogin() } else { reopen() }
    }

    func reopen(at now: ContinuousClock.Instant = .now) {
        guard !terminating else { return }
        if application.isHidden { application.unhide(nil) }
        if let window = preferredOpenWindow() {
            focus(window)
            return
        }
        switch mainPresentation {
        case .idle: mainPresentation = .requested
        case .opening where openingMainWindow == nil && now >= retryAfter:
            mainPresentation = .retryRequested
        default: return
        }
        mainWindowRequest += 1
    }

    func openMainIfNeeded(_ open: () -> Void) {
        guard mainPresentation.isRequested, !terminating else { return }
        guard preferredOpenWindow() == nil else {
            mainPresentation = .idle
            return
        }
        // openWindow has no completion. Coalesce a burst, then allow only an
        // explicit reopen to retry if SwiftUI never attached a window.
        mainPresentation = .opening
        retryAfter = .now + .milliseconds(500)
        open()
    }

    private func focus(_ window: any TastoWindow) {
        transition(to: .regular)
        application.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    private func scheduleRefresh() {
        guard !refreshPending, !terminating else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.terminating else { return }
            self.refreshPending = false
            guard let window = self.preferredOpenWindow() else {
                return self.transition(to: .accessory)
            }
            let openedMain = self.openingMainWindow === window
            if openedMain {
                self.openingMainWindow = nil
                self.mainPresentation = .idle
            }
            guard openedMain || self.application.activationPolicy() != .regular else { return }
            if self.application.isHidden || window.isMiniaturized || !window.isVisible {
                self.transition(to: .regular)
            } else {
                self.focus(window)
            }
        }
    }

    private func transition(to newPolicy: NSApplication.ActivationPolicy) {
        if application.activationPolicy() != newPolicy {
            application.setActivationPolicy(newPolicy)
        }
    }

    func terminate() {
        terminating = true
        observers.removeAll()
        mainPresentation = .idle
    }
}
