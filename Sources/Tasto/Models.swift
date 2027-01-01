import Foundation

enum MediaCommand: String, CaseIterable, Identifiable {
    case volumeUp = "Volume Up"
    case volumeDown = "Volume Down"
    case mute = "Mute"
    case playPause = "Play / Pause"
    case nextTrack = "Next Track"
    case previousTrack = "Previous Track"
    case stop = "Stop"
    case ejectKeyboardToggle = "Eject / KB Toggle"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .volumeUp: return "speaker.wave.3.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .mute: return "speaker.slash.fill"
        case .playPause: return "playpause.fill"
        case .nextTrack: return "forward.fill"
        case .previousTrack: return "backward.fill"
        case .stop: return "stop.fill"
        case .ejectKeyboardToggle: return "keyboard.chevron.compact.down"
        }
    }

    var shortLabel: String {
        L10n().commandLabel(self)
    }

    var hudTitle: String {
        L10n().commandHUDTitle(self)
    }

    var monoReadout: String {
        switch self {
        case .volumeUp: return "VOL +"
        case .volumeDown: return "VOL −"
        case .mute: return "MUTE"
        case .playPause: return "PLAY / PAUSE"
        case .nextTrack: return "NEXT TRACK"
        case .previousTrack: return "PREV TRACK"
        case .stop: return "STOP"
        case .ejectKeyboardToggle: return "EJECT KB"
        }
    }

    enum PulseDirection {
        case up, down, center, mute
    }

    var pulseDirection: PulseDirection {
        switch self {
        case .volumeUp, .nextTrack:
            return .up
        case .volumeDown, .previousTrack:
            return .down
        case .mute, .stop:
            return .mute
        case .playPause, .ejectKeyboardToggle:
            return .center
        }
    }

    /// Bitmask in Report ID 1 (Consumer Control 8-bit report).
    var consumerBitmask: UInt8 {
        switch self {
        case .volumeUp:            return 0x01 // Usage 0xE9 Volume Increment
        case .volumeDown:          return 0x02 // Usage 0xEA Volume Decrement
        case .mute:                return 0x04 // Usage 0xE2 Mute
        case .playPause:           return 0x08 // Usage 0xCD Play/Pause
        case .nextTrack:           return 0x10 // Usage 0xB5 Scan Next Track
        case .previousTrack:       return 0x20 // Usage 0xB6 Scan Previous Track
        case .stop:                return 0x40 // Usage 0xB7 Stop
        case .ejectKeyboardToggle: return 0x80 // Usage 0xB8 Eject
        }
    }
}

enum HIDProfileMode: String, CaseIterable, Identifiable {
    case pureConsumerRemote = "Pure Consumer (CoD Remote 0x00250C)"
    case pureConsumerKeyboardCoD = "Pure Consumer (CoD Keyboard 0x002540)"

    var id: String { rawValue }

    var classOfDevice: UInt32 {
        switch self {
        case .pureConsumerRemote:
            // Service: Limited Discoverable (0x2000) | Major: Peripheral (0x0500) | Minor: Remote Control (0x0C)
            return 0x00250C
        case .pureConsumerKeyboardCoD:
            // Service: Limited Discoverable (0x2000) | Major: Peripheral (0x0500) | Minor: Keyboard (0x40)
            return 0x002540
        }
    }

    var hidSubclass: UInt8 {
        switch self {
        case .pureConsumerRemote:
            return 0x0C
        case .pureConsumerKeyboardCoD:
            return 0x40
        }
    }

    var reportDescriptor: Data {
        // Report ID 1: Pure Consumer Control (Usage Page 0x0C) — 8 buttons in 1 byte
        let bytes: [UInt8] = [
            0x05, 0x0C, // Usage Page (Consumer)
            0x09, 0x01, // Usage (Consumer Control)
            0xA1, 0x01, // Collection (Application)
            0x85, 0x01, //   Report ID (1)
            0x15, 0x00, //   Logical Minimum (0)
            0x25, 0x01, //   Logical Maximum (1)
            0x75, 0x01, //   Report Size (1)
            0x95, 0x08, //   Report Count (8)
            0x09, 0xE9, //   Usage (Volume Increment)     - bit 0
            0x09, 0xEA, //   Usage (Volume Decrement)     - bit 1
            0x09, 0xE2, //   Usage (Mute)                 - bit 2
            0x09, 0xCD, //   Usage (Play/Pause)           - bit 3
            0x09, 0xB5, //   Usage (Scan Next Track)      - bit 4
            0x09, 0xB6, //   Usage (Scan Previous Track)  - bit 5
            0x09, 0xB7, //   Usage (Stop)                 - bit 6
            0x09, 0xB8, //   Usage (Eject)                - bit 7
            0x81, 0x02, //   Input (Data, Var, Abs)
            0xC0        // End Collection
        ]

        return Data(bytes)
    }
}

enum HotkeyModifier: String, CaseIterable, Identifiable {
    case option = "Option (⌥)"
    case control = "Control (⌃)"
    case controlOption = "Control + Option (⌃⌥)"

    var id: String { rawValue }

    var symbols: [String] {
        switch self {
        case .option: return ["⌥"]
        case .control: return ["⌃"]
        case .controlOption: return ["⌃", "⌥"]
        }
    }

    var compactName: String {
        switch self {
        case .option: return "Option"
        case .control: return "Control"
        case .controlOption: return "Ctrl + Opt"
        }
    }
}

struct PairedClassicDevice: Identifiable, Hashable, Codable {
    let address: String
    let name: String

    var id: String { Self.normalizeAddress(address) }

    static func normalizeAddress(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ":", with: "-")
    }

    var isLikelyMediaTarget: Bool {
        let lower = name.lowercased()
        let keywords = [
            "iphone", "ipad", "phone", "tablet", "android",
            "pixel", "galaxy", "xiaomi", "redmi", "huawei",
            "honor", "oppo", "vivo", "iqoo", "oneplus", "realme",
            "apple tv", "appletv"
        ]
        return keywords.contains { lower.contains($0) }
    }

    var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("watch") {
            return "applewatch"
        }
        if lower.contains("iphone") || lower.contains("phone") {
            return "iphone"
        }
        if lower.contains("ipad") || lower.contains("pad") || lower.contains("tablet") {
            return "ipad"
        }
        if lower.contains("book") || lower.contains("mac") || lower.contains("laptop") {
            return "laptopcomputer"
        }
        if lower.contains("tv") {
            return "appletv.fill"
        }
        if lower.contains("airpods") || lower.contains("pods") || lower.contains("buds") {
            return "airpodspro"
        }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("sony") || lower.contains("bose") {
            return "headphones"
        }
        if lower.contains("speaker") || lower.contains("homepod") || lower.contains("marshall") || lower.contains("jbl") {
            return "hifispeaker.fill"
        }
        return "iphone.radiowaves.left.and.right"
    }
}

enum DeviceConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String, requiresAppRestart: Bool = false)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }

    var requiresAppRestart: Bool {
        if case .failed(_, true) = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct DeviceSessionSnapshot: Equatable, Identifiable {
    let address: String
    let name: String
    let state: DeviceConnectionState
    let lastLatencyMs: Double?

    var id: String { address }
}

enum ControlTargetMode: Equatable {
    case single(String) // normalized address
    case allConnected
}

enum CommandSource {
    case ui
    case hotkey
}

struct CommandFeedback: Equatable, Identifiable {
    let id = UUID()
    let command: MediaCommand
    let source: CommandSource
    /// Only the sessions that accepted this command, even if the user has since switched targets.
    let targetAddresses: [String]
}
