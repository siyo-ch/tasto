import AppKit
import Combine
import os

enum Distribution {
    #if TASTO_LICENSE_ENFORCED
    static let official = true
    #else
    static let official = false
    #endif

    static func isTestHost(_ environment: [String: String], xctestLoaded: Bool) -> Bool {
        xctestLoaded || ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }
}

enum LegacyMigration: String {
    case legacyComplimentary, migratedAsNewInstall

    static let key = "tasto.license.legacyMigrationVersion"

    static func run(defaults: UserDefaults = .standard, domain: String = "com.tasto.app",
                    official: Bool = Distribution.official,
                    testing: Bool = Distribution.isTestHost(ProcessInfo.processInfo.environment,
                                                           xctestLoaded: NSClassFromString("XCTestCase") != nil)) {
        guard official, !testing, defaults.object(forKey: key) == nil else { return }
        // Registered defaults and command-line overrides are not evidence of an earlier installation.
        let snapshot = defaults.persistentDomain(forName: domain) ?? [:]
        let result: Self = snapshot.contains(where: isLegacyPreference) ? .legacyComplimentary : .migratedAsNewInstall
        defaults.set(result.rawValue, forKey: key)
    }

    private static func isLegacyPreference(_ key: String, _ value: Any) -> Bool {
        switch key {
        case "tasto.shortcutBindings":
            guard let data = value as? Data else { return false }
            return ShortcutTable.decode(data) != nil
        case "tasto.pinnedDevices":
            return value is [String]
        case "tasto.preferredDeviceAddress", "tasto.dismissedUpdateVersion":
            return (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        case "tasto.hotkeyModifier":
            return (value as? String).flatMap(HotkeyModifier.init(rawValue:)) != nil
        case "tasto.hasCompletedOnboarding", "tasto.autoCheckUpdates", "SUHasLaunchedBefore",
             "tasto.broadcastAllConnected", "tasto.showHUD", "tasto.hotkeysEnabled":
            return CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
        case "tasto.lastUpdateCheckTimestamp":
            return (value as? Double ?? 0) > 0 && CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID()
        case "SULastCheckTime":
            return value is Date
        default:
            return false
        }
    }
}

enum LicenseStatus: Equatable {
    case openSourceBuild, legacyComplimentary, activated(maskedKey: String)
    case trial(remaining: Int, lastDay: Bool), trialExpired

    var isActivated: Bool {
        if case .activated = self { return true }
        return false
    }

    var canActivate: Bool {
        switch self {
        case .trial, .trialExpired: true
        default: false
        }
    }

    var permitsAutomaticUpdates: Bool {
        switch self {
        case .legacyComplimentary, .activated: true
        case .openSourceBuild, .trial, .trialExpired: false
        }
    }
}

/// Only a wall-clock comparison crosses onto the event tap and the HID write queues.
/// The final day has a hard midnight boundary even if the main run loop is busy or asleep.
final class CommandAccess: Sendable {
    private let window = OSAllocatedUnfairLock<DateInterval?>(initialState: nil)

    func allows(at date: Date = Date()) -> Bool {
        window.withLock { interval in
            guard let interval else { return true }
            return date >= interval.start && date < interval.end
        }
    }

    func update(_ status: LicenseStatus, today: DateInterval) {
        window.withLock { interval in
            switch status {
            case .trialExpired: interval = DateInterval(start: today.start, duration: 0)
            case .trial(_, true): interval = today
            default: interval = nil
            }
        }
    }
}

@MainActor
final class LicenseManager: ObservableObject {
    private static let trialLimit = 5
    private static let daysKey = "tasto.license.usageDays"
    private static let activationKey = "tasto.license.activation"
    private let defaults: UserDefaults
    private let client: CreemLicenseClient
    private let official: Bool
    private let legacy: Bool
    private var days: Set<String>
    private var activation: LicenseActivation?
    private var observers = Set<AnyCancellable>()
    private let now: () -> Date
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    let access = CommandAccess()
    @Published private(set) var status: LicenseStatus = .openSourceBuild
    @Published private(set) var busy = false
    var configurationMissing: Bool { official && client.configuration == nil }

    init(defaults: UserDefaults = .standard, official: Bool = Distribution.official,
         client: CreemLicenseClient = CreemLicenseClient(), now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.official = official
        self.client = client
        self.now = now
        legacy = official && defaults.string(forKey: LegacyMigration.key) == LegacyMigration.legacyComplimentary.rawValue
        days = official ? Set(defaults.stringArray(forKey: Self.daysKey) ?? []) : []
        guard official else { return }
        if let data = defaults.data(forKey: Self.activationKey),
           let saved = try? JSONDecoder().decode(LicenseActivation.self, from: data),
           saved.configuration == client.configuration, !saved.key.isEmpty, !saved.instanceID.isEmpty {
            activation = saved
        }
        refresh()
        let center = NotificationCenter.default
        Publishers.MergeMany(
            center.publisher(for: .NSCalendarDayChanged),
            center.publisher(for: .NSSystemTimeZoneDidChange),
            center.publisher(for: .NSSystemClockDidChange),
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
        .store(in: &observers)
    }

    private func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func refresh() {
        guard official else { return }
        let date = now()
        guard let today = calendar.dateInterval(of: .day, for: date) else { return }
        let result: LicenseStatus
        if legacy {
            result = .legacyComplimentary
        } else if let activation {
            result = .activated(maskedKey: activation.maskedKey)
        } else {
            let usedToday = days.contains(day(date))
            let unused = Self.trialLimit - days.count
            result = unused > 0 || usedToday
                ? .trial(remaining: unused + (usedToday ? 1 : 0), lastDay: unused == 0)
                : .trialExpired
        }
        access.update(result, today: today)
        if result != status { status = result }
    }

    func recordSuccessfulUse(at date: Date) {
        guard official, !legacy, activation == nil, days.count < Self.trialLimit,
              days.insert(day(date)).inserted else { return }
        defaults.set(days.sorted(), forKey: Self.daysKey)
        refresh()
    }

    func activate(_ key: String) async throws {
        guard status.canActivate, !busy else { throw LicenseFailure.service }
        busy = true
        defer { busy = false }
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let receipt = try await client.activate(key, deviceName: name.isEmpty ? "Mac" : name)
        defaults.set(try JSONEncoder().encode(receipt), forKey: Self.activationKey)
        activation = receipt
        refresh()
    }

    func deactivate() async throws {
        guard let activation, !busy else { throw LicenseFailure.service }
        busy = true
        defer { busy = false }
        try await client.deactivate(activation)
        defaults.removeObject(forKey: Self.activationKey)
        self.activation = nil
        refresh()
    }
}
