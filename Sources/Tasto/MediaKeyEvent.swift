import Carbon
import CoreGraphics

struct MediaKeyEvent {
    let code: Int32
    let command: MediaCommand
    let isDown: Bool
    let isRepeat: Bool

    var isVolume: Bool { command == .volumeUp || command == .volumeDown }

    // NX_SUBTYPE_AUX_CONTROL_BUTTONS packs the key, state and repeat bit into data1.
    init?(data1: Int) {
        let state = (data1 >> 8) & 0xff
        guard state == 0x0a || state == 0x0b else { return nil }
        code = Int32((data1 >> 16) & 0xffff)
        isDown = state == 0x0a
        isRepeat = data1 & 1 != 0
        switch code {
        case NX_KEYTYPE_SOUND_UP: command = .volumeUp
        case NX_KEYTYPE_SOUND_DOWN: command = .volumeDown
        case NX_KEYTYPE_MUTE: command = .mute
        case NX_KEYTYPE_PLAY: command = .playPause
        case NX_KEYTYPE_NEXT: command = .nextTrack
        case NX_KEYTYPE_PREVIOUS: command = .previousTrack
        default: return nil
        }
    }

    // Only dedicated volume key codes. F11/F12 may be ordinary function keys.
    init?(virtualKey: Int, isDown: Bool, isRepeat: Bool) {
        switch virtualKey {
        case kVK_VolumeUp: (code, command) = (NX_KEYTYPE_SOUND_UP, .volumeUp)
        case kVK_VolumeDown: (code, command) = (NX_KEYTYPE_SOUND_DOWN, .volumeDown)
        default: return nil
        }
        self.isDown = isDown
        self.isRepeat = isRepeat
    }
}

/// On the Lunar 01 a modifier transition can follow the first volume step by
/// 0–50 ms. Only bridge that specific transition, and only for actual volume
/// input. A quiet interval, another key or another flags change ends the burst.
enum VolumeBurst {
    case idle
    case matched(CGEventTimestamp)
    case cleared(CGEventTimestamp)
    case continuing(CGEventTimestamp)

    private static let modifiers: CGEventFlags = [.maskAlternate, .maskControl, .maskCommand, .maskShift]

    mutating func flagsChanged(_ flags: CGEventFlags, at timestamp: CGEventTimestamp) -> Bool {
        guard case .matched(let first) = self, timestamp >= first,
              timestamp - first <= 65_000_000, flags.intersection(Self.modifiers).isEmpty else {
            self = .idle
            return false
        }
        self = .cleared(first)
        return true
    }

    mutating func continueIfRecent(_ flags: CGEventFlags, repeatingHeldKey: Bool, at timestamp: CGEventTimestamp) -> Bool {
        // Require a quick second detent before allowing a slower turn or reversal.
        let previous: CGEventTimestamp
        let gap: CGEventTimestamp
        switch self {
        case .cleared(let first):
            // A held key's first hardware repeat can arrive after the initial repeat delay.
            (previous, gap) = (first, repeatingHeldKey ? 500_000_000 : 250_000_000)
        case .continuing(let last): (previous, gap) = (last, 500_000_000)
        default: return false
        }
        guard flags.intersection(Self.modifiers).isEmpty, timestamp >= previous,
              timestamp - previous <= gap else {
            self = .idle
            return false
        }
        self = .continuing(timestamp)
        return true
    }
}
