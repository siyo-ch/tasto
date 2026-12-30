import AppKit
import Combine
import XCTest
@testable import Tasto

@MainActor
private final class TestUpdateController: UpdateControlling {
    @Published var available = true
    @Published var automatic = true
    var sessionInProgress = false
    private(set) var checks = 0
    private(set) var focuses = 0

    var checkAvailability: AnyPublisher<Bool, Never> { $available.eraseToAnyPublisher() }
    var automaticChecks: AnyPublisher<Bool, Never> { $automatic.eraseToAnyPublisher() }

    func setAutomaticChecks(_ enabled: Bool) { automatic = enabled }
    func checkNow() {
        checks += 1
        sessionInProgress = true
    }
    func showInFocus() { focuses += 1 }
}

@MainActor
private final class TestUpdateApplication {
    let notifications = NotificationCenter()
    var active = false
    var menuVisible = false
    var activatesSynchronously = false
    private(set) var activations = 0

    func presenter(for updater: UpdateChecker) -> ManualUpdatePresenter {
        ManualUpdatePresenter(updater: updater, dismissMenu: {
            defer { self.menuVisible = false }
            return self.menuVisible
        }, isActive: { self.active }, activate: {
            XCTAssertFalse(self.menuVisible)
            self.activations += 1
            if self.activatesSynchronously { self.becomeActive() }
        }, notifications: notifications)
    }

    func becomeActive() {
        active = true
        notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    func nextTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

final class UpdateCheckerTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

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
        #if TASTO_LICENSE_ENFORCED
        XCTAssertTrue(canStart(app))
        #else
        XCTAssertFalse(canStart(app))
        #endif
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
    func testTrialNeverStartsSparkleUntilManualClickAndBlocksScheduledRequests() async throws {
        for status: LicenseStatus in [.trial(remaining: 5, lastDay: false), .trial(remaining: 3, lastDay: false),
                                     .trial(remaining: 1, lastDay: true), .trialExpired] {
            let controller = TestUpdateController()
            var starts = 0
            let checker = UpdateChecker(logger: LogStore(), controller: nil, makeController: { _ in
                starts += 1
                return controller
            }, defaults: try isolatedDefaults())
            checker.configure(for: status)
            XCTAssertTrue(checker.responds(to: NSSelectorFromString("updater:mayPerformUpdateCheck:error:")))
            XCTAssertEqual(starts, 0)
            XCTAssertFalse(checker.autoCheckEnabled)
            XCTAssertFalse(checker.permits(.updatesInBackground))
            XCTAssertFalse(checker.permits(.updateInformation))
            XCTAssertEqual(checker.permits(.updates), Distribution.official)
            checker.checkForUpdates()
            XCTAssertEqual(starts, Distribution.official ? 1 : 0)
            XCTAssertEqual(controller.checks, Distribution.official ? 1 : 0)
            XCTAssertFalse(checker.permits(.updatesInBackground))
            XCTAssertFalse(checker.permits(.updateInformation))
            checker.setAutomaticChecks(false)
            XCTAssertTrue(controller.automatic, "Preserve the saved update preference")
        }
    }

    @MainActor
    func testOnlyPaidAndLegacyOfficialBuildsScheduleChecksAndDeactivationStopsThem() async throws {
        for status: LicenseStatus in [.legacyComplimentary, .activated(maskedKey: "…")] {
            let controller = TestUpdateController()
            var starts = 0
            let checker = UpdateChecker(logger: LogStore(), controller: nil, makeController: { _ in
                starts += 1
                return controller
            }, defaults: try isolatedDefaults())
            checker.configure(for: status)
            XCTAssertEqual(starts, Distribution.official ? 1 : 0)
            XCTAssertEqual(checker.permits(.updatesInBackground), Distribution.official)
            XCTAssertEqual(checker.autoCheckEnabled, Distribution.official)
            checker.configure(for: .trialExpired)
            XCTAssertFalse(checker.permits(.updatesInBackground))
            XCTAssertFalse(checker.autoCheckEnabled)
            checker.configure(for: status)
            XCTAssertEqual(starts, Distribution.official ? 1 : 0)
            checker.configure(for: .openSourceBuild)
            XCTAssertFalse(checker.canCheckForUpdates)
            checker.checkForUpdates()
            XCTAssertEqual(controller.checks, 0)
        }
    }

    @MainActor
    func testManualCheckFollowsAvailabilityAndShowsInstalledBuild() async {
        let controller = TestUpdateController()
        controller.available = false
        let checker = UpdateChecker(
            logger: LogStore(), controller: controller, currentVersion: "1.2.3", build: "42"
        )
        for language in [AppLanguage.english, .chinese] {
            XCTAssertEqual(checker.versionLabel(using: L10n(language: language)), "v1.2.3 (Build 42)")
        }
        XCTAssertEqual(checker.versionLabel(using: L10n(language: .korean)), "v1.2.3 (빌드 42)")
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
        let defaults = try isolatedDefaults()
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertNil(defaults.object(forKey: "SUEnableAutomaticChecks"))

        defaults.set(false, forKey: "tasto.autoCheckUpdates")
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertEqual(defaults.object(forKey: "SUEnableAutomaticChecks") as? Bool, false)
        defaults.set(true, forKey: "SUEnableAutomaticChecks")
        UpdateChecker.migrateAutomaticChecks(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: "SUEnableAutomaticChecks"))
    }

