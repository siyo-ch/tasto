import AppKit
import Combine
import Foundation
import Sparkle

@MainActor
protocol UpdateControlling: AnyObject {
    var checkAvailability: AnyPublisher<Bool, Never> { get }
    var automaticChecks: AnyPublisher<Bool, Never> { get }
    var sessionInProgress: Bool { get }
    func setAutomaticChecks(_ enabled: Bool)
    func checkNow()
    func showInFocus()
}

extension SPUStandardUpdaterController: UpdateControlling {
    var checkAvailability: AnyPublisher<Bool, Never> {
        updater.publisher(for: \.canCheckForUpdates).eraseToAnyPublisher()
    }

    var automaticChecks: AnyPublisher<Bool, Never> {
        updater.publisher(for: \.automaticallyChecksForUpdates).eraseToAnyPublisher()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
    }

    func checkNow() {
        checkForUpdates(nil)
    }

    var sessionInProgress: Bool { updater.sessionInProgress }

    func showInFocus() {
        userDriver.showUpdateInFocus()
    }
}

@MainActor
final class UpdateChecker: NSObject, ObservableObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private struct PendingUpdate {
        let version: String
        let summary: String?
    }

    private static let dismissedVersionKey = "tasto.dismissedUpdateVersion"
    private let defaults: UserDefaults
    private var controller: UpdateControlling?
    private let makeController: ((UpdateChecker) -> UpdateControlling)?
    private enum LoginReminder { case none, silent, foreground, deferred }
    private var loginReminder = LoginReminder.none
    private var hasActiveWindow: @MainActor () -> Bool = { false }
    private enum Mode { case disabled, manualOnly, automatic }
    @Published private var mode = Mode.automatic
    private let logger: LogStore
    let currentVersion: String
    private let build: String?

    func versionLabel(using l10n: L10n) -> String {
        "v\(currentVersion)" + (build.map { " (\(l10n.buildLabel) \($0))" } ?? "")
    }

    @Published private var controllerReady = false
    @Published private var automaticPreference = false
    @Published private var pendingUpdate: PendingUpdate?
    @Published private(set) var dismissedUpdateVersion: String?

    var isAvailable: Bool { mode != .disabled && (controller != nil || makeController != nil) }
    var canCheckForUpdates: Bool { isAvailable && (controller == nil || controllerReady) }
    var sessionInProgress: Bool { controller?.sessionInProgress == true }
    var autoCheckEnabled: Bool { mode == .automatic && automaticPreference }
    var availableVersion: String? { pendingUpdate?.version }
    var availableSummary: String? { pendingUpdate?.summary }
    var shouldShowBanner: Bool {
        guard let availableVersion else { return false }
        return availableVersion != dismissedUpdateVersion
    }

    convenience init(logger: LogStore, status: LicenseStatus = .openSourceBuild) {
        let bundle = Bundle.main
        let supported = Self.canStart(
            bundleURL: bundle.bundleURL,
            packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
            environment: ProcessInfo.processInfo.environment,
            xctestLoaded: NSClassFromString("XCTestCase") != nil
        )
        self.init(logger: logger, controller: nil, makeController: supported ? { delegate in
            SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: delegate)
        } : nil)
        configure(for: status)
    }

    func configure(for status: LicenseStatus) {
        if !status.permitsAutomaticUpdates { loginReminder = .none }
        guard Distribution.official, status != .openSourceBuild else {
            mode = .disabled
            clearAvailableUpdate()
            return
        }
        // No Sparkle instance is created on trial launch, including after the last day.
        mode = status.permitsAutomaticUpdates ? .automatic : .manualOnly
        if mode == .automatic { startIfNeeded() }
    }

    private func startIfNeeded() {
        guard controller == nil, let makeController else { return }
        Self.migrateAutomaticChecks(in: defaults)
        attach(makeController(self))
    }

    init(
        logger: LogStore,
        controller: UpdateControlling?,
        makeController: ((UpdateChecker) -> UpdateControlling)? = nil,
        defaults: UserDefaults = .standard,
        currentVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.0",
        build: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    ) {
        self.makeController = makeController
        self.logger = logger
        self.defaults = defaults
        self.dismissedUpdateVersion = defaults.string(forKey: Self.dismissedVersionKey)
        self.currentVersion = currentVersion
        self.build = build
        super.init()
        if let controller { attach(controller) }
    }

    private func attach(_ controller: UpdateControlling) {
        self.controller = controller
        controller.checkAvailability.assign(to: &$controllerReady)
        controller.automaticChecks.assign(to: &$automaticPreference)
    }

    static func canStart(
        bundleURL: URL, packageType: String?, environment: [String: String], xctestLoaded: Bool
    ) -> Bool {
        Distribution.official && bundleURL.pathExtension == "app" && packageType == "APPL"
            && !Distribution.isTestHost(environment, xctestLoaded: xctestLoaded)
    }

    // After a manual check or deactivation the same Sparkle scheduler can still be alive.
    func permits(_ check: SPUUpdateCheck) -> Bool {
        mode == .automatic || (mode == .manualOnly && check == .updates)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard permits(updateCheck) else { throw CocoaError(.userCancelled) }
    }

    // Preserve an explicit preference from the old checker before Sparkle starts its scheduler.
    static func migrateAutomaticChecks(in defaults: UserDefaults) {
        guard defaults.object(forKey: "SUEnableAutomaticChecks") == nil,
              let previous = defaults.object(forKey: "tasto.autoCheckUpdates") as? Bool else { return }
        defaults.set(previous, forKey: "SUEnableAutomaticChecks")
    }

    func setAutomaticChecks(_ enabled: Bool) {
        guard mode == .automatic else { return }
        controller?.setAutomaticChecks(enabled)
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        loginReminder = .none
        startIfNeeded()
        guard controllerReady, let controller else { return }
        // Sparkle can re-enable the button while its checking or download UI is open.
        if controller.sessionInProgress {
            logger.log(.system, "Showing the current Tasto update…")
            controller.showInFocus()
            return
        }
        logger.log(.system, "Checking for Tasto updates…")
        controller.checkNow()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard mode != .disabled else { return }
        recordUpdate(displayVersion: item.displayVersionString, version: item.versionString,
                     notes: item.itemDescription)
    }

    // Sparkle can activate an accessory app at launch. Only defer that specific
    // alert at login. All other scheduled checks keep Sparkle's native behavior.
    func beginSilentLogin(hasActiveWindow: @escaping @MainActor () -> Bool) {
        guard mode == .automatic else { return }
        self.hasActiveWindow = hasActiveWindow
        loginReminder = .silent
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func shouldShowScheduledUpdate(immediateFocus: Bool, policy: NSApplication.ActivationPolicy) -> Bool {
        !(loginReminder == .silent && policy == .accessory && immediateFocus)
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        shouldShowScheduledUpdate(immediateFocus: immediateFocus, policy: NSApp.activationPolicy())
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate item: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate && !state.userInitiated { deferLoginReminder() }
    }

    func deferLoginReminder() {
        // A manual check or session completion may already have consumed it.
        guard loginReminder == .silent || loginReminder == .foreground else { return }
        loginReminder = .deferred
        // Sparkle delivers the delegate callback one turn later. The user may
        // have opened a window in between the decision and this callback.
        resumeLoginReminderIfActive()
    }

    func resumeLoginReminderIfActive() {
        guard loginReminder == .silent || loginReminder == .deferred, hasActiveWindow() else { return }
        if loginReminder == .silent {
            loginReminder = .foreground
            return
        }
        // Hiding the menu icon or dismissing the pill must not strand a session.
        guard mode == .automatic, sessionInProgress, canCheckForUpdates else { return }
        loginReminder = .none
        controller?.showInFocus()
    }

    func standardUserDriverWillFinishUpdateSession() {
        loginReminder = .none
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        clearAvailableUpdate()
    }

    func recordUpdate(displayVersion: String, version: String, notes: String?) {
        let display = displayVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = display.isEmpty ? version.trimmingCharacters(in: .whitespacesAndNewlines) : display
        guard !resolved.isEmpty else {
            clearAvailableUpdate()
            return
        }

        // Keep inline appcast notes as bounded plain text, without loading HTML or remote resources.
        let text = String((notes ?? "").prefix(2048))
            .replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let summary = text.count > 120 ? String(text.prefix(119)) + "…" : text
        pendingUpdate = PendingUpdate(version: resolved, summary: summary.isEmpty ? nil : summary)
    }

    func clearAvailableUpdate() {
        pendingUpdate = nil
    }

    func dismissBanner() {
        guard let availableVersion else { return }
        dismissedUpdateVersion = availableVersion
        defaults.set(availableVersion, forKey: Self.dismissedVersionKey)
    }

    func installAvailableUpdate() {
        guard shouldShowBanner else { return }
        checkForUpdates()
    }
}
