import AppKit
import Combine

/// Only explicit button presses pass through this presenter. Sparkle owns scheduled checks.
@MainActor
final class ManualUpdatePresenter {
    private let updater: UpdateChecker
    private let dismissMenu: () -> Bool
    private let isActive: @MainActor () -> Bool
    private let activate: @MainActor () -> Void
    private let notifications: NotificationCenter
    private var pending: AnyCancellable?

    init(updater: UpdateChecker, dismissMenu: @escaping () -> Bool,
         isActive: @escaping @MainActor () -> Bool = { NSApp.isActive },
         activate: @escaping @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) },
         notifications: NotificationCenter = .default) {
        self.updater = updater
        self.dismissMenu = dismissMenu
        self.isActive = isActive
        self.activate = activate
        self.notifications = notifications
    }

    func installAvailableUpdate() {
        guard updater.shouldShowBanner else { return }
        present(updater.installAvailableUpdate)
    }

    func checkForUpdates() {
        present(updater.checkForUpdates)
    }

    private func present(_ action: @escaping () -> Void) {
        guard updater.canCheckForUpdates else { return }
        let dismissed = dismissMenu()
        guard pending == nil else { return }
        if !dismissed, isActive() {
            action()
            return
        }

        // If a download ended while waiting for focus, don't turn a refocus into
        // a new network check. A session that started meanwhile can be reused.
        let focusOnly = updater.sessionInProgress
        let canPresent = { [updater] in
            updater.canCheckForUpdates && (!focusOnly || updater.sessionInProgress)
        }

        // Let MenuBarExtra finish restoring focus before requesting activation.
        pending = Just(()).receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self else { return }
            guard canPresent() else { return self.cancel() }
            if self.isActive() {
                self.cancel()
                action()
                return
            }

            // Subscribe before activation, which may complete synchronously.
            // The timeout only drops a stale request and never presents UI.
            let cancelled = self.notifications.publisher(for: NSApplication.willHideNotification)
                .merge(with: self.notifications.publisher(for: NSApplication.willResignActiveNotification))
            self.pending = self.notifications.publisher(for: NSApplication.didBecomeActiveNotification)
                .receive(on: DispatchQueue.main)
                .prefix(untilOutputFrom: cancelled)
                .prefix(1)
                .timeout(.seconds(3), scheduler: DispatchQueue.main)
                .sink(receiveCompletion: { [weak self] _ in self?.cancel() }, receiveValue: { [weak self] _ in
                    guard let self, self.isActive(), canPresent() else { return }
                    action()
                })
            self.activate()
        }
    }

    func cancel() {
        pending = nil
    }
}