    @MainActor
    func testBannerUsesDisplayVersionAndClearsWhenNoUpdateIsFound() async throws {
        let defaults = try isolatedDefaults()
        let checker = UpdateChecker(logger: LogStore(), controller: TestUpdateController(), defaults: defaults)

        XCTAssertFalse(checker.shouldShowBanner)
        checker.recordUpdate(displayVersion: " 1.2.0 ", version: "5", notes: "<p>Improved\n  controls.</p>")
        XCTAssertTrue(checker.shouldShowBanner)
        XCTAssertEqual(checker.availableVersion, "1.2.0")
        XCTAssertEqual(checker.availableSummary, "Improved controls.")

        checker.clearAvailableUpdate()
        XCTAssertFalse(checker.shouldShowBanner)
        XCTAssertNil(checker.availableVersion)
        XCTAssertNil(checker.availableSummary)
        checker.dismissBanner()
        XCTAssertNil(checker.dismissedUpdateVersion)
    }

    @MainActor
    func testBannerFallsBackToBuildAndBoundsSummary() async throws {
        let defaults = try isolatedDefaults()
        let checker = UpdateChecker(logger: LogStore(), controller: TestUpdateController(), defaults: defaults)

        checker.recordUpdate(displayVersion: " \n", version: " 5 ", notes: String(repeating: "新", count: 140))
        XCTAssertEqual(checker.availableVersion, "5")
        XCTAssertEqual(checker.availableSummary?.count, 120)
        XCTAssertEqual(checker.availableSummary?.last, "…")
        checker.recordUpdate(displayVersion: "", version: "", notes: nil)
        XCTAssertFalse(checker.shouldShowBanner)
        XCTAssertNil(checker.availableSummary)
    }

    @MainActor
    func testDismissalSurvivesRepeatedChecksAndRelaunchOnlyForThatVersion() async throws {
        let defaults = try isolatedDefaults()
        let first = UpdateChecker(logger: LogStore(), controller: TestUpdateController(), defaults: defaults)
        first.recordUpdate(displayVersion: "1.2.0", version: "5", notes: nil)
        first.dismissBanner()
        XCTAssertEqual(first.dismissedUpdateVersion, "1.2.0")
        XCTAssertFalse(first.shouldShowBanner)
        first.recordUpdate(displayVersion: "1.2.0", version: "5", notes: "Revised notes")
        XCTAssertFalse(first.shouldShowBanner)

        let next = UpdateChecker(logger: LogStore(), controller: TestUpdateController(), defaults: defaults)
        next.recordUpdate(displayVersion: "1.2.0", version: "5", notes: nil)
        XCTAssertFalse(next.shouldShowBanner)
        next.clearAvailableUpdate()
        next.recordUpdate(displayVersion: "1.2.1", version: "6", notes: nil)
        XCTAssertEqual(next.availableVersion, "1.2.1")
        XCTAssertTrue(next.shouldShowBanner)
    }

