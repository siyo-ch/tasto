import Foundation
import AppKit
import ApplicationServices
import Carbon

@MainActor
final class GlobalHotkeyMonitor: ObservableObject {
    @Published private(set) var isAccessibilityTrusted: Bool = false
    @Published private(set) var isTapRunning: Bool = false
    @Published var isEnabled: Bool = false {
        didSet {
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }
    @Published private(set) var shortcuts: ShortcutTable {
        didSet {
            sharedState.table = shortcuts
            shortcuts.save(to: defaults)
        }
    }
    @Published private(set) var recording: HotkeyAction?
    @Published private(set) var invalidRecording = false
    private var hintTask: Task<Void, Never>?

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
        sharedState.resetGesture()
        recording = action
        sharedState.capture = { [weak self] binding in self?.record(binding) }
    }

    func cancelRecording() {
        sharedState.capture = nil
        recording = nil
        hintTask?.cancel()
        invalidRecording = false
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
    private let logger: LogStore
    private let onCycle: @MainActor () -> Void
    private let onCommand: @MainActor (MediaCommand) -> Void

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trustPollTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    /// State accessed strictly on the main runloop (where the CGEventTap source and timers run).
    final class CallbackContext: @unchecked Sendable {
        var table = ShortcutTable() {
            didSet { resetGesture() }
        }
        var modifier: HotkeyModifier {
            get { table.activePreset ?? .option }
            set { table.apply(newValue) }
        }
        var tap: CFMachPort?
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

        init(handler: @escaping (MediaCommand, Bool) -> Void, log: @escaping (String) -> Void,
             cycle: @escaping () -> Void = {},
             liveFlags: @escaping () -> CGEventFlags = GlobalHotkeyMonitor.liveModifierFlags,
             liveKeyState: @escaping (CGKeyCode) -> Bool = { _ in true }) {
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
            if !isDown {
                if held?.binding.trigger == trigger { cancelHoldRepeat(reason: "keyUp") }
                captured.remove(trigger)
                return swallowed.remove(trigger) != nil
            }

            let binding = ShortcutBinding(trigger: trigger, modifiers: ShortcutModifiers(flags: flags))
            let wasDown = swallowed.contains(trigger)
            let repeated = isRepeat && wasDown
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
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private lazy var sharedState: CallbackContext = {
        let context = CallbackContext(
            handler: { [weak self] command, isRepeat in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.logger.log(.hotkey, "Intercepted \(command.rawValue)\(isRepeat ? " (repeat)" : "") -> routing to remote")
                    self.onCommand(command)
                }
            },
            log: { [weak self] msg in
                self?.logger.logAsync(.hotkey, msg)
            },
            cycle: { [weak self] in
                Task { @MainActor in self?.onCycle() }
            },
            liveKeyState: { code in
                CGEventSource.keyState(.hidSystemState, key: code)
            }
        )
        context.table = shortcuts
        return context
    }()

    init(logger: LogStore, defaults: UserDefaults = .standard,
         onCycle: @escaping @MainActor () -> Void, onCommand: @escaping @MainActor (MediaCommand) -> Void) {
        self.defaults = defaults
        self.shortcuts = ShortcutTable.load(from: defaults)
        self.logger = logger
        self.onCycle = onCycle
        self.onCommand = onCommand
        refreshAccessibilityStatus()

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAccessibilityStatus()
                if self.isAccessibilityTrusted && self.isEnabled && !self.isTapRunning {
                    self.start()
                }
            }
        }
    }

    deinit {
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    func refreshAccessibilityStatus() {
        let trusted = AXIsProcessTrusted()
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
            logger.log(.hotkey, "Accessibility permission: \(trusted ? "GRANTED" : "NOT GRANTED")")
        } else {
            isAccessibilityTrusted = trusted
        }
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        isAccessibilityTrusted = trusted
        logger.log(.hotkey, "Prompted Accessibility permission -> currently \(trusted ? "GRANTED" : "NOT GRANTED")")

        if trusted {
            if isEnabled && !isTapRunning {
                start()
            }
        } else {
            startTrustPolling()
        }
    }

    private func startTrustPolling() {
        guard trustPollTimer == nil else { return }
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.refreshAccessibilityStatus()
                if self.isAccessibilityTrusted {
                    timer.invalidate()
                    self.trustPollTimer = nil
                    if self.isEnabled && !self.isTapRunning {
                        self.start()
                    }
                }
            }
        }
    }

    func openAccessibilitySettings() {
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

    func start() {
        stopTap()
        refreshAccessibilityStatus()

        guard isAccessibilityTrusted else {
            logger.log(.hotkey, "Cannot start active CGEventTap without Accessibility permission. Click 'Grant' and enable Tasto in Privacy & Security -> Accessibility.")
            isTapRunning = false
            startTrustPolling()
            return
        }

        trustPollTimer?.invalidate()
        trustPollTimer = nil

        // NX_SYSDEFINED = 14 (delivers media / volume keys as NSEvent.subtype == 8)
        // Observe flagsChanged without consuming it so modifier release stops hold-repeat.
        let nxSysDefinedType: CGEventType = CGEventType(rawValue: 14) ?? .null
        let eventMask: CGEventMask = (1 << nxSysDefinedType.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let userInfo = Unmanaged.passUnretained(sharedState).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            logger.log(.hotkey, "CGEvent.tapCreate returned nil! Check Accessibility permission for Tasto.")
            isTapRunning = false
            startTrustPolling()
            return
        }

        sharedState.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isTapRunning = true
        logger.log(.hotkey, "Active CGEventTap STARTED for keyboard and media shortcuts.")
    }

    func stop() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        stopTap()
    }

    private func stopTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        sharedState.resetTap()
        sharedState.tap = nil
        eventTap = nil
        runLoopSource = nil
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

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let ctx = Unmanaged<CallbackContext>.fromOpaque(userInfo).takeUnretainedValue()

        // Re-enable automatically if macOS disables the tap due to timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            ctx.resetTap()
            if let tap = ctx.tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                ctx.log("CGEventTap was disabled by system (\(type.rawValue)); re-enabled automatically.")
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            ctx.flagsChanged(event.flags, at: event.timestamp)
            return Unmanaged.passUnretained(event)
        }

        let key: MediaKeyEvent
        if type == .keyDown || type == .keyUp {
            let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard let volume = MediaKeyEvent(virtualKey: Int(code), isDown: type == .keyDown, isRepeat: isRepeat) else {
                let handled = ctx.handle(.virtualKey(code), isDown: type == .keyDown, isRepeat: isRepeat,
                                         flags: event.flags, at: event.timestamp)
                return handled ? nil : Unmanaged.passUnretained(event)
            }
            key = volume
        } else {
            guard type.rawValue == 14, let ns = NSEvent(cgEvent: event),
                  ns.type == .systemDefined, ns.subtype.rawValue == 8,
                  let mediaKey = MediaKeyEvent(data1: ns.data1) else {
                return Unmanaged.passUnretained(event)
            }
            key = mediaKey
        }

        let flags = key.isDown ? event.flags.union(ctx.liveFlags()) : event.flags
        return ctx.handle(key, flags: flags, at: event.timestamp) ? nil : Unmanaged.passUnretained(event)
    }
}
