import Combine
import XCTest
@testable import Tasto

@MainActor
private final class TestUpdateController: UpdateControlling {
    @Published var available = true
    @Published var automatic = true
    private(set) var checks = 0

    var checkAvailability: AnyPublisher<Bool, Never> { $available.eraseToAnyPublisher() }
    var automaticChecks: AnyPublisher<Bool, Never> { $automatic.eraseToAnyPublisher() }

    func setAutomaticChecks(_ enabled: Bool) { automatic = enabled }
    func checkNow() { checks += 1 }
}

final class UpdateCheckerTests: XCTestCase {
    @MainActor
    func testXCTestDoesNotStartAnUpdater() async {
        let checker = UpdateChecker(logger: LogStore())
        XCTAssertFalse(checker.isAvailable)
        XCTAssertFalse(checker.canCheckForUpdates)
        checker.checkForUpdates()
        checker.setAutomaticChecks(true)
        XCTAssertFalse(checker.autoCheckEnabled)
    }

    @MainActor
    func testOnlyApplicationBundlesOutsideTestHostsCanStart() async {
        let app = URL(fileURLWithPath: "/Applications/Tasto.app")
        func canStart(_ url: URL, type: String? = "APPL", testKey: String? = nil, loaded: Bool = false) -> Bool {
            UpdateChecker.canStart(
                bundleURL: url, packageType: type,
                environment: testKey.map { [$0: "test"] } ?? [:], xctestLoaded: loaded
            )
        }
        XCTAssertTrue(canStart(app))
        XCTAssertFalse(canStart(app, type: nil))
        XCTAssertFalse(canStart(app, type: "BNDL"))
        XCTAssertFalse(canStart(URL(fileURLWithPath: "/tmp/Tasto")))
        XCTAssertFalse(canStart(URL(fileURLWithPath: "/tmp/TastoTests.xctest")))
        XCTAssertFalse(canStart(app, loaded: true))
        for key in ["XCTestConfigurationFilePath", "XCTestSessionIdentifier", "XCTestBundlePath"] {
            XCTAssertFalse(canStart(app, testKey: key))
        }
    }

    @MainActor
    func testManualCheckFollowsAvailabilityAndShowsInstalledBuild() async {
        let controller = TestUpdateController()
        controller.available = false
        let checker = UpdateChecker(
            logger: LogStore(), controller: controller, currentVersion: "1.2.3", build: "42"
        )
        XCTAssertEqual(checker.versionLabel, "v1.2.3 (Build 42)")
        XCTAssertTrue(checker.isAvailable)
        XCTAssertFalse(checker.canCheckForUpdates)
        checker.checkForUpdates()
        XCTAssertEqual(controller.checks, 0)
        controller.available = true
        XCTAssertTrue(checker.canCheckForUpdates)
        checker.checkForUpdates()
        controller.available = false
        checker.checkForUpdates()
        XCTAssertEqual(controller.checks, 1)
    }

    @MainActor
    func testAutomaticChecksTrackBothSettingsAndUpdaterChanges() async {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller)
        XCTAssertTrue(checker.autoCheckEnabled)
        checker.setAutomaticChecks(false)
        XCTAssertFalse(controller.automatic)
        XCTAssertFalse(checker.autoCheckEnabled)
        controller.automatic = true
        XCTAssertTrue(checker.autoCheckEnabled)
    }

    @MainActor
    func testMigrationPreservesOptOutWithoutOverwritingSparklePreferences() async throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertNil(defaults.object(forKey: "SUEnableAutomaticChecks"))

        defaults.set(false, forKey: "tasto.autoCheckUpdates")
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertEqual(defaults.object(forKey: "SUEnableAutomaticChecks") as? Bool, false)
        defaults.set(true, forKey: "SUEnableAutomaticChecks")
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: "SUEnableAutomaticChecks"))
    }

    func testBundledUpdateConfiguration() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(info["SUFeedURL"] as? String, "https://tasto.dev/appcast.xml")
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86_400)
        let publicKey = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: publicKey)?.count, 32)
    }
}
