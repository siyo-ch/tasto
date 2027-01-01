import Foundation
import CoreServices
import ServiceManagement

@MainActor
final class LaunchAtLoginController: ObservableObject {
    // Read the launch event during applicationDidFinishLaunching. Registration
    // alone says nothing about whether this particular launch was automatic.
    nonisolated static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventClass == kCoreEventClass && event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var requiresApproval: Bool = false
    @Published private(set) var statusError: String?

    private let logger: LogStore

    #if DEBUG
    init(previewLogger: LogStore) {
        logger = previewLogger
    }
    #endif

    init(logger: LogStore) {
        self.logger = logger
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            isEnabled = true
            requiresApproval = false
            statusError = nil
        case .requiresApproval:
            isEnabled = true
            requiresApproval = true
            statusError = nil
        case .notRegistered, .notFound:
            isEnabled = false
            requiresApproval = false
        @unknown default:
            isEnabled = false
            requiresApproval = false
        }
    }

    func setEnabled(_ desired: Bool) {
        statusError = nil
        do {
            if desired {
                try SMAppService.mainApp.register()
                logger.log(.system, "Launch at Login enabled.")
            } else {
                try SMAppService.mainApp.unregister()
                logger.log(.system, "Launch at Login disabled.")
            }
            refresh()
        } catch {
            refresh()
            statusError = error.localizedDescription
            logger.log(.system, "Launch at Login update failed: \(error.localizedDescription)")
        }
    }

    func openLoginItemsSettings() {
        logger.log(.system, "Opening macOS Login Items settings…")
        SMAppService.openSystemSettingsLoginItems()
    }
}
