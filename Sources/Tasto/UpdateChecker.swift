import AppKit
import Foundation

struct SemanticVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "v" || $0 == "V" })
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let parts = core.split(separator: ".")
        guard (2...3).contains(parts.count) else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0 else {
            return nil
        }
        let patch: Int
        if parts.count == 3 {
            guard let parsed = Int(parts[2]), parsed >= 0 else { return nil }
            patch = parsed
        } else {
            patch = 0
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    static func isNewer(remote: String, than current: String) -> Bool {
        guard let remoteVersion = SemanticVersion(remote),
              let currentVersion = SemanticVersion(current) else {
            return false
        }
        return remoteVersion > currentVersion
    }
}

struct UpdateManifest: Decodable, Equatable, Sendable {
    let latestVersion: String
    let releaseNotes: String?
}

enum UpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(version: String, notes: String)
    case failed
}

@MainActor
final class UpdateChecker: ObservableObject {
    /// Static version endpoint — sends no cookies, device details, or purchase info.
    nonisolated static let manifestURL = URL(string: "https://tasto.dev/version.json")!

    /// Hardcoded destination prevents untrusted URL redirects from remote JSON.
    nonisolated static let portalURL = URL(string: "https://creem.io/portal/login")!

    private static let autoCheckDefaultsKey = "tasto.autoCheckUpdates"
    private static let lastCheckDefaultsKey = "tasto.lastUpdateCheckTimestamp"
    private static let dismissedVersionDefaultsKey = "tasto.dismissedUpdateVersion"
    private static let checkIntervalSeconds: TimeInterval = 24 * 60 * 60

    let currentVersion: String
    private let logger: LogStore
    private let defaults: UserDefaults
    private let fetchData: @Sendable (URL) async throws -> Data
    private var activeTask: Task<Void, Never>?

    @Published private(set) var state: UpdateCheckState = .idle
    @Published private(set) var dismissedVersion: String?
    @Published var autoCheckEnabled: Bool {
        didSet {
            defaults.set(autoCheckEnabled, forKey: Self.autoCheckDefaultsKey)
        }
    }

    init(
        logger: LogStore,
        currentVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0",
        defaults: UserDefaults = .standard,
        fetchData: (@Sendable (URL) async throws -> Data)? = nil
    ) {
        self.logger = logger
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.fetchData = fetchData ?? { url in
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 12
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return data
        }

        if defaults.object(forKey: Self.autoCheckDefaultsKey) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = defaults.bool(forKey: Self.autoCheckDefaultsKey)
        }
        self.dismissedVersion = defaults.string(forKey: Self.dismissedVersionDefaultsKey)
    }

    var availableVersion: String? {
        if case let .available(version, _) = state {
            return version
        }
        return nil
    }

    var availableNotes: String {
        if case let .available(_, notes) = state {
            return notes
        }
        return ""
    }

    var shouldShowBanner: Bool {
        guard let version = availableVersion else { return false }
        return dismissedVersion != version
    }

    func checkIfDue() {
        guard autoCheckEnabled else { return }
        let lastTs = defaults.double(forKey: Self.lastCheckDefaultsKey)
        if lastTs > 0, Date().timeIntervalSince1970 - lastTs < Self.checkIntervalSeconds {
            return
        }
        checkNow(manual: false)
    }

    func checkNow(manual: Bool) {
        guard state != .checking else { return }
        activeTask?.cancel()
        if manual {
            state = .checking
            logger.log(.system, "Checking for Tasto updates…")
        }

        let url = Self.manifestURL
        let fetcher = self.fetchData
        let installed = self.currentVersion

        activeTask = Task { [weak self] in
            do {
                let data = try await fetcher(url)
                let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
                guard !Task.isCancelled, let self else { return }

                self.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckDefaultsKey)

                if SemanticVersion.isNewer(remote: manifest.latestVersion, than: installed) {
                    let cleanNotes = (manifest.releaseNotes ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    self.state = .available(version: manifest.latestVersion, notes: cleanNotes)
                    if self.dismissedVersion != manifest.latestVersion {
                        self.dismissedVersion = nil
                    }
                    self.logger.log(.system, "Update available: v\(manifest.latestVersion) (installed v\(installed)).")
                } else {
                    self.state = manual ? .upToDate : .idle
                    if manual {
                        self.logger.log(.system, "Tasto v\(installed) is up to date.")
                    }
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if manual {
                    self.state = .failed
                    self.logger.log(.system, "Update check failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func dismissBanner() {
        guard let version = availableVersion else { return }
        dismissedVersion = version
        defaults.set(version, forKey: Self.dismissedVersionDefaultsKey)
    }

    func openDownloadPortal() {
        logger.log(.system, "Opening Creem Customer Portal for updates…")
        NSWorkspace.shared.open(Self.portalURL)
    }
}
