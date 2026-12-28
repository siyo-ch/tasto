import XCTest
@testable import Tasto

final class CreemLicenseTests: XCTestCase {
    private let product = "sample-app"
    private let base = "https://test-api.creem.io"
    private var configuration: LicenseConfiguration {
        LicenseConfiguration(info: [
            "TastoLicenseProductSHA256": LicenseConfiguration.digest(product),
            "TastoLicenseAPIBaseURL": base
        ])!
    }

    func testConfigurationValidation() throws {
        let hash = LicenseConfiguration.digest(product)
        XCTAssertEqual(hash.utf8.count, 64)
        XCTAssertEqual(hash, hash.lowercased())
        XCTAssertNil(LicenseConfiguration(info: [:]))
        for invalid in ["", String(hash.dropLast()), hash + "1", hash.uppercased(), hash + "\n",
                        String(repeating: "g", count: 64)] {
            XCTAssertNil(LicenseConfiguration(info: ["TastoLicenseProductSHA256": invalid]))
        }
        let production = try XCTUnwrap(LicenseConfiguration(info: ["TastoLicenseProductSHA256": hash]))
        XCTAssertEqual(production.baseURL.absoluteString, "https://api.creem.io")
        for invalid in ["http://api.creem.io", "https://api.creem.io/", "https://api.creem.io.example.com",
                        "https://test-api.creem.io?other", "https://api.creem.io@other.example", ""] {
            XCTAssertNil(LicenseConfiguration(info: ["TastoLicenseProductSHA256": hash, "TastoLicenseAPIBaseURL": invalid]))
        }
    }

    private func body(_ request: URLRequest) throws -> [String: String] {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        return try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
    }

    func testTopLevelAndNestedResponsesWithInstanceInsideOrOutside() async throws {
        for response in [
            #"{"status":"active","product_id":"sample-app","instance":{"id":"one","status":"active"}}"#,
            #"{"license":{"status":"active","product_id":"sample-app","instance":{"id":"one"}}}"#,
            #"{"license":{"status":"active","product_id":"sample-app"},"instance":{"id":"one"}}"#
        ] {
            let client = CreemLicenseClient(configuration: configuration) { request in
                XCTAssertEqual(request.url?.absoluteString, self.base + "/v1/client/licenses/activate")
                let body = try self.body(request)
                XCTAssertEqual(body, ["key": "placeholder", "instance_name": "Test Mac"])
                return (Data(response.utf8), 200)
            }
            let receipt = try await client.activate("  placeholder \n", deviceName: "Test Mac")
            XCTAssertEqual(receipt.key, "placeholder")
            XCTAssertEqual(receipt.instanceID, "one")
            XCTAssertEqual(receipt.maskedKey, "…lder")
        }
    }

