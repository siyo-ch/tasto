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

    /// Thread-safe box accessed from the CGEventTap C callback on the run loop thread.
    final class CallbackContext {
        var modifier: HotkeyModifier = .option
        var tap: CFMachPort?
        var lastTriggerTime: CFAbsoluteTime = 0
        let handler: (MediaCommand, Bool) -> Void
        let log: (String) -> Void

        init(handler: @escaping (MediaCommand, Bool) -> Void, log: @escaping (String) -> Void) {
            self.handler = handler
            self.log = log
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
        let nxSysDefinedType: CGEventType = CGEventType(rawValue: 14) ?? .null
        let eventMask: CGEventMask = (1 << nxSysDefinedType.rawValue)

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
        sharedState.tap = nil
        eventTap = nil
        runLoopSource = nil
        if isTapRunning {
            isTapRunning = false
            logger.log(.hotkey, "CGEventTap STOPPED.")
        }
    }

    // MARK: - CGEventTap C Callback

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let ctx = Unmanaged<CallbackContext>.fromOpaque(userInfo).takeUnretainedValue()

        // Re-enable automatically if macOS disables the tap due to timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = ctx.tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                ctx.log("CGEventTap was disabled by system (\(type.rawValue)); re-enabled automatically.")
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

        // Check modifier match strictly (union with combinedSessionState & hidSystemState so
        // external BT/USB mechanical keyboards sending rotary/media keys on a separate Consumer
        // Control endpoint still match!)
        let flags = event.flags
            .union(CGEventSource.flagsState(.combinedSessionState))
            .union(CGEventSource.flagsState(.hidSystemState))
        let hasOpt = flags.contains(.maskAlternate)
        let hasCtrl = flags.contains(.maskControl)
        let hasCmd = flags.contains(.maskCommand)

        let modifierMatched: Bool
        switch ctx.modifier {
        case .option:
            modifierMatched = hasOpt && !hasCtrl && !hasCmd
        case .control:
            modifierMatched = hasCtrl && !hasOpt && !hasCmd
        case .controlOption:
            modifierMatched = hasOpt && hasCtrl && !hasCmd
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

        guard modifierMatched else {
            if keyState == 0x0A && (hasOpt || hasCtrl || hasCmd) {
                ctx.log("Passed through \(matchedCommand.rawValue) (held: opt=\(hasOpt) ctrl=\(hasCtrl) cmd=\(hasCmd), expected=\(ctx.modifier.rawValue))")
            }
            return Unmanaged.passUnretained(event)
        }

        // Trigger on keyDown (0x0A), rate-limited slightly on hold-repeat to avoid BT flooding
        if keyState == 0x0A {
            let now = CFAbsoluteTimeGetCurrent()
            if !isRepeat || (now - ctx.lastTriggerTime) >= 0.085 {
                ctx.lastTriggerTime = now
                ctx.handler(matchedCommand, isRepeat)
            }
        }

        // Swallow BOTH keyDown (0x0A) and keyUp (0x0B) so macOS does NOT open Sound Settings
        // or adjust local Mac volume!
        return nil
    }
}
