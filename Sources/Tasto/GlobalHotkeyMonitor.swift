import Foundation
import AppKit
import ApplicationServices
import Carbon

enum GlobalShortcutStatus {
    case permissionRequired, off, starting, unavailable, active

    init(enabled: Bool, trusted: Bool, tapRunning: Bool, starting: Bool = false) {
        if !trusted {
            self = .permissionRequired
        } else if !enabled {
            self = .off
        } else if starting && !tapRunning {
            self = .starting
        } else {
            self = tapRunning ? .active : .unavailable
        }
    }
}

@MainActor
final class GlobalHotkeyMonitor: ObservableObject {
    @Published private(set) var isAccessibilityTrusted: Bool = false
    @Published private(set) var isTapRunning: Bool = false
    @Published private var isStarting = false
    @Published private(set) var hasRequestedAccess = false

    // Keep the user's preference while macOS permission is pending.
    @Published var isEnabled: Bool = false {
        didSet {
            if isEnabled {
                refreshStatus()
            } else {
                stop()
            }
        }
    }

    var status: GlobalShortcutStatus {
        GlobalShortcutStatus(enabled: isEnabled, trusted: isAccessibilityTrusted,
                             tapRunning: isTapRunning, starting: isStarting)
    }

    var canCancelActivation: Bool {
        isEnabled && status != .active
    }

    func cancelActivation() {
        // An alert may outlive a successful grant in System Settings.
        guard canCancelActivation else { return }
        setShortcutsEnabled(false)
    }

    @Published private(set) var shortcuts: ShortcutTable {
        didSet {
            let table = shortcuts
            updateContext { $0.table = table }
            shortcuts.save(to: defaults)
        }
    }
    @Published private(set) var recording: HotkeyAction?
    @Published private(set) var invalidRecording = false
    private var hintTask: Task<Void, Never>?
    private var recordingID = 0

    func applyPreset(_ modifier: HotkeyModifier) {
        cancelRecording()
        shortcuts.apply(modifier)
        logger.log(.hotkey, "Media shortcuts changed to \(modifier.rawValue)")
    }

    func resetShortcuts() {
        cancelRecording()
        shortcuts = ShortcutTable()
        logger.log(.hotkey, "Restored default shortcuts")
    }

    func clearShortcut(_ action: HotkeyAction) {
        cancelRecording()
        shortcuts.set(nil, for: action)
    }

    func beginRecording(_ action: HotkeyAction) {
        cancelRecording()
        recording = action
        let capture = recordingHandler()
        updateContext {
            $0.resetGesture()
            $0.capture = capture
        }
    }

    func cancelRecording() {
        if recording != nil {
            recordingID &+= 1
            updateContext { $0.capture = nil }
        }
        recording = nil
        hintTask?.cancel()
        invalidRecording = false
    }

