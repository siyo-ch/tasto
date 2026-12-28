import AppKit
import IOBluetooth
import XCTest
@testable import Tasto

final class LicenseTests: XCTestCase {
    private func isolatedDefaults() throws -> (UserDefaults, String) {
        let domain = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
        return (defaults, domain)
    }

    @MainActor
    func testEachLegacyPreferenceAloneAndTogetherGrantsPermanentAccess() throws {
        let evidence: [String: Any] = [
            "tasto.shortcutBindings": try JSONEncoder().encode(ShortcutTable()),
            "tasto.pinnedDevices": ["demo"],
            "tasto.preferredDeviceAddress": "demo",
            "tasto.hasCompletedOnboarding": false,
            "tasto.lastUpdateCheckTimestamp": 1_700_000_123.0,
            "tasto.hotkeyModifier": HotkeyModifier.option.rawValue,
            "tasto.autoCheckUpdates": false,
            "tasto.dismissedUpdateVersion": "1.1.1",
            "SUHasLaunchedBefore": true,
            "SULastCheckTime": Date(),
            "tasto.hotkeysEnabled": true,
            "tasto.showHUD": false,
            "tasto.broadcastAllConnected": false
        ]
        for snapshot in evidence.map({ [$0.key: $0.value] }) + [evidence] {
            let (defaults, domain) = try isolatedDefaults()
            defaults.setPersistentDomain(snapshot, forName: domain)
            LegacyMigration.run(defaults: defaults, domain: domain, official: true, testing: false)
            XCTAssertEqual(defaults.string(forKey: LegacyMigration.key), LegacyMigration.legacyComplimentary.rawValue,
                           "\(snapshot.keys)")
            for key in snapshot.keys { defaults.removeObject(forKey: key) }
            LegacyMigration.run(defaults: defaults, domain: domain, official: true, testing: false)
            let license = LicenseManager(defaults: defaults, official: true)
            XCTAssertEqual(license.status, .legacyComplimentary)
            license.recordSuccessfulUse(at: Date())
            XCTAssertNil(defaults.object(forKey: "tasto.license.usageDays"))
            XCTAssertTrue(license.access.allows())
        }
    }

    @MainActor
    func testFreshInstallStaysNewAfterShortcutInitializationAndSparkleWrites() throws {
        let (defaults, domain) = try isolatedDefaults()
        defaults.register(defaults: ["tasto.showHUD": true, "SUHasLaunchedBefore": true])
        defaults.set("unrelated", forKey: "tasto.other")
        defaults.set(Data(), forKey: "tasto.shortcutBindings")
        defaults.set("", forKey: "tasto.preferredDeviceAddress")
        defaults.set("invalid", forKey: "tasto.hotkeyModifier")
        defaults.set(["invalid": "type"], forKey: "tasto.pinnedDevices")
        defaults.set("invalid", forKey: "tasto.autoCheckUpdates")
        defaults.set(false, forKey: "tasto.lastUpdateCheckTimestamp")
        LegacyMigration.run(defaults: defaults, domain: domain, official: true, testing: false)
        XCTAssertEqual(defaults.string(forKey: LegacyMigration.key), LegacyMigration.migratedAsNewInstall.rawValue)
        _ = ShortcutTable.load(from: defaults)
        defaults.set(Date(), forKey: "SULastCheckTime")
        defaults.set(true, forKey: "tasto.hasCompletedOnboarding")
        LegacyMigration.run(defaults: defaults, domain: domain, official: true, testing: false)
        XCTAssertEqual(LicenseManager(defaults: defaults, official: true).status, .trial(remaining: 5, lastDay: false))
    }

    @MainActor
    func testEmptyDomainAndSkippedMigrationHosts() throws {
        let (defaults, domain) = try isolatedDefaults()
        LegacyMigration.run(defaults: defaults, domain: domain, official: true)
        LegacyMigration.run(defaults: defaults, domain: domain, official: false, testing: false)
        XCTAssertNil(defaults.object(forKey: LegacyMigration.key))
        LegacyMigration.run(defaults: defaults, domain: domain, official: true, testing: false)
        XCTAssertEqual(defaults.string(forKey: LegacyMigration.key), LegacyMigration.migratedAsNewInstall.rawValue)
        let license = LicenseManager(defaults: defaults)
        #if TASTO_LICENSE_ENFORCED
        XCTAssertEqual(license.status, .trial(remaining: 5, lastDay: false))
        XCTAssertTrue(license.configurationMissing)
        #else
        XCTAssertEqual(license.status, .openSourceBuild)
        XCTAssertFalse(license.configurationMissing)
        #endif
        XCTAssertFalse(license.status.permitsAutomaticUpdates)
    }

