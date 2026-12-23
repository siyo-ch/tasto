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
final class UpdateChecker: ObservableObject {
    private let controller: UpdateControlling?
    private let logger: LogStore
    let currentVersion: String
    let versionLabel: String
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var autoCheckEnabled = false

    var isAvailable: Bool { controller != nil }

    convenience init(logger: LogStore) {
        let bundle = Bundle.main
        guard Self.canStart(
            bundleURL: bundle.bundleURL,
            packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
            environment: ProcessInfo.processInfo.environment,
            xctestLoaded: NSClassFromString("XCTestCase") != nil
        ) else {
            self.init(logger: logger, controller: nil)
            return
        }

        Self.migrateAutomaticChecks(in: .standard)
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.init(logger: logger, controller: controller)
    }

    init(
        logger: LogStore,
        controller: UpdateControlling?,
        currentVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.0",
        build: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    ) {
        self.logger = logger
        self.controller = controller
        self.currentVersion = currentVersion
        self.versionLabel = "v\(currentVersion)" + (build.map { " (Build \($0))" } ?? "")

        controller?.checkAvailability.assign(to: &$canCheckForUpdates)
        controller?.automaticChecks.assign(to: &$autoCheckEnabled)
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
}
