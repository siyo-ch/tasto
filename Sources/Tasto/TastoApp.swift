import SwiftUI
import AppKit
import Combine

extension UserDefaults {
    var tastoShowInMenuBar: Bool {
        get { object(forKey: "tasto.showInMenuBar") as? Bool ?? true }
        set { set(newValue, forKey: "tasto.showInMenuBar") }
    }
}

@MainActor
final class MenuBarVisibility: ObservableObject {
    private let defaults: UserDefaults
    @Published private var visible: Bool
    private var pendingInsertion: Bool?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        visible = defaults.tastoShowInMenuBar
    }

    // Settings apply immediately and supersede any queued status item change.
    var showInMenuBar: Bool {
        get { visible }
        set {
            if pendingInsertion != nil { pendingInsertion = newValue }
            guard visible != newValue else { return }
            visible = newValue
            defaults.tastoShowInMenuBar = newValue
        }
    }

    // MenuBarExtra writes back during scene updates. Coalesce the whole batch,
    // including a reversal to the current value, before publishing anything.
    var isInserted: Bool {
        get { visible }
        set {
            if pendingInsertion != nil {
                pendingInsertion = newValue
                return
            }
            guard visible != newValue else { return }
            pendingInsertion = newValue
            DispatchQueue.main.async { [weak self] in
                guard let self, let latest = self.pendingInsertion else { return }
                self.pendingInsertion = nil
                self.showInMenuBar = latest
            }
        }
    }
}

@MainActor
final class TastoCoordinator: ObservableObject {
    lazy var windows = WindowLifecycle(application: NSApplication.shared) { [unowned self] in
        TastoAppWindow(deck: remoteDeck(.window))
    }

    func remoteDeck(_ surface: RemoteSurface) -> RemoteDeckView {
        RemoteDeckView(surface: surface, coordinator: self, license: license, hid: hid,
                       hotkeys: hotkeys, launchAtLogin: launchAtLogin)
    }

    let logger: LogStore
    let hid: ClassicHIDTransport
    let hud = FloatingHUDController()
    let launchAtLogin: LaunchAtLoginController
    let updater: UpdateChecker
    let license: LicenseManager

    lazy var hotkeys: GlobalHotkeyMonitor = {
        let monitor = GlobalHotkeyMonitor(logger: logger, access: license.access, onCycle: { [weak self] in
            self?.cycleTargetDevice()
        }) { [weak self] cmd in
            self?.send(cmd, source: .hotkey)
        }
        let hasSavedEnabled = UserDefaults.standard.object(forKey: Self.hotkeysEnabledDefaultsKey) != nil
        let shouldEnable = hasSavedEnabled
            ? UserDefaults.standard.bool(forKey: Self.hotkeysEnabledDefaultsKey)
            : monitor.isAccessibilityTrusted
        if shouldEnable {
            monitor.isEnabled = true
        }
        return monitor
    }()

    @Published var selectedSettingsTab: SettingsTab = .general
    @Published var showingActivation = false
    private let settingsWindowController = SettingsWindowController()
    weak var menuBarAnchor: NSView?
    lazy var manualUpdates = ManualUpdatePresenter(updater: updater, dismissMenu: { [weak self] in
        self?.dismissMenu() ?? false
    })

    private func dismissMenu() -> Bool {
        guard let popover = menuBarAnchor?.window, popover.isVisible else { return false }
        popover.orderOut(nil)
        return true
    }

    func reopenWindow() {
        afterDismissingMenu { $0.windows.reopen() }
    }

    func openMainWindow() {
        let screen = menuBarAnchor?.window?.screen
        afterDismissingMenu { $0.windows.showMain(on: screen) }
    }