    @MainActor
    func testActivationRelaunchOfflineThenFailedAndSuccessfulDeactivation() async throws {
        let suite = "com.tasto.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["2026-01-02", "2026-01-03", "2026-01-04", "2026-01-05", "2026-01-06"],
                     forKey: "tasto.license.usageDays")
        let client = CreemLicenseClient(configuration: configuration) { request in
            XCTAssertEqual(request.url?.lastPathComponent, "activate")
            let body = try self.body(request)
            XCTAssertEqual(body["key"], "placeholder")
            XCTAssertFalse(try XCTUnwrap(body["instance_name"]).isEmpty)
            return (Data(#"{"product_id":"sample-app","status":"active","instance":{"id":"one"}}"#.utf8), 201)
        }
        let license = LicenseManager(defaults: defaults, official: true, client: client)
        XCTAssertEqual(license.status, .trialExpired)
        try await license.activate("placeholder")
        XCTAssertEqual(license.status, .activated(maskedKey: "…lder"))
        XCTAssertTrue(license.access.allows())
        XCTAssertFalse(license.busy)
        let offline = CreemLicenseClient(configuration: configuration) { request in
            XCTAssertEqual(request.url?.lastPathComponent, "deactivate")
            throw URLError(.notConnectedToInternet)
        }
        let restored = LicenseManager(defaults: defaults, official: true, client: offline)
        XCTAssertEqual(restored.status, license.status)
        restored.refresh()
        restored.recordSuccessfulUse(at: Date())
        do {
            try await restored.deactivate()
            XCTFail("No seat was released")
        } catch {
            XCTAssertEqual(error as? LicenseFailure, .offline)
        }
        XCTAssertTrue(restored.access.allows())
        XCTAssertFalse(restored.busy)
        let online = CreemLicenseClient(configuration: configuration) { request in
            XCTAssertEqual(request.url?.absoluteString, self.base + "/v1/client/licenses/deactivate")
            let body = try self.body(request)
            XCTAssertEqual(body, ["key": "placeholder", "instance_id": "one"])
            return (Data(#"{"status":"active","instance":{"id":"one","status":"deactivated"}}"#.utf8), 200)
        }
        let retry = LicenseManager(defaults: defaults, official: true, client: online)
        try await retry.deactivate()
        XCTAssertEqual(retry.status, .trialExpired)
        XCTAssertFalse(retry.access.allows())
        XCTAssertNil(defaults.object(forKey: "tasto.license.activation"))
        XCTAssertEqual(LicenseManager(defaults: defaults, official: true, client: offline).status, .trialExpired)
    }

    func testActivationRejectsInvalidConfigurationWithoutSendingKey() async {
        let client = CreemLicenseClient(configuration: nil) { _ in
            XCTFail("Missing product configuration")
            return (Data(), 200)
        }
        do {
            _ = try await client.activate("placeholder", deviceName: "Test Mac")
            XCTFail("Accepted a missing configuration")
        } catch {
            XCTAssertEqual(error as? LicenseFailure, .configuration)
        }
    }

    func testOtherProductReturnsNewlyCreatedSeatAndRejectsKey() async {
        let returned = expectation(description: "Return the unrelated product seat")
        let client = CreemLicenseClient(configuration: configuration) { request in
            if request.url?.lastPathComponent == "deactivate" {
                let body = try self.body(request)
                XCTAssertEqual(body, ["key": "placeholder", "instance_id": "other"])
                returned.fulfill()
                return (Data(), 204)
            }
            return (Data(#"{"status":"active","product_id":"other-app","instance":{"id":"other"}}"#.utf8), 200)
        }
        do {
            _ = try await client.activate("placeholder", deviceName: "Test Mac")
            XCTFail("Accepted another product")
        } catch {
            XCTAssertEqual(error as? LicenseFailure, .wrongProduct)
        }
        await fulfillment(of: [returned], timeout: 1)
    }

    func testInvalidAndLimitedKeysOrMalformedResponseCannotActivate() async {
        let failures: [(Int, String, LicenseFailure)] = [
            (400, #"{"message":["Activation limit reached"]}"#, .deviceLimit),
            (403, #"{"code":"ACTIVATION_LIMIT_EXCEEDED"}"#, .deviceLimit),
            (404, #"{"message":["Invalid key"]}"#, .invalidKey),
            (429, "Rate limit", .service),
            (500, "error", .service),
            (200, "invalid response", .service),
            (200, #"{"status":"inactive","product_id":"sample-app","instance":{"id":"one"}}"#, .invalidKey),
            (200, #"{"status":"active","instance":{"id":"one"}}"#, .service),
            (200, #"{"status":"active","product_id":"another-app"}"#, .wrongProduct),
            (200, #"{"status":"active","product_id":"sample-app"}"#, .service),
            (200, #"{"status":"active","product_id":"sample-app","instance":{"id":""}}"#, .service),
            (200, #"{"status":"active","product_id":"sample-app","instance":{"id":"x","status":"deactivated"}}"#, .service)
        ]
        for (status, response, failure) in failures {
            let client = CreemLicenseClient(configuration: configuration) { _ in (Data(response.utf8), status) }
            do {
                _ = try await client.activate("placeholder", deviceName: "Test Mac")
                XCTFail("Accepted a failed activation")
            } catch {
                XCTAssertEqual(error as? LicenseFailure, failure)
            }
        }
    }

    func testDeactivationRejectsAmbiguousSuccessAndWrongDevice() async {
        for response in [#"{"success":false}"#, #"{"status":"active"}"#, #"{"status":"active","instance":{"id":"one","status":"active"}}"#,
                         #"{"instance":{"id":"two","status":"deactivated"}}"#, "{}"] {
            let client = CreemLicenseClient(configuration: configuration) { _ in (Data(response.utf8), 200) }
            do {
                try await client.deactivate(.init(key: "placeholder", instanceID: "one", configuration: configuration))
                XCTFail("Must retain the local license")
            } catch {
                XCTAssertEqual(error as? LicenseFailure, .service)
            }
        }
    }

    func testDeactivationCanReturnLicenseStillActiveOnAnotherMac() async throws {
        let client = CreemLicenseClient(configuration: configuration) { _ in
            (Data(#"{"product_id":"sample-app","status":"active","instance":null}"#.utf8), 200)
        }
        try await client.deactivate(.init(key: "placeholder", instanceID: "one", configuration: configuration))
    }
}
