import CryptoKit
import Foundation

enum LicenseFailure: Error, Equatable {
    case configuration, offline, invalidKey, deviceLimit, wrongProduct, service
}

struct LicenseConfiguration: Equatable, Codable {
    let productHash: String
    let baseURL: URL

    init?(info: [String: Any]) {
        guard let hash = info["TastoLicenseProductSHA256"] as? String,
              hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let base = (info["TastoLicenseAPIBaseURL"] ?? "https://api.creem.io") as? String,
              ["https://api.creem.io", "https://test-api.creem.io"].contains(base),
              let url = URL(string: base) else { return nil }
        productHash = hash
        baseURL = url
    }

    static func digest(_ product: String) -> String {
        SHA256.hash(data: Data(product.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct LicenseActivation: Codable {
    let key: String
    let instanceID: String
    let configuration: LicenseConfiguration

    var maskedKey: String { key.count > 8 ? "…\(key.suffix(4))" : "…\(key.suffix(1))" }
}

private final class NoLicenseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CreemLicenseClient {
    typealias Request = (URLRequest) async throws -> (Data, Int)

    private static let session = URLSession(configuration: .ephemeral, delegate: NoLicenseRedirects(), delegateQueue: nil)
    private let request: Request
    let configuration: LicenseConfiguration?

    init(configuration: LicenseConfiguration? = LicenseConfiguration(info: Bundle.main.infoDictionary ?? [:]),
         request: @escaping Request = { request in
             let (data, response) = try await session.data(for: request)
             return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
         }) {
        self.configuration = configuration
        self.request = request
    }

    private struct Response: Decodable {
        struct Instance: Decodable {
            let id: String
            let status: String?
        }
        struct License: Decodable {
            let product_id: String?
            let status: String?
            let instance: Instance?
        }
        let license: License?
        let product_id: String?
        let status: String?
        let instance: Instance?
        let success: Bool?

        var product: String? { license?.product_id ?? product_id }
        var licenseStatus: String? { license?.status ?? status }
        var device: Instance? { license?.instance ?? instance }
    }

    func activate(_ input: String, deviceName: String) async throws -> LicenseActivation {
        guard let configuration else { throw LicenseFailure.configuration }
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LicenseFailure.invalidKey }
        let response = try await post("activate", ["key": key, "instance_name": deviceName])
        guard response.success != false, response.licenseStatus == "active" else { throw LicenseFailure.invalidKey }
        guard let product = response.product, !product.isEmpty else { throw LicenseFailure.service }
        let instanceID = response.device?.id.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let activation = LicenseActivation(key: key, instanceID: instanceID, configuration: configuration)
        guard LicenseConfiguration.digest(product) == configuration.productHash else {
            // Every successful activation creates a seat, even for a different product.
            // Return only the instance created by this request.
            if !instanceID.isEmpty { try? await deactivate(activation) }
            throw LicenseFailure.wrongProduct
        }
        guard !instanceID.isEmpty, response.device?.status == nil || response.device?.status == "active"
        else { throw LicenseFailure.service }
        return activation
    }

    func deactivate(_ activation: LicenseActivation) async throws {
        guard configuration == activation.configuration else { throw LicenseFailure.configuration }
        let response = try await post("deactivate", ["key": activation.key, "instance_id": activation.instanceID])
        if let id = response.device?.id, id != activation.instanceID { throw LicenseFailure.service }
        if let product = response.product,
           LicenseConfiguration.digest(product) != activation.configuration.productHash {
            throw LicenseFailure.wrongProduct
        }
        // Creem can return a license still active on other Macs and a nullable instance.
        let returnedLicense = response.product != nil && response.licenseStatus == "active"
        guard response.success != false,
              response.success == true || response.device?.status == "deactivated" || returnedLicense
                || response.licenseStatus == "inactive" || response.licenseStatus == "deactivated"
        else { throw LicenseFailure.service }
    }

    private func post(_ action: String, _ body: [String: String]) async throws -> Response {
        guard let configuration else { throw LicenseFailure.configuration }
        var message = URLRequest(url: configuration.baseURL.appending(path: "v1/client/licenses/\(action)"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        message.httpMethod = "POST"
        message.setValue("application/json", forHTTPHeaderField: "Content-Type")
        message.httpBody = try JSONEncoder().encode(body)
        let data: Data
        let status: Int
        do {
            (data, status) = try await request(message)
        } catch {
            throw LicenseFailure.offline
        }
        guard (200..<300).contains(status) else {
            if [400, 401, 403, 404, 409, 422].contains(status) {
                let reason = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
                if reason.contains("limit") || reason.contains("maximum") || reason.contains("too many activations") {
                    throw LicenseFailure.deviceLimit
                }
                throw LicenseFailure.invalidKey
            }
            throw LicenseFailure.service
        }
        if status == 204 && action == "deactivate" {
            return Response(license: nil, product_id: nil, status: nil, instance: nil, success: true)
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw LicenseFailure.service
        }
        return response
    }
}