    private func afterDismissingMenu(_ action: @escaping (TastoCoordinator) -> Void) {
        guard !hasShutDown else { return }
        if dismissMenu() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasShutDown else { return }
                action(self)
            }
        } else {
            action(self)
        }
    }

    func presentActivation() {
        guard license.status.canActivate else { return }
        hotkeys.cancelRecording()
        showingActivation = true
    }

    func openLicenseSettings() {
        let expired = license.status == .trialExpired
        hotkeys.cancelRecording()
        openSettingsWindow(tab: .general)
        if expired {
            DispatchQueue.main.async { [weak self] in self?.presentActivation() }
        }
    }

    func openSettingsWindow(tab: SettingsTab? = nil) {
        guard !hasShutDown else { return }
        if let tab { selectedSettingsTab = tab }

        // A native menu may temporarily own key focus during Customize Shortcuts.
        let keyWindow = NSApp.keyWindow
        let popover = menuBarAnchor?.window
        let source = popover?.isVisible == true ? popover : keyWindow
        let screen = source?.screen ?? NSScreen.main
        if let source, source === popover || source.className.contains("MenuBarExtra") {
            source.orderOut(nil)
            // Let menu tracking finish restoring focus before making Settings key.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasShutDown else { return }
                self.settingsWindowController.show(for: self, on: screen)
            }
        } else {
            settingsWindowController.show(for: self, on: screen)
        }
    }

    @Published private(set) var lastFeedback: CommandFeedback?
    @Published var selectedTargetAddress: String? {
        didSet {
            UserDefaults.standard.set(selectedTargetAddress, forKey: Self.preferredDeviceDefaultsKey)
            syncPreferredHydrationAddresses()
        }
    }
    @Published var broadcastToAllConnected: Bool {
        didSet {
            UserDefaults.standard.set(broadcastToAllConnected, forKey: Self.broadcastDefaultsKey)
        }
    }
    @Published private(set) var pinnedDeviceAddresses: [String] {
        didSet {
            UserDefaults.standard.set(pinnedDeviceAddresses, forKey: Self.pinnedDevicesDefaultsKey)
            syncPreferredHydrationAddresses()
        }
    }
    @Published var showHUD: Bool {
        didSet {
            UserDefaults.standard.set(showHUD, forKey: Self.showHUDDefaultsKey)
        }
    }
    let menuBar = MenuBarVisibility()
    @Published var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: Self.onboardingCompletedDefaultsKey)
        }
    }

    private var cancellables = Set<AnyCancellable>()
    private var pendingHotkeyCommand: (command: MediaCommand, date: Date)?

    private static let preferredDeviceDefaultsKey = "tasto.preferredDeviceAddress"
    private static let broadcastDefaultsKey = "tasto.broadcastAllConnected"
    private static let pinnedDevicesDefaultsKey = "tasto.pinnedDevices"
    private static let showHUDDefaultsKey = "tasto.showHUD"
    private static let hotkeysEnabledDefaultsKey = "tasto.hotkeysEnabled"
    private static let onboardingCompletedDefaultsKey = "tasto.hasCompletedOnboarding"

    // MARK: - Multi-Device Curated Views & Routing

    /// Devices surfaced directly in the quick-connect deck (active sessions + pinned + phones/tablets).
    var visibleStageDevices: [PairedClassicDevice] {
        var byKey: [String: PairedClassicDevice] = [:]
        for dev in hid.pairedDevices {
            byKey[dev.id] = dev
        }
        for dev in hid.connectedDevices where byKey[dev.id] == nil {
            byKey[dev.id] = dev
        }
        for (key, snap) in hid.sessionSnapshots where byKey[key] == nil {
            byKey[key] = PairedClassicDevice(address: key, name: snap.name)
        }

        let pinnedSet = Set(pinnedDeviceAddresses)
        let activeKeys = Set(hid.sessionSnapshots.keys)

        var selected = byKey.values.filter { dev in
            activeKeys.contains(dev.id) || pinnedSet.contains(dev.id) || dev.isLikelyMediaTarget
        }

        if selected.isEmpty {
            selected = Array(hid.pairedDevices.prefix(2))
        }

        let connectedOrder = Dictionary(
            uniqueKeysWithValues: hid.connectedDevices.enumerated().map { ($0.element.id, $0.offset) }
        )

        return selected.sorted { lhs, rhs in
            let lConn = connectedOrder[lhs.id]
            let rConn = connectedOrder[rhs.id]
            if let l = lConn, let r = rConn { return l < r }
            if lConn != nil { return true }
            if rConn != nil { return false }

            let lConnecting = hid.isConnecting(address: lhs.id)
            let rConnecting = hid.isConnecting(address: rhs.id)
            if lConnecting != rConnecting { return lConnecting }

            let lPinned = pinnedSet.contains(lhs.id)
            let rPinned = pinnedSet.contains(rhs.id)
            if lPinned != rPinned { return lPinned }

            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Other paired Bluetooth peripherals (headphones, keyboards, etc.) hidden from main deck unless added.
    var otherPairedDevices: [PairedClassicDevice] {
        let visibleKeys = Set(visibleStageDevices.map(\.id))
        return hid.pairedDevices.filter { !visibleKeys.contains($0.id) }
    }

    var isBroadcastActive: Bool {
        broadcastToAllConnected && hid.connectedCount >= 2
    }

    /// Normalized Bluetooth addresses that will receive the next volume/media command.
    var effectiveTargetAddresses: [String] {
        if isBroadcastActive {
            return hid.connectedDevices.map(\.id)
        }
        if let sel = selectedTargetAddress, hid.isConnected(address: sel) {
            return [sel]
        }
        if let first = hid.connectedDevices.first {
            return [first.id]
        }
        return []
    }

    var activeControlLabel: String {
        activeControlLabel(using: L10n())
    }

    func activeControlLabel(using l10n: L10n) -> String {
        if isBroadcastActive {
            return l10n.allConnectedTargetLabel(count: hid.connectedCount)
        }
        if let addr = effectiveTargetAddresses.first,
           let dev = hid.connectedDevices.first(where: { $0.id == addr }) {
            return dev.name
        }
        return visibleStageDevices.first?.name ?? "iPhone"
    }

    var isControllingDevice: (String) -> Bool {
        { [weak self] address in
            guard let self else { return false }
            let key = PairedClassicDevice.normalizeAddress(address)
            return self.effectiveTargetAddresses.contains(key)
        }
    }

    // MARK: - Lifecycle

    #if DEBUG
    // Keep Canvas out of the live coordinator's startup tasks and preference subscriptions.
    init(previewDevices: [PairedClassicDevice], connected: [PairedClassicDevice],
         broadcast: Bool, latencyMs: Double?) {
        let defaults = UserDefaults(suiteName: "com.tasto.device-list-preview")!
        let log = LogStore()
        logger = log
        license = LicenseManager(defaults: defaults, official: false)
        hid = ClassicHIDTransport(previewDevices: previewDevices, connected: connected,
                                  latencyMs: latencyMs, logger: log, license: license)
        launchAtLogin = LaunchAtLoginController(previewLogger: log)
        updater = UpdateChecker(logger: log, controller: nil, defaults: defaults)
        selectedTargetAddress = connected.last?.id
        broadcastToAllConnected = broadcast
        pinnedDeviceAddresses = previewDevices.map(\.id)
        showHUD = false
        hasCompletedOnboarding = true
        hotkeys = GlobalHotkeyMonitor(previewLogger: log, defaults: defaults)
    }
    #endif

    init() {
        let license = LicenseManager()
        self.license = license
        let logStore = LogStore()
        self.logger = logStore
        self.hid = ClassicHIDTransport(logger: logStore, license: license)
        self.launchAtLogin = LaunchAtLoginController(logger: logStore)
        self.updater = UpdateChecker(logger: logStore, status: license.status)

        if let savedPref = UserDefaults.standard.string(forKey: Self.preferredDeviceDefaultsKey) {
            self.selectedTargetAddress = PairedClassicDevice.normalizeAddress(savedPref)
        } else {
            self.selectedTargetAddress = nil
        }
        self.broadcastToAllConnected = UserDefaults.standard.bool(forKey: Self.broadcastDefaultsKey)
        let savedPins = UserDefaults.standard.stringArray(forKey: Self.pinnedDevicesDefaultsKey) ?? []
        self.pinnedDeviceAddresses = savedPins.map(PairedClassicDevice.normalizeAddress)

        if UserDefaults.standard.object(forKey: Self.showHUDDefaultsKey) == nil {
            self.showHUD = true
        } else {
            self.showHUD = UserDefaults.standard.bool(forKey: Self.showHUDDefaultsKey)
        }

        if UserDefaults.standard.object(forKey: Self.onboardingCompletedDefaultsKey) == nil {
            self.hasCompletedOnboarding = !savedPins.isEmpty
        } else {
            self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingCompletedDefaultsKey)
        }

        license.$status.dropFirst()
            .sink { [weak self] status in
                self?.updater.configure(for: status)
                if status == .trialExpired {
                    self?.pendingHotkeyCommand = nil
                    self?.hotkeys.cancelRecording()
                }
            }
            .store(in: &cancellables)

        syncPreferredHydrationAddresses()
        logStore.log(.system, "Tasto initialized (Multi-Device Classic BT HID ready).")

        hid.$connectedDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in
                guard let self else { return }
                for dev in connected {
                    self.pinDevice(address: dev.id)
                }
                if !connected.isEmpty && !self.hasCompletedOnboarding {
                    self.hasCompletedOnboarding = true
                }
                if let sel = self.selectedTargetAddress, connected.contains(where: { $0.id == sel }) {
                    // Keep active selection
                } else if let first = connected.first {
                    self.selectedTargetAddress = first.id
                }

                if !connected.isEmpty, let pending = self.pendingHotkeyCommand {
                    self.pendingHotkeyCommand = nil
                    if Date().timeIntervalSince(pending.date) <= 4.0 {
                        self.send(pending.command, source: .hotkey)
                    }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.hid.refreshPairedDevices()
                self?.launchAtLogin.refresh()
                self?.updater.resumeLoginReminderIfActive()
            }
            .store(in: &cancellables)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.hid.startService()
            self.hid.refreshPairedDevices()
            self.hotkeys.$isEnabled
                .dropFirst()
                .sink { enabled in
                    UserDefaults.standard.set(enabled, forKey: Self.hotkeysEnabledDefaultsKey)
                }
                .store(in: &self.cancellables)
        }
    }

    // MARK: - Device Actions

    private func syncPreferredHydrationAddresses() {
        var addresses = pinnedDeviceAddresses
        if let selectedTargetAddress {
            addresses.append(selectedTargetAddress)
        }
        hid.updatePreferredHydrationAddresses(addresses)
    }

    func pinDevice(address: String) {
        let key = PairedClassicDevice.normalizeAddress(address)
        if !pinnedDeviceAddresses.contains(key) {
            pinnedDeviceAddresses.append(key)
        }
    }

    func connect(device: PairedClassicDevice) {
        pinDevice(address: device.id)
        if !hid.isReadyToSend || selectedTargetAddress == nil {
            selectedTargetAddress = device.id
        }
        hid.connectToPairedDevice(address: device.address)
    }

    func disconnect(device: PairedClassicDevice) {
        hid.disconnectDevice(address: device.address)
    }

    func selectConnectedTarget(_ device: PairedClassicDevice) {
        guard hid.isConnected(address: device.id) else {
            connect(device: device)
            return
        }
        broadcastToAllConnected = false
        selectedTargetAddress = device.id
        logger.log(.system, "Active control target switched -> \(device.name) (0 ms)")
    }

    private func cycleTargetDevice() {
        let devices = hid.connectedDevices
        guard devices.count >= 2 else {
            logger.log(.hotkey, "Switch target requires two connected devices")
            if showHUD {
                if devices.isEmpty { hud.showDisconnected() }
                else { hud.showTarget(deviceName: activeControlLabel) }
            }
            return
        }
        let current = isBroadcastActive ? nil : effectiveTargetAddresses.first
        if let next = Self.nextTargetIndex(in: devices.map(\.id), current: current) {
            selectConnectedTarget(devices[next])
        } else {
            broadcastToAllConnected = true
        }
        logger.log(.hotkey, "Target switched to \(activeControlLabel(using: L10n(language: .english)))")
        if showHUD { hud.showTarget(deviceName: activeControlLabel) }
    }

    /// With multiple peers, nil represents Sync All between the last peer and the first.
    nonisolated static func nextTargetIndex(in addresses: [String], current: String?) -> Int? {
        guard let current, let index = addresses.firstIndex(of: current) else { return addresses.indices.first }
        return index + 1 < addresses.count ? index + 1 : nil
    }

    func connectAllVisibleDevices() {
        for dev in visibleStageDevices where !hid.isConnected(address: dev.id) && !hid.isConnecting(address: dev.id) {
            connect(device: dev)
        }
    }

    func send(_ command: MediaCommand, source: CommandSource = .ui) {
        guard license.access.allows() else {
            pendingHotkeyCommand = nil
            license.refresh()
            return
        }
        let targets = effectiveTargetAddresses
        if !targets.isEmpty {
            let delivered = hid.send(command, to: targets)
            if !delivered.isEmpty {
                lastFeedback = CommandFeedback(command: command, source: source, targetAddresses: delivered)
                if showHUD && source == .hotkey {
                    hud.showCommand(command, deviceName: activeControlLabel)
                }
            }
            return
        }

        // Auto-reconnect preferred/primary device if user hits global hotkey while idle
        if source == .hotkey {
            let fallbackTarget = visibleStageDevices.first(where: { $0.id == selectedTargetAddress })
                ?? visibleStageDevices.first
            if let target = fallbackTarget {
                pendingHotkeyCommand = (command, Date())
                if !hid.isConnecting(address: target.id) {
                    connect(device: target)
                }
                if showHUD {
                    hud.showConnecting(deviceName: target.name)
                }
            } else if showHUD {
                hud.showDisconnected()
            }
        }
    }

    func previewHUD() {
        hud.showCommand(.volumeUp, deviceName: activeControlLabel)
    }

    func openBluetoothSettings() {
        logger.log(.system, "Opening macOS Bluetooth Settings…")
        hid.beginPairingWatch()
        let candidates = [
            "x-apple.systempreferences:com.apple.BluetoothSettings",
            "x-apple.systempreferences:com.apple.preferences.Bluetooth"
        ]
        openSystemSettings(urls: candidates)
    }

    private func openSystemSettings(urls: [String], index: Int = 0) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        guard index < urls.count, let url = URL(string: urls[index]) else {
            let fallbackApp = URL(fileURLWithPath: "/System/Applications/System Settings.app")
            NSWorkspace.shared.openApplication(at: fallbackApp, configuration: config) { [weak self] _, error in
                if let error {
                    Task { @MainActor in
                        self?.logger.log(.system, "Failed to open System Settings: \(error.localizedDescription)")
                    }
                }
            }
            return
        }

        NSWorkspace.shared.open(url, configuration: config) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.logger.log(.system, "Settings URL failed (\(urls[index])): \(error.localizedDescription)")
                self?.openSystemSettings(urls: urls, index: index + 1)
            }
        }
    }

    private var hasShutDown = false

    func relaunchApp() {
        guard !hasShutDown else { return }
        logger.log(.system, "User initiated Tasto restart to reset Bluetooth session.")
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        shutdown()
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            Task { @MainActor in
                if let error {
                    self.logger.log(.system, "Restart failed: \(error.localizedDescription)")
                    self.hasShutDown = false
                    self.hid.startService()
                    self.hotkeys.refreshStatus()
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func shutdown() {
        guard !hasShutDown else { return }
        hasShutDown = true
        manualUpdates.cancel()
        hud.dismissImmediately()
        hotkeys.stop()
        hid.stopService()
        logger.log(.system, "Clean shutdown complete.")
    }
}

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    // Login items run even when the menu bar icon is disabled.
    lazy var coordinator = TastoCoordinator()
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        _ = coordinator.hotkeys
        // An agent has no dependable main menu for key equivalents. Listen only
        // to this app's events and leave shortcut recording to the recorder.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator] event in
            guard let coordinator, coordinator.hotkeys.recording == nil else { return event }
            let handled = coordinator.windows.handleKeyEquivalent(
                event.charactersIgnoringModifiers, modifiers: event.modifierFlags, isRepeat: event.isARepeat
            ) {
                coordinator.openSettingsWindow()
            }
            return handled ? nil : event
        }
        coordinator.windows.didFinishLaunching(with: event) {
            coordinator.updater.beginSilentLogin { [weak windows = coordinator.windows] in
                NSApp.isActive && windows?.hasKeyWindow == true
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        coordinator.reopenWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        coordinator.windows.terminate()
        coordinator.shutdown()
    }
}

private struct MenuBarStatusIcon: View {
    @ObservedObject var hid: ClassicHIDTransport

    var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: TastoMenuBarIcon.image(isConnected: hid.isReadyToSend))
                .accessibilityLabel("Tasto")
            if hid.connectedCount >= 2 {
                Text("\(hid.connectedCount)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
    }
}

struct TastoApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    var body: some Scene {
        TastoScenes(coordinator: appDelegate.coordinator, menuBar: appDelegate.coordinator.menuBar)
    }
}

private struct TastoScenes: Scene {
    @ObservedObject var coordinator: TastoCoordinator
    @ObservedObject var menuBar: MenuBarVisibility

    var body: some Scene {
        // A MenuBarExtra-only app can terminate when its last status item is removed.
        // Keep a non-launching scene while AppKit owns both real windows.
        Settings { EmptyView() }
            .commandsRemoved()

        MenuBarExtra(isInserted: $menuBar.isInserted) {
            coordinator.remoteDeck(.popover)
        } label: {
            MenuBarStatusIcon(hid: coordinator.hid)
        }
        .menuBarExtraStyle(.window)
    }
}