    @MainActor
    func testBannerForwardsToSparkleOnlyWhileVisibleAndReady() async throws {
        let defaults = try isolatedDefaults()
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: defaults)
        checker.installAvailableUpdate()
        XCTAssertEqual(controller.checks, 0)
        controller.available = false
        checker.recordUpdate(displayVersion: "1.2.0", version: "5", notes: nil)
        checker.installAvailableUpdate()
        XCTAssertEqual(controller.checks, 0)
        controller.available = true
        checker.installAvailableUpdate()
        XCTAssertEqual(controller.checks, 1)
        checker.dismissBanner()
        checker.installAvailableUpdate()
        XCTAssertEqual(controller.checks, 1)
        XCTAssertEqual(controller.focuses, 0)
        controller.sessionInProgress = false
        checker.checkForUpdates()
        XCTAssertEqual(controller.checks, 2)
    }

    @MainActor
    func testOnlyImmediateAccessoryRemindersAtLoginAreDeferred() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        XCTAssertTrue(checker.supportsGentleScheduledUpdateReminders)
        for selector in ["updater:didFindValidUpdate:",
                         "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
                         "standardUserDriverWillHandleShowingUpdate:forUpdate:state:"] {
            XCTAssertTrue(checker.responds(to: NSSelectorFromString(selector)))
        }
        for immediate in [true, false] {
            XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: immediate, policy: .regular))
            XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: immediate, policy: .accessory))
        }
        let app = TestUpdateApplication()
        checker.beginSilentLogin { app.active }
        XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: true, policy: .regular))
        XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: false, policy: .regular))
        XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: false, policy: .accessory))
        XCTAssertFalse(checker.shouldShowScheduledUpdate(immediateFocus: true, policy: .accessory))
        app.becomeActive()
        checker.resumeLoginReminderIfActive()
        XCTAssertTrue(checker.shouldShowScheduledUpdate(immediateFocus: true, policy: .accessory))
        XCTAssertEqual(controller.focuses, 0)
    }

    @MainActor
    func testDeferredLoginAlertReachesActiveWindowWithoutMenuOrBanner() async throws {
        let controller = TestUpdateController()
        let defaults = try isolatedDefaults()
        defaults.tastoShowInMenuBar = false
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: defaults)
        let app = TestUpdateApplication()
        checker.beginSilentLogin { app.active }
        controller.sessionInProgress = true
        checker.recordUpdate(displayVersion: "2", version: "9", notes: nil)
        checker.deferLoginReminder()
        XCTAssertTrue(checker.shouldShowBanner)
        checker.dismissBanner()
        XCTAssertFalse(checker.shouldShowBanner)
        checker.resumeLoginReminderIfActive()
        XCTAssertEqual(controller.checks, 0)
        XCTAssertEqual(controller.focuses, 0)
        app.becomeActive()
        checker.resumeLoginReminderIfActive()
        checker.resumeLoginReminderIfActive()
        XCTAssertEqual(controller.checks, 0)
        XCTAssertEqual(controller.focuses, 1)
    }

    @MainActor
    func testDelayedLoginCallbackAndManualCheckNeverPresentTheSameSessionTwice() async throws {
        for manual in [false, true] {
            let controller = TestUpdateController()
            let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
            let app = TestUpdateApplication()
            checker.beginSilentLogin { app.active }
            controller.sessionInProgress = true
            if manual {
                checker.deferLoginReminder()
                checker.checkForUpdates()
            }
            app.becomeActive()
            checker.resumeLoginReminderIfActive()
            if !manual { checker.deferLoginReminder() }
            checker.resumeLoginReminderIfActive()
            XCTAssertEqual(controller.focuses, 1)
            XCTAssertEqual(controller.checks, 0)
        }
    }

    @MainActor
    func testLateLoginCallbackCannotOvertakeManualCheckOrTrialRestriction() async throws {
        for manual in [true, false] {
            let controller = TestUpdateController()
            let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
            checker.beginSilentLogin { true }
            controller.sessionInProgress = true
            if manual {
                checker.checkForUpdates()
            } else {
                checker.configure(for: .trialExpired)
                XCTAssertFalse(checker.permits(.updatesInBackground))
            }
            checker.deferLoginReminder()
            checker.resumeLoginReminderIfActive()
            XCTAssertEqual(controller.focuses, manual ? 1 : 0)
            XCTAssertEqual(controller.checks, 0)
        }
    }

    @MainActor
    func testCompletedLoginReminderCannotRefocusALaterSession() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        checker.beginSilentLogin { app.active }
        controller.sessionInProgress = true
        checker.deferLoginReminder()
        checker.standardUserDriverWillFinishUpdateSession()
        app.becomeActive()
        checker.resumeLoginReminderIfActive()
        XCTAssertEqual(controller.focuses, 0)
        XCTAssertEqual(controller.checks, 0)
    }

    @MainActor
    func testMenuClickWaitsForActivationAndRefocusesExistingUpdateOnlyOnce() async throws {
        let controller = TestUpdateController()
        controller.sessionInProgress = true
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        let presenter = app.presenter(for: checker)
        app.menuVisible = true
        checker.recordUpdate(displayVersion: "2", version: "2", notes: nil)
        await app.nextTurn()
        XCTAssertTrue(app.menuVisible)
        XCTAssertEqual(app.activations, 0)
        XCTAssertEqual(controller.focuses, 0)

        presenter.installAvailableUpdate()
        XCTAssertFalse(app.menuVisible)
        XCTAssertEqual(app.activations, 0)
        presenter.installAvailableUpdate()
        await app.nextTurn()
        XCTAssertEqual(app.activations, 1)
        presenter.checkForUpdates()
        XCTAssertEqual(controller.focuses, 0)
        app.becomeActive()
        app.becomeActive()
        await app.nextTurn()
        XCTAssertEqual(controller.focuses, 1)
        XCTAssertEqual(controller.checks, 0)
    }

    @MainActor
    func testActiveWindowAndSettingsReuseProgressUntilSessionEnds() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        app.active = true
        let presenter = app.presenter(for: checker)
        presenter.checkForUpdates()
        XCTAssertEqual(controller.checks, 1)
        checker.recordUpdate(displayVersion: "2", version: "2", notes: nil)
        presenter.installAvailableUpdate()
        presenter.checkForUpdates()
        XCTAssertEqual(controller.focuses, 2)
        XCTAssertEqual(controller.checks, 1)
        XCTAssertEqual(app.activations, 0)
        controller.sessionInProgress = false
        presenter.checkForUpdates()
        XCTAssertEqual(controller.checks, 2)
    }

    @MainActor
    func testManualCheckHandlesSynchronousActivationAndSessionStartingDuringDismissal() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        app.menuVisible = true
        app.activatesSynchronously = true
        let presenter = app.presenter(for: checker)
        presenter.checkForUpdates()
        controller.sessionInProgress = true
        await app.nextTurn()
        await app.nextTurn()
        XCTAssertEqual(app.activations, 1)
        XCTAssertEqual(controller.focuses, 1)
        XCTAssertEqual(controller.checks, 0)
    }

    @MainActor
    func testCancelledSessionOrLostReadinessNeverStartsAnotherCheckOnActivation() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        let presenter = app.presenter(for: checker)
        controller.sessionInProgress = true
        presenter.checkForUpdates()
        await app.nextTurn()
        controller.sessionInProgress = false
        app.becomeActive()
        await app.nextTurn()
        app.active = false
        presenter.checkForUpdates()
        await app.nextTurn()
        controller.available = false
        app.becomeActive()
        await app.nextTurn()
        XCTAssertEqual(app.activations, 2)
        XCTAssertEqual(controller.focuses, 0)
        XCTAssertEqual(controller.checks, 0)
    }

    @MainActor
    func testDisabledAndCancelledRequestsLeaveNoActivationObserver() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        let presenter = app.presenter(for: checker)
        app.menuVisible = true
        controller.available = false
        presenter.checkForUpdates()
        await app.nextTurn()
        XCTAssertTrue(app.menuVisible)
        XCTAssertEqual(app.activations, 0)
        controller.available = true
        presenter.checkForUpdates()
        await app.nextTurn()
        XCTAssertEqual(app.activations, 1)
        presenter.cancel()
        app.becomeActive()
        await app.nextTurn()
        XCTAssertEqual(controller.checks, 0)
        presenter.checkForUpdates()
        XCTAssertEqual(controller.checks, 1)
    }

    @MainActor
    func testHideOrResignDiscardsManualRequestAndAllowsAFreshClick() async throws {
        let controller = TestUpdateController()
        let checker = UpdateChecker(logger: LogStore(), controller: controller, defaults: try isolatedDefaults())
        let app = TestUpdateApplication()
        let presenter = app.presenter(for: checker)
        for event in [NSApplication.willHideNotification, NSApplication.willResignActiveNotification] {
            app.active = false
            presenter.checkForUpdates()
            await app.nextTurn()
            app.notifications.post(name: event, object: nil)
            app.becomeActive()
            await app.nextTurn()
            XCTAssertEqual(controller.checks, 0)
        }
        app.active = false
        presenter.checkForUpdates()
        await app.nextTurn()
        XCTAssertEqual(app.activations, 3)
        XCTAssertEqual(controller.checks, 0)
        app.becomeActive()
        await app.nextTurn()
        XCTAssertEqual(controller.checks, 1)
    }

    func testBannerCopyDoesNotDuplicateVersionPrefix() {
        XCTAssertEqual(L10n(language: .english).updateBannerTitle(version: "1.2.0"), "Tasto v1.2.0 available")
        XCTAssertEqual(L10n(language: .chinese).updateBannerTitle(version: "v1.2.0"), "发现 Tasto v1.2.0")
    }

    func testHeaderPillShowsTheSameVersionInBothLanguages() {
        let english = L10n(language: .english)
        let chinese = L10n(language: .chinese)
        for version in ["1.2.0", "v1.2.0", "V1.2.0"] {
            XCTAssertEqual(english.updateVersionLabel(version), "v1.2.0")
            XCTAssertEqual(chinese.updateVersionLabel(version), "v1.2.0")
        }
        XCTAssertEqual(english.installUpdateHelp(version: "1.2.0"), "Update to Tasto v1.2.0")
        XCTAssertEqual(chinese.installUpdateHelp(version: "v1.2.0"), "更新到 Tasto v1.2.0")
        XCTAssertEqual(english.dismissUpdate, "Dismiss this version")
        XCTAssertEqual(chinese.dismissUpdate, "忽略此版本")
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
