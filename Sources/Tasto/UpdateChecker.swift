import Combine
import Foundation
import Sparkle

@MainActor
protocol UpdateControlling: AnyObject {
    var checkAvailability: AnyPublisher<Bool, Never> { get }
    var automaticChecks: AnyPublisher<Bool, Never> { get }
    func setAutomaticChecks(_ enabled: Bool)
    func checkNow()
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
}

@MainActor
final class UpdateChecker: NSObject, ObservableObject, SPUUpdaterDelegate {
    private struct PendingUpdate {
        let version: String
        let summary: String?
    }

    private static let dismissedVersionKey = "tasto.dismissedUpdateVersion"
    private let defaults: UserDefaults
    private var controller: UpdateControlling?
    private let logger: LogStore
    let currentVersion: String
    let versionLabel: String
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var autoCheckEnabled = false
    @Published private var pendingUpdate: PendingUpdate?
    @Published private(set) var dismissedUpdateVersion: String?

    var isAvailable: Bool { controller != nil }
    var availableVersion: String? { pendingUpdate?.version }
    var availableSummary: String? { pendingUpdate?.summary }
    var shouldShowBanner: Bool {
        guard let availableVersion else { return false }
        return availableVersion != dismissedUpdateVersion
    }

    convenience init(logger: LogStore) {
        self.init(logger: logger, controller: nil)
        let bundle = Bundle.main
        guard Self.canStart(
            bundleURL: bundle.bundleURL,
            packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
            environment: ProcessInfo.processInfo.environment,
            xctestLoaded: NSClassFromString("XCTestCase") != nil
        ) else { return }

        Self.migrateAutomaticChecks(in: defaults)
        attach(SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        ))
    }

    init(
        logger: LogStore,
        controller: UpdateControlling?,
        defaults: UserDefaults = .standard,
        currentVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.0",
        build: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    ) {
        self.logger = logger
        self.defaults = defaults
        self.dismissedUpdateVersion = defaults.string(forKey: Self.dismissedVersionKey)
        self.currentVersion = currentVersion
        self.versionLabel = "v\(currentVersion)" + (build.map { " (Build \($0))" } ?? "")
        super.init()
        if let controller { attach(controller) }
    }

    private func attach(_ controller: UpdateControlling) {
        self.controller = controller
        controller.checkAvailability.assign(to: &$canCheckForUpdates)
        controller.automaticChecks.assign(to: &$autoCheckEnabled)
    }

    static func canStart(
        bundleURL: URL, packageType: String?, environment: [String: String], xctestLoaded: Bool
    ) -> Bool {
        bundleURL.pathExtension == "app" && packageType == "APPL" && !xctestLoaded
            && environment["XCTestConfigurationFilePath"] == nil
            && environment["XCTestBundlePath"] == nil
            && environment["XCTestSessionIdentifier"] == nil
    }

    // Preserve an explicit preference from the old checker before Sparkle starts its scheduler.
    static func migrateAutomaticChecks(in defaults: UserDefaults) {
        guard defaults.object(forKey: "SUEnableAutomaticChecks") == nil,
              let previous = defaults.object(forKey: "tasto.autoCheckUpdates") as? Bool else { return }
        defaults.set(previous, forKey: "SUEnableAutomaticChecks")
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.setAutomaticChecks(enabled)
    }

    func checkForUpdates() {
        guard canCheckForUpdates, let controller else { return }
        logger.log(.system, "Checking for Tasto updates…")
        controller.checkNow()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        recordUpdate(displayVersion: item.displayVersionString, version: item.versionString,
                     notes: item.itemDescription)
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