    @MainActor
    func testOnlyFiveDistinctLocalUseDaysAndMidnightCutoff() throws {
        let (defaults, _) = try isolatedDefaults()
        let calendar = Calendar(identifier: .gregorian)
        func local(_ day: Int, hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 7, day: day, hour: hour))!
        }
        var clock = local(1)
        let client = CreemLicenseClient { _ in
            XCTFail("A trial must not contact the licensing service")
            throw URLError(.notConnectedToInternet)
        }
        let license = LicenseManager(defaults: defaults, official: true, client: client, now: { clock })
        XCTAssertEqual(license.status, .trial(remaining: 5, lastDay: false))
        for (index, day) in [2, 6, 9, 12, 27].enumerated() {
            clock = local(day)
            license.refresh()
            XCTAssertEqual(license.status, .trial(remaining: 5 - index, lastDay: false))
            for hour in [0, 0, 7, 9, 9, 23] {
                clock = local(day, hour: hour)
                license.recordSuccessfulUse(at: clock)
                XCTAssertTrue(license.access.allows(at: clock))
            }
            XCTAssertEqual(license.status, .trial(remaining: 5 - index, lastDay: index == 4))
            XCTAssertEqual(defaults.stringArray(forKey: "tasto.license.usageDays")?.count, index + 1)
        }
        let dates = ["2026-07-02", "2026-07-06", "2026-07-09", "2026-07-12", "2026-07-27"]
        XCTAssertEqual(defaults.stringArray(forKey: "tasto.license.usageDays"), dates)
        XCTAssertTrue(license.access.allows(at: local(28).addingTimeInterval(-0.01)))
        clock = local(28)
        XCTAssertFalse(license.access.allows(at: clock), "Do not wait for a main-thread calendar notification")
        license.refresh()
        XCTAssertEqual(license.status, .trialExpired)
        license.recordSuccessfulUse(at: clock)
        XCTAssertEqual(defaults.stringArray(forKey: "tasto.license.usageDays"), dates)
        let relaunched = LicenseManager(defaults: defaults, official: true, now: { clock })
        XCTAssertEqual(relaunched.status, .trialExpired)
        let source = LicenseManager(defaults: defaults, official: false, now: { clock })
        XCTAssertEqual(source.status, .openSourceBuild)
        XCTAssertTrue(source.access.allows(at: clock))
        XCTAssertFalse(source.status.canActivate)
        XCTAssertFalse(source.status.permitsAutomaticUpdates)
    }

    func testOnlySuccessfulHIDPressCounts() {
        for command in MediaCommand.allCases {
            XCTAssertTrue(HIDReportKind.press(command).recordsUse(result: kIOReturnSuccess))
            XCTAssertFalse(HIDReportKind.release(command).recordsUse(result: kIOReturnSuccess))
            XCTAssertFalse(HIDReportKind.press(command).recordsUse(result: kIOReturnError))
        }
        XCTAssertFalse(HIDReportKind.protocolReply("PRESS").recordsUse(result: kIOReturnSuccess))
    }

    func testExpiredTapPassesPressHoldAndReleaseBackToMac() throws {
        let access = CommandAccess()
        let context = GlobalHotkeyMonitor.CallbackContext(
            handler: { _, _ in XCTFail("Expired shortcuts must not fire") }, log: { _ in },
            access: access, liveFlags: { .maskAlternate }
        )
        access.update(.trialExpired, today: DateInterval(start: Date(), duration: 60))
        for data in [0x0a00, 0x0a01, 0x0b00, 0x10a00, 0x10b00, 0x100a00, 0x100b00] {
            let event = try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: .option, timestamp: 5, windowNumber: 0,
                context: nil, subtype: 8, data1: data, data2: -1
            )?.cgEvent)
            XCTAssertFalse(GlobalHotkeyMonitor.shouldConsume(event, type: event.type, context: context))
        }
        access.update(.activated(maskedKey: "…"), today: DateInterval(start: Date(), duration: 60))
        XCTAssertTrue(access.allows())
    }
}
