import XCTest
@testable import Tasto

final class UpdateCheckerTests: XCTestCase {
    func testSemanticVersionComparison() {
        XCTAssertFalse(SemanticVersion.isNewer(remote: "0.0.0", than: "1.0.0"))
        XCTAssertFalse(SemanticVersion.isNewer(remote: "1.0.0", than: "1.0.0"))
        XCTAssertFalse(SemanticVersion.isNewer(remote: "0.9.9", than: "1.0.0"))
        XCTAssertTrue(SemanticVersion.isNewer(remote: "1.0.1", than: "1.0.0"))
        XCTAssertTrue(SemanticVersion.isNewer(remote: "1.2.0", than: "1.0.9"))
        XCTAssertTrue(SemanticVersion.isNewer(remote: "1.10.0", than: "1.2.0"))
        XCTAssertTrue(SemanticVersion.isNewer(remote: "v2.0.0", than: "1.9.9"))
        XCTAssertTrue(SemanticVersion.isNewer(remote: "1.1", than: "1.0.0"))
        XCTAssertFalse(SemanticVersion.isNewer(remote: "invalid", than: "1.0.0"))
    }

    func testManifestDecodingIgnoresRemotePortalURL() throws {
        let payload = """
        {
          "latestVersion": "1.2.0",
          "releaseNotes": "Improved rotary knob pacing.",
          "portalUrl": "https://evil.example/fake.dmg"
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: payload)
        XCTAssertEqual(manifest.latestVersion, "1.2.0")
        XCTAssertEqual(manifest.releaseNotes, "Improved rotary knob pacing.")
        XCTAssertEqual(UpdateChecker.portalURL.absoluteString, "https://creem.io/portal/login")
        XCTAssertEqual(UpdateChecker.manifestURL.absoluteString, "https://tasto.dev/version.json")
    }

    @MainActor
    func testPlaceholderVersionReportsUpToDateOnManualCheck() async throws {
        let suiteName = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let payload = """
        {"latestVersion":"0.0.0","releaseNotes":"","portalUrl":"https://creem.io/portal/login"}
        """.data(using: .utf8)!

        let checker = UpdateChecker(
            logger: LogStore(),
            currentVersion: "1.0.0",
            defaults: defaults,
            fetchData: { _ in payload }
        )

        checker.checkNow(manual: true)
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(checker.state, .upToDate)
        XCTAssertFalse(checker.shouldShowBanner)
    }

    @MainActor
    func testNewerVersionSurfacesBannerAndCanBeDismissed() async throws {
        let suiteName = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let payload = """
        {"latestVersion":"1.1.0","releaseNotes":"Added Watch crown support."}
        """.data(using: .utf8)!

        let checker = UpdateChecker(
            logger: LogStore(),
            currentVersion: "1.0.0",
            defaults: defaults,
            fetchData: { _ in payload }
        )

        checker.checkNow(manual: true)
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(checker.state, .available(version: "1.1.0", notes: "Added Watch crown support."))
        XCTAssertTrue(checker.shouldShowBanner)

        checker.dismissBanner()
        XCTAssertFalse(checker.shouldShowBanner)
    }
}
