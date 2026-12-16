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
    @Published var modifier: HotkeyModifier = .option {
        didSet {
            sharedState.resetGesture()
            sharedState.modifier = modifier
            logger.log(.hotkey, "Hotkey modifier changed to \(modifier.rawValue)")
        }
    }

    private let logger: LogStore
    private let onCommand: @MainActor (MediaCommand) -> Void

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trustPollTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    /// State accessed strictly on the main runloop (where the CGEventTap source and timers run).
    final class CallbackContext: @unchecked Sendable {
        var modifier: HotkeyModifier = .option
        var tap: CFMachPort?
        var swallowedKeyCodes = Set<Int32>()
        private var burst: VolumeBurst = .idle
        private var held: MediaKeyEvent?
        private var holdRepeatTimer: Timer?
        private var holdRepeatCount = 0
        private var lastTriggerTime: TimeInterval = 0

        let handler: (MediaCommand, Bool) -> Void
        let log: (String) -> Void
        let liveFlags: () -> CGEventFlags

        init(handler: @escaping (MediaCommand, Bool) -> Void, log: @escaping (String) -> Void,
             liveFlags: @escaping () -> CGEventFlags = GlobalHotkeyMonitor.liveModifierFlags) {
            self.handler = handler
            self.log = log
            self.liveFlags = liveFlags
        }

        func resetGesture() {
            burst = .idle
            cancelHoldRepeat()
        }

        func flagsChanged(_ flags: CGEventFlags, at timestamp: CGEventTimestamp) {
            if burst.flagsChanged(flags, at: timestamp) {
                log("Modifier cleared within 65 ms of a volume press; watching for adjacent steps")
                // The transition can be transient. Keep the timer armed only if
                // its independent live-state check still sees the shortcut.
                if held != nil && GlobalHotkeyMonitor.isModifierMatched(modifier, flags: liveFlags()) { return }
            }
            if held != nil && !GlobalHotkeyMonitor.isModifierMatched(modifier, flags: flags) {
                cancelHoldRepeat(reason: "flagsChanged 0x\(String(flags.rawValue, radix: 16))")
            }
        }

        /// Return true only for events owned by the remote shortcut.
        func handle(_ key: MediaKeyEvent, flags: CGEventFlags, at timestamp: CGEventTimestamp) -> Bool {
            if !key.isDown {
                if held?.code == key.code { cancelHoldRepeat(reason: "keyUp") }
                return swallowedKeyCodes.remove(key.code) != nil
            }

            let matched = GlobalHotkeyMonitor.isModifierMatched(modifier, flags: flags)
            let wasDown = swallowedKeyCodes.contains(key.code)
            // A repeat bit on the first down after a release is still a new detent.
            let repeated = key.isRepeat && wasDown
            if matched {
                if !repeated { burst = key.isVolume ? .matched(timestamp) : .idle }
            } else if key.isVolume && burst.continueIfRecent(flags, repeatingHeldKey: repeated, at: timestamp) {
                log("Continuing volume burst without modifier flags: \(key.command.rawValue)")
            } else {
                resetGesture()
                if key.isVolume || !flags.intersection([.maskAlternate, .maskControl, .maskCommand]).isEmpty {
                    log("Passed through \(key.command.rawValue) flags=0x\(String(flags.rawValue, radix: 16)) repeat=\(key.isRepeat)")
                }
                return false
            }

            swallowedKeyCodes.insert(key.code)
            let now = ProcessInfo.processInfo.systemUptime
            if !repeated || now - lastTriggerTime >= 0.065 {
                lastTriggerTime = now
                handler(key.command, repeated)
            }
            // An isolated hardware repeat must not permanently disarm the timer.
            // An unmodified continuation can supply real steps, never synthetic ones.
            if !repeated {
                cancelHoldRepeat()
                if key.isVolume && matched { startHoldRepeat(key) }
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

        private func startHoldRepeat(_ key: MediaKeyEvent) {
            held = key
            let timer = Timer(fire: Date(timeIntervalSinceNow: 0.28), interval: 0.085, repeats: true) { [weak self] timer in
                guard let self, let held = self.held else {
                    timer.invalidate()
                    return
                }
                let flags = self.liveFlags()
                guard GlobalHotkeyMonitor.isModifierMatched(self.modifier, flags: flags) else {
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
        CallbackContext(
            handler: { [weak self] command, isRepeat in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.logger.log(.hotkey, "Intercepted \(self.modifier.rawValue) + \(command.rawValue)\(isRepeat ? " (repeat)" : "") -> routing to remote")
                    self.onCommand(command)
                }
            },
            log: { [weak self] msg in
                self?.logger.logAsync(.hotkey, msg)
            }
        )
    }()

    init(logger: LogStore, onCommand: @escaping @MainActor (MediaCommand) -> Void) {
        self.logger = logger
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
        sharedState.modifier = modifier

        guard isAccessibilityTrusted else {
            logger.log(.hotkey, "Cannot start active CGEventTap without Accessibility permission. Click 'Grant' and enable Tasto in Privacy & Security -> Accessibility.")
            isTapRunning = false
            startTrustPolling()
            return
        }

        trustPollTimer?.invalidate()
        trustPollTimer = nil

        // NX_SYSDEFINED = 14 (delivers media / volume keys as NSEvent.subtype == 8)
        // Also observe flagsChanged (pass-through only) so releasing Option/Control immediately stops hold-repeat.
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
        logger.log(.hotkey, "Active CGEventTap STARTED for \(modifier.rawValue) + Volume/Media keys (session tap, NX + dedicated volume keys).")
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
        sharedState.resetGesture()
        sharedState.swallowedKeyCodes.removeAll()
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
        return flags
    }

    nonisolated private static func isModifierMatched(_ modifier: HotkeyModifier, flags: CGEventFlags) -> Bool {
        let hasOpt = flags.contains(.maskAlternate)
        let hasCtrl = flags.contains(.maskControl)
        let hasCmd = flags.contains(.maskCommand)

        switch modifier {
        case .option:
            return hasOpt && !hasCtrl && !hasCmd
        case .control:
            return hasCtrl && !hasOpt && !hasCmd
        case .controlOption:
            return hasOpt && hasCtrl && !hasCmd
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let ctx = Unmanaged<CallbackContext>.fromOpaque(userInfo).takeUnretainedValue()

        // Re-enable automatically if macOS disables the tap due to timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            ctx.resetGesture()
            ctx.swallowedKeyCodes.removeAll()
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
            guard let volume = MediaKeyEvent(
                virtualKey: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                isDown: type == .keyDown,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            ) else {
                if type == .keyDown { ctx.resetGesture() }
                return Unmanaged.passUnretained(event)
            }
            key = volume
            if key.isDown { ctx.log("Dedicated volume key: \(key.command.rawValue) repeat=\(key.isRepeat)") }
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
