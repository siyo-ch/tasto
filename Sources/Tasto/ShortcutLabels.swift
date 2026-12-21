import Carbon
import Foundation

extension ShortcutBinding {
    var compactLabel: String {
        modifiers.symbols + trigger.label
    }
}

private extension ShortcutTrigger {
    var label: String {
        switch self {
        case .mediaKey(let command):
            switch command {
            case .volumeUp: return "Vol+"
            case .volumeDown: return "Vol−"
            case .mute: return "Mute"
            case .playPause: return "⏯︎"
            case .previousTrack: return "⏮︎"
            case .nextTrack: return "⏭︎"
            default: return command.shortLabel
            }
        case .virtualKey(let code):
            if let functionNumber { return "F\(functionNumber)" }
            switch Int(code) {
            case kVK_UpArrow: return "↑"
            case kVK_DownArrow: return "↓"
            case kVK_LeftArrow: return "←"
            case kVK_RightArrow: return "→"
            case kVK_Return: return "↩"
            case kVK_ANSI_KeypadEnter: return "⌤"
            case kVK_Space: return "␣"
            case kVK_Tab: return "⇥"
            case kVK_Delete: return "⌫"
            case kVK_ForwardDelete: return "⌦"
            case kVK_Home: return "↖"
            case kVK_End: return "↘"
            case kVK_PageUp: return "⇞"
            case kVK_PageDown: return "⇟"
            default: return Self.layoutLabel(code) ?? "#\(code)"
            }
        }
    }

    /// Resolve printable keys against the current keyboard layout, without applying modifiers.
    static func layoutLabel(_ code: CGKeyCode) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        // The layout data is borrowed from the input source. Keep its owner alive through translation.
        defer { withExtendedLifetime(source) {} }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}