    // A recorded press can arrive on the main queue after cancellation, a new
    // recording of the same action, or replacement of the tap.
    private func recordingHandler() -> (@Sendable (ShortcutBinding) -> Void)? {
        guard recording != nil else { return nil }
        let id = recordingID
        let generation = tapGeneration
        return { [weak self] binding in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.recordingID == id, self.tapGeneration == generation else { return }
                self.record(binding)
            }
        }
    }

    func record(_ binding: ShortcutBinding) {
        guard let action = recording else { return }
        switch binding.recordingResult {
        case .cancel: cancelRecording()
        case .clear: clearShortcut(action)
        case .bind(let shortcut):
            cancelRecording()
            shortcuts.set(shortcut, for: action)
            logger.log(.hotkey, "Updated shortcut for \(action.rawValue)")
        case .invalid:
            invalidRecording = true
            hintTask?.cancel()
            hintTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { self?.invalidRecording = false }
            }
        }
    }

    private let defaults: UserDefaults
    private let access: CommandAccess
    private let checkAccessibility: () -> Bool
    private let logger: LogStore
    private let onCycle: @MainActor () -> Void
    private let onCommand: @MainActor (MediaCommand) -> Void

    private var eventLoop: HotkeyEventLoop?
    private var context: CallbackContext?
    private var tapGeneration = 0
    private var trustPollTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    private func updateContext(_ operation: @escaping @Sendable (CallbackContext) -> Void) {
        guard let context else { return }
        eventLoop?.perform { operation(context) }
    }

    /// Once installed, mutable state belongs exclusively to the event loop.
    final class CallbackContext: @unchecked Sendable {
        var table = ShortcutTable() {
            didSet { resetGesture() }
        }
        var modifier: HotkeyModifier {
            get { table.activePreset ?? .option }
            set { table.apply(newValue) }
        }
        private var tap: CFMachPort?
        private var source: CFRunLoopSource?
        var requestRefresh: (() -> Void)?
        var capture: ((ShortcutBinding) -> Void)?
        // Tagged triggers keep virtual key codes distinct from NX codes (e.g. A and Volume Up).
        private var swallowed = Set<ShortcutTrigger>()
        private var captured = Set<ShortcutTrigger>()
        private var burst: VolumeBurst = .idle
        private var burstModifiers: ShortcutModifiers = []
        private var held: (binding: ShortcutBinding, command: MediaCommand)?
        private var holdRepeatTimer: Timer?
        private var holdRepeatCount = 0
        private var lastTriggerTime: TimeInterval = 0

        let cycle: () -> Void
        let handler: (MediaCommand, Bool) -> Void
        let log: (String) -> Void
        let liveFlags: () -> CGEventFlags
        let liveKeyState: (CGKeyCode) -> Bool
        let access: CommandAccess

        init(handler: @escaping (MediaCommand, Bool) -> Void, log: @escaping (String) -> Void,
             access: CommandAccess = CommandAccess(),
             cycle: @escaping () -> Void = {},
             liveFlags: @escaping () -> CGEventFlags = GlobalHotkeyMonitor.liveModifierFlags,
             liveKeyState: @escaping (CGKeyCode) -> Bool = { _ in true }) {
            self.access = access
            self.cycle = cycle
            self.handler = handler
            self.log = log
            self.liveFlags = liveFlags
            self.liveKeyState = liveKeyState
        }

        func resetGesture() {
            burst = .idle
            cancelHoldRepeat()
        }

        func resetTap() {
            resetGesture()
            swallowed.removeAll()
            captured.removeAll()
        }

        var isListening: Bool {
            guard let tap else { return false }
            return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
        }

        func installTap() -> Bool {
            // NX_SYSDEFINED = 14. Observe flagsChanged without consuming it.
            let mask: CGEventMask = (1 << 14) | (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: GlobalHotkeyMonitor.eventTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else { return false }
            self.tap = tap
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                uninstallTap()
                return false
            }
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            CGEvent.tapEnable(tap: tap, enable: true)
            guard isListening else {
                uninstallTap()
                return false
            }
            return true
        }

        func uninstallTap() {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
                CFMachPortInvalidate(tap)
            }
            tap = nil
            source = nil
            capture = nil
            resetTap()
        }

        func recoverDisabledTap(_ type: CGEventType) {
            // Stop repeats, but still swallow the release of an intercepted press.
            resetGesture()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            let enabled = isListening
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
            log("CGEventTap disabled by \(reason), re-enabled=\(enabled)")
            if !enabled || type == .tapDisabledByUserInput { requestRefresh?() }
        }

        func flagsChanged(_ flags: CGEventFlags, at timestamp: CGEventTimestamp) {
            if burst.flagsChanged(flags, at: timestamp) {
                log("Modifier cleared within 65 ms of a volume press; watching for adjacent steps")
                if let held, held.binding.modifiers == ShortcutModifiers(flags: liveFlags()) { return }
            }
            if let held, held.binding.modifiers != ShortcutModifiers(flags: flags) {
                cancelHoldRepeat(reason: "flagsChanged 0x\(String(flags.rawValue, radix: 16))")
            }
        }

        func handle(_ key: MediaKeyEvent, flags: CGEventFlags, at timestamp: CGEventTimestamp) -> Bool {
            handle(.mediaKey(key.command), isDown: key.isDown, isRepeat: key.isRepeat, flags: flags, at: timestamp)
        }

        /// Only claim a release if its corresponding press was consumed, even across edits.
        func handle(_ trigger: ShortcutTrigger, isDown: Bool, isRepeat: Bool,
                    flags: CGEventFlags, at timestamp: CGEventTimestamp) -> Bool {
            guard access.allows() else {
                resetTap()
                return false
            }
            if !isDown {
                if held?.binding.trigger == trigger { cancelHoldRepeat(reason: "keyUp") }
                captured.remove(trigger)
                return swallowed.remove(trigger) != nil
            }

            let binding = ShortcutBinding(trigger: trigger, modifiers: ShortcutModifiers(flags: flags))
            let wasDown = swallowed.contains(trigger)
            let repeated = isRepeat && wasDown
            // A release may have been lost while the system disabled the tap.
            if !isRepeat { swallowed.remove(trigger) }
            if let capture {
                swallowed.insert(trigger)
                captured.insert(trigger)
                if !isRepeat { capture(binding) }
                return true
            }
            // A recorded press may still be held after the new binding becomes active.
            if repeated && captured.contains(trigger) { return true }
            if !isRepeat { captured.remove(trigger) }
            if case .virtualKey = trigger, isRepeat {
                guard wasDown else { return false }
                guard held?.binding == binding else {
                    if held?.binding.trigger == trigger { cancelHoldRepeat(reason: "modifier changed") }
                    return true
                }
            }

            let action: HotkeyAction
            let matched: Bool
            if let owner = table.action(for: binding) {
                action = owner
                matched = true
                if !repeated {
                    burst = trigger.isVolumeKey && owner.isVolume ? .matched(timestamp) : .idle
                    burstModifiers = binding.modifiers
                }
            } else if trigger.isVolumeKey,
                      let owner = table.action(for: ShortcutBinding(trigger: trigger, modifiers: burstModifiers)),
                      owner.isVolume,
                      burst.continueIfRecent(flags, repeatingHeldKey: repeated, at: timestamp) {
                action = owner
                matched = false
                log("Continuing volume burst without modifier flags: \(action.rawValue)")
            } else {
                resetGesture()
                // A modifier may disappear before the last hardware repeat.
                // Do not hand a held, already consumed press back to macOS.
                if repeated { return true }
                if case .mediaKey(let command) = trigger {
                    log("Passed through \(command.rawValue) flags=0x\(String(flags.rawValue, radix: 16)) repeat=\(isRepeat)")
                }
                return false
            }

            swallowed.insert(trigger)
            let now = ProcessInfo.processInfo.systemUptime
            if !repeated || (action.isVolume && now - lastTriggerTime >= 0.065) {
                lastTriggerTime = now
                if let command = action.command { handler(command, repeated) }
                else { cycle() }
            }
            // An unmodified burst supplies real steps only. Isolated hardware repeats
            // must leave the independent live-state timer armed.
            if !repeated {
                cancelHoldRepeat()
                if matched, action.isVolume, let command = action.command {
                    startHoldRepeat(binding, command: command)
                }
            }
            return true
        }

        private func cancelHoldRepeat(reason: String? = nil) {
            if let held, let reason {
                log("Hold ended \(held.command.rawValue): \(reason), software repeats=\(holdRepeatCount)")
            }
            holdRepeatTimer?.invalidate()
            holdRepeatTimer = nil
            held = nil
            holdRepeatCount = 0
        }

        private func startHoldRepeat(_ binding: ShortcutBinding, command: MediaCommand) {
            held = (binding, command)
            let timer = Timer(fire: Date(timeIntervalSinceNow: 0.28), interval: 0.085, repeats: true) { [weak self] timer in
                guard let self, let held = self.held else {
                    timer.invalidate()
                    return
                }
                guard self.access.allows() else {
                    self.resetTap()
                    return
                }
                if case .virtualKey(let code) = held.binding.trigger, !self.liveKeyState(code) {
                    self.cancelHoldRepeat(reason: "live keyState released")
                    return
                }
                let flags = self.liveFlags()
                guard held.binding.modifiers == ShortcutModifiers(flags: flags) else {
                    self.cancelHoldRepeat(reason: "live flags 0x\(String(flags.rawValue, radix: 16))")
                    return
                }
                guard self.holdRepeatCount < 40 else {
                    self.cancelHoldRepeat(reason: "safety limit")
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastTriggerTime >= 0.065 else { return }
                self.lastTriggerTime = now
                self.holdRepeatCount += 1
                self.handler(held.command, true)
            }
            holdRepeatTimer = timer
            RunLoop.current.add(timer, forMode: .common)
        }
    }

    private func makeContext() -> CallbackContext {
        let generation = tapGeneration
        let context = CallbackContext(
            handler: { [weak self] command, isRepeat in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.tapGeneration == generation else { return }
                    self.logger.log(.hotkey, "Intercepted \(command.rawValue)\(isRepeat ? " (repeat)" : "") -> routing to remote")
                    self.onCommand(command)
                }
            },
            log: { [weak logger] message in
                logger?.logAsync(.hotkey, message)
            },
            access: access,
            cycle: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.tapGeneration == generation else { return }
                    self.onCycle()
                }
            },
            liveKeyState: { code in
                CGEventSource.keyState(.hidSystemState, key: code)
            }
        )
        context.requestRefresh = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tapGeneration == generation else { return }
                self.refreshStatus()
            }
        }
        context.table = shortcuts
        context.capture = recordingHandler()
        return context
    }

    #if DEBUG
    // Canvas only needs a snapshot. Do not poll trust, load shortcuts or install a tap.
    init(previewLogger: LogStore, defaults: UserDefaults) {
        logger = previewLogger
        self.defaults = defaults
        access = CommandAccess()
        checkAccessibility = { false }
        onCycle = {}
        onCommand = { _ in }
        shortcuts = ShortcutTable()
        _isEnabled = Published(initialValue: true)
        isAccessibilityTrusted = true
        isTapRunning = true
    }
    #endif

    init(logger: LogStore, defaults: UserDefaults = .standard,
         access: CommandAccess = CommandAccess(),
         checkAccessibility: @escaping () -> Bool = AXIsProcessTrusted,
         onCycle: @escaping @MainActor () -> Void, onCommand: @escaping @MainActor (MediaCommand) -> Void) {
        self.defaults = defaults
        self.access = access
        self.checkAccessibility = checkAccessibility
        self.shortcuts = ShortcutTable.load(from: defaults)
        self.logger = logger
        self.onCycle = onCycle
        self.onCommand = onCommand
        refreshStatus()

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatus()
            }
        }
    }

    deinit {
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let context {
            eventLoop?.perform { context.uninstallTap() }
        }
    }

    func refreshStatus() {
        let trusted = checkAccessibility()
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
            logger.log(.hotkey, "Accessibility permission: \(trusted ? "GRANTED" : "NOT GRANTED")")
        }

        guard isEnabled, trusted else {
            stopTap()
            if isEnabled { startTrustPolling() }
            return
        }
        // Poll only for a pending permission. If the tap itself fails, retry
        // on the next explicit click or app activation, not every second.
        stopTrustPolling()
        guard let current = context else {
            startTap()
            return
        }
        guard isTapRunning else { return }
        eventLoop?.perform { [weak self] in
            guard !current.isListening else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.context === current else { return }
                self.stopTap()
                self.refreshStatus()
            }
        }
    }

    func setShortcutsEnabled(_ enabled: Bool) {
        cancelRecording()
        // Re-check even when the saved preference was already on.
        if enabled && isEnabled {
            refreshStatus()
        } else {
            isEnabled = enabled
        }
    }

    func requestShortcutAccess() {
        setShortcutsEnabled(true)
        guard !isAccessibilityTrusted else { return }
        if hasRequestedAccess {
            openAccessibilitySettings()
            return
        }

        // The prompt is asynchronous. Opening Settings at the same time can
        // put it in front of the system prompt. Offer the direct link separately.
        hasRequestedAccess = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        logger.log(.hotkey, "Prompted Accessibility permission -> currently \(trusted ? "GRANTED" : "NOT GRANTED")")
        if trusted {
            refreshStatus()
        }
    }

    private func startTrustPolling() {
        guard trustPollTimer == nil else { return }
        logger.log(.hotkey, "Global shortcuts are waiting for Accessibility permission. Click Grant to enable Tasto.")
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self, self.trustPollTimer === timer else {
                    timer.invalidate()
                    return
                }
                self.refreshStatus()
            }
        }
    }

    func openAccessibilitySettings() {
        refreshStatus()
        guard !isAccessibilityTrusted else { return }
        hasRequestedAccess = true
        logger.log(.hotkey, "Opening System Settings -> Privacy & Security -> Accessibility…")
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config) { [weak self] _, error in
            if let error {
                Task { @MainActor in
                    self?.logger.log(.hotkey, "Failed to open Accessibility Settings: \(error.localizedDescription)")
                }
            }
        }
    }

    private func startTap() {
        guard context == nil else { return }
        let loop = eventLoop ?? HotkeyEventLoop()
        eventLoop = loop
        let current = makeContext()
        context = current
        isStarting = true
        loop.perform { [weak self] in
            let enabled = current.installTap()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.context === current else { return }
                self.isStarting = false
                if enabled {
                    self.isTapRunning = true
                    self.logger.log(.hotkey, "Active CGEventTap STARTED on dedicated hotkey thread.")
                } else {
                    self.logger.log(.hotkey, "Could not start CGEventTap. Check Accessibility permission for Tasto.")
                    self.stopTap()
                }
            }
        }
    }

    private func stopTrustPolling() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
    }

    func stop() {
        stopTrustPolling()
        stopTap()
    }

    private func stopTap() {
        guard let previous = context else { return }
        context = nil
        tapGeneration &+= 1
        // Keep userInfo alive until the source is removed on its own thread.
        // Both teardown and a possible new install are ordered on this loop.
        eventLoop?.perform { previous.uninstallTap() }
        isStarting = false
        if isTapRunning {
            isTapRunning = false
            logger.log(.hotkey, "CGEventTap STOPPED.")
        }
    }

    // MARK: - Modifier Matching & CGEventTap C Callback

    nonisolated private static func liveModifierFlags() -> CGEventFlags {
        var flags = CGEventSource.flagsState(.combinedSessionState)
            .union(CGEventSource.flagsState(.hidSystemState))
        // Consumer reports and keyboard modifier reports can be separate.
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Option)) ||
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightOption)) {
            flags.insert(.maskAlternate)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Control)) ||
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightControl)) {
            flags.insert(.maskControl)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Command)) ||
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightCommand)) {
            flags.insert(.maskCommand)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Shift)) ||
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightShift)) {
            flags.insert(.maskShift)
        }
        return flags
    }

    nonisolated private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let ctx = Unmanaged<CallbackContext>.fromOpaque(userInfo).takeUnretainedValue()
        return shouldConsume(event, type: type, context: ctx) ? nil : Unmanaged.passUnretained(event)
    }

    nonisolated static func shouldConsume(_ event: CGEvent, type: CGEventType, context ctx: CallbackContext) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            ctx.recoverDisabledTap(type)
            return false
        }

        if type == .flagsChanged {
            ctx.flagsChanged(event.flags, at: event.timestamp)
            return false
        }

        let key: MediaKeyEvent
        if type == .keyDown || type == .keyUp {
            let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard let volume = MediaKeyEvent(virtualKey: Int(code), isDown: type == .keyDown, isRepeat: isRepeat) else {
                return ctx.handle(.virtualKey(code), isDown: type == .keyDown, isRepeat: isRepeat,
                                  flags: event.flags, at: event.timestamp)
            }
            key = volume
        } else {
            guard type.rawValue == 14, let mediaKey = autoreleasepool(invoking: { () -> MediaKeyEvent? in
                guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined,
                      ns.subtype.rawValue == 8 else { return nil }
                return MediaKeyEvent(data1: ns.data1)
            }) else {
                return false
            }
            key = mediaKey
        }

        let flags = key.isDown ? event.flags.union(ctx.liveFlags()) : event.flags
        return ctx.handle(key, flags: flags, at: event.timestamp)
    }
}
