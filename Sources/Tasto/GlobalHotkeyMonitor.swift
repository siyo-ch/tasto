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
            sharedState.cancelHoldRepeat()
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
        var lastTriggerTime: CFAbsoluteTime = 0
        var swallowedKeyCodes = Set<Int32>()

        // Software hold-repeat for Option/Control + Volume keys (macOS suppresses hardware
        // NX_SYSDEFINED auto-repeat when Option is held because Option+Volume is a system shortcut).
        var heldKeyCode: Int32?
        var heldCommand: MediaCommand?
        var holdDelayWorkItem: DispatchWorkItem?
        var holdRepeatTimer: Timer?
        var holdRepeatCount: Int = 0

        let handler: (MediaCommand, Bool) -> Void
        let log: (String) -> Void

        init(handler: @escaping (MediaCommand, Bool) -> Void, log: @escaping (String) -> Void) {
            self.handler = handler
            self.log = log
        }

        func cancelHoldRepeat() {
            holdDelayWorkItem?.cancel()
            holdDelayWorkItem = nil
            holdRepeatTimer?.invalidate()
            holdRepeatTimer = nil
            heldKeyCode = nil
            heldCommand = nil
            holdRepeatCount = 0
        }

        func startHoldRepeat(keyCode: Int32, command: MediaCommand) {
            cancelHoldRepeat()
            guard command == .volumeUp || command == .volumeDown else { return }

            heldKeyCode = keyCode
            heldCommand = command
            holdRepeatCount = 0

            let delayWork = DispatchWorkItem { [weak self] in
                guard let self,
                      self.heldKeyCode == keyCode,
                      self.heldCommand == command else { return }
                self.holdDelayWorkItem = nil

                let timer = Timer(timeInterval: 0.085, repeats: true) { [weak self] _ in
                    guard let self,
                          self.heldKeyCode == keyCode,
                          let cmd = self.heldCommand else {
                        return
                    }

                    let flags = GlobalHotkeyMonitor.liveModifierFlags()
                    guard GlobalHotkeyMonitor.isModifierMatched(self.modifier, flags: flags) else {
                        self.cancelHoldRepeat()
                        return
                    }

                    self.holdRepeatCount += 1
                    if self.holdRepeatCount > 40 {
                        self.cancelHoldRepeat()
                        return
                    }

                    let now = CFAbsoluteTimeGetCurrent()
                    // Skip if a hardware repeat event already fired right before this tick
                    guard (now - self.lastTriggerTime) >= 0.065 else { return }
                    self.lastTriggerTime = now
                    self.handler(cmd, true)
                }
                RunLoop.main.add(timer, forMode: .common)
                self.holdRepeatTimer = timer
                timer.fire()
            }
            holdDelayWorkItem = delayWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: delayWork)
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
        logger.log(.hotkey, "Active CGEventTap STARTED for \(modifier.rawValue) + Volume/Media keys (swallows matched events; normal Mac volume & typing untouched).")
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
        sharedState.cancelHoldRepeat()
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

    nonisolated private static func liveModifierFlags(combining eventFlags: CGEventFlags = []) -> CGEventFlags {
        eventFlags
            .union(CGEventSource.flagsState(.combinedSessionState))
            .union(CGEventSource.flagsState(.hidSystemState))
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
            ctx.cancelHoldRepeat()
            ctx.swallowedKeyCodes.removeAll()
            if let tap = ctx.tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                ctx.log("CGEventTap was disabled by system (\(type.rawValue)); re-enabled automatically.")
            }
            return Unmanaged.passUnretained(event)
        }

        // Never swallow modifier key transitions; only stop hold-repeat if the modifier was released.
        if type == .flagsChanged {
            if ctx.heldKeyCode != nil && !isModifierMatched(ctx.modifier, flags: event.flags) {
                ctx.cancelHoldRepeat()
            }
            return Unmanaged.passUnretained(event)
        }

        // Only inspect NX_SYSDEFINED (rawValue 14)
        guard type.rawValue == 14 else {
            return Unmanaged.passUnretained(event)
        }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else { // NX_SUBTYPE_AUX_CONTROL_BUTTONS
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = Int32((data1 & 0xFFFF0000) >> 16)
        let keyFlags = (data1 & 0x0000FFFF)
        let keyState = (keyFlags & 0xFF00) >> 8 // 0x0A = keyDown, 0x0B = keyUp
        let isRepeat = (keyFlags & 0x0001) != 0

        let command: MediaCommand?
        switch keyCode {
        case NX_KEYTYPE_SOUND_UP:   command = .volumeUp
        case NX_KEYTYPE_SOUND_DOWN: command = .volumeDown
        case NX_KEYTYPE_MUTE:       command = .mute
        case NX_KEYTYPE_PLAY:       command = .playPause
        case NX_KEYTYPE_NEXT:       command = .nextTrack
        case NX_KEYTYPE_PREVIOUS:   command = .previousTrack
        default:                    command = nil
        }

        guard let matchedCommand = command else {
            return Unmanaged.passUnretained(event)
        }

        // Check modifier match strictly (union with combinedSessionState & hidSystemState so
        // external BT/USB mechanical keyboards sending rotary/media keys on a separate Consumer
        // Control endpoint still match!)
        let flags = liveModifierFlags(combining: event.flags)
        let modifierMatched = isModifierMatched(ctx.modifier, flags: flags)

        // Always stop hold-repeat on keyUp (0x0B), even if the user released Option before the key,
        // and swallow the matching keyUp if we swallowed its keyDown.
        if keyState == 0x0B {
            if ctx.heldKeyCode == keyCode {
                ctx.cancelHoldRepeat()
            }
            if ctx.swallowedKeyCodes.remove(keyCode) != nil || modifierMatched {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        guard modifierMatched else {
            let hasOpt = flags.contains(.maskAlternate)
            let hasCtrl = flags.contains(.maskControl)
            let hasCmd = flags.contains(.maskCommand)
            if keyState == 0x0A && (hasOpt || hasCtrl || hasCmd) {
                ctx.log("Passed through \(matchedCommand.rawValue) (held: opt=\(hasOpt) ctrl=\(hasCtrl) cmd=\(hasCmd), expected=\(ctx.modifier.rawValue))")
            }
            return Unmanaged.passUnretained(event)
        }

        // Trigger on keyDown (0x0A)
        if keyState == 0x0A {
            ctx.swallowedKeyCodes.insert(keyCode)
            let now = CFAbsoluteTimeGetCurrent()
            if !isRepeat {
                ctx.lastTriggerTime = now
                ctx.handler(matchedCommand, false)
                ctx.startHoldRepeat(keyCode: keyCode, command: matchedCommand)
            } else {
                // Hardware/Karabiner is generating repeats natively; cancel software repeat to avoid doubling.
                if ctx.heldKeyCode == keyCode {
                    ctx.cancelHoldRepeat()
                }
                if (now - ctx.lastTriggerTime) >= 0.065 {
                    ctx.lastTriggerTime = now
                    ctx.handler(matchedCommand, true)
                }
            }
        }

        // Swallow matched NX_SYSDEFINED events so macOS does NOT open Sound Settings
        // or adjust local Mac volume!
        return nil
    }
}
