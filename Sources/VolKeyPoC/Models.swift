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
        case .nextTrack: return "forward.end.fill"
        case .previousTrack: return "backward.end.fill"
        case .stop: return "stop.fill"
        case .ejectKeyboardToggle: return "keyboard.chevron.compact.down"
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

    /// Apple Media Service (AMS) Remote Command ID (9B3C81D8-57B1-4A8A-B8DF-0E56F7CA51C2).
    var amsCommandID: UInt8? {
        switch self {
        case .playPause:           return 0x02 // RemoteCommandIDTogglePlayPause
        case .nextTrack:           return 0x03 // RemoteCommandIDNextTrack
        case .previousTrack:       return 0x04 // RemoteCommandIDPreviousTrack
        case .volumeUp:            return 0x05 // RemoteCommandIDVolumeUp
        case .volumeDown:          return 0x06 // RemoteCommandIDVolumeDown
        case .mute, .stop, .ejectKeyboardToggle:
            return nil
        }
    }
}

enum ActiveTransportRoute: String, CaseIterable, Identifiable {
    case auto = "Auto (AMS -> HID)"
    case classicHID = "Classic BT HID"
    case bleAMS = "BLE AMS"

    var id: String { rawValue }
}

enum HIDProfileMode: String, CaseIterable, Identifiable {
    case pureConsumerRemote = "Pure Consumer (CoD Remote 0x00250C)"
    case pureConsumerKeyboardCoD = "Pure Consumer (CoD Keyboard 0x002540)"
    case comboKeyboardAndConsumer = "A/B Test: Consumer + Keyboard (0x07)"

    var id: String { rawValue }

    var shortHint: String {
        switch self {
        case .pureConsumerRemote:
            return "Only Usage Page 0x0C, no 0x07 Keyboard. CoD=Remote Control (keeps iOS virtual keyboard)."
        case .pureConsumerKeyboardCoD:
            return "Only Usage Page 0x0C, no 0x07 Keyboard, but CoD=Keyboard so iOS Bluetooth discovery lists it easily."
        case .comboKeyboardAndConsumer:
            return "Includes Usage Page 0x07 Keyboard collection (A/B baseline to compare iOS virtual keyboard hiding)."
        }
    }

    var classOfDevice: UInt32 {
        switch self {
        case .pureConsumerRemote:
            // Service: Limited Discoverable (0x2000) | Major: Peripheral (0x0500) | Minor: Remote Control (0x0C)
            return 0x00250C
        case .pureConsumerKeyboardCoD, .comboKeyboardAndConsumer:
            // Service: Limited Discoverable (0x2000) | Major: Peripheral (0x0500) | Minor: Keyboard (0x40)
            return 0x002540
        }
    }

    var hidSubclass: UInt8 {
        switch self {
        case .pureConsumerRemote:
            return 0x0C
        case .pureConsumerKeyboardCoD, .comboKeyboardAndConsumer:
            return 0x40
        }
    }

    var reportDescriptor: Data {
        // Report ID 1: Pure Consumer Control (Usage Page 0x0C) — 8 buttons in 1 byte
        var bytes: [UInt8] = [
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

        if self == .comboKeyboardAndConsumer {
            // Report ID 2: Standard Keyboard (Usage Page 0x07) for A/B testing virtual keyboard behavior
            bytes.append(contentsOf: [
                0x05, 0x01, // Usage Page (Generic Desktop)
                0x09, 0x06, // Usage (Keyboard)
                0xA1, 0x01, // Collection (Application)
                0x85, 0x02, //   Report ID (2)
                0x05, 0x07, //   Usage Page (Keyboard/Keypad)
                0x19, 0xE0, //   Usage Minimum (Left Control)
                0x29, 0xE7, //   Usage Maximum (Right GUI)
                0x15, 0x00, //   Logical Minimum (0)
                0x25, 0x01, //   Logical Maximum (1)
                0x75, 0x01, //   Report Size (1)
                0x95, 0x08, //   Report Count (8)
                0x81, 0x02, //   Input (Data, Var, Abs) - Modifier byte
                0x95, 0x01, //   Report Count (1)
                0x75, 0x08, //   Report Size (8)
                0x81, 0x01, //   Input (Const) - Reserved byte
                0x95, 0x06, //   Report Count (6)
                0x75, 0x08, //   Report Size (8)
                0x15, 0x00, //   Logical Minimum (0)
                0x25, 0x65, //   Logical Maximum (101)
                0x05, 0x07, //   Usage Page (Keyboard/Keypad)
                0x19, 0x00, //   Usage Minimum (0)
                0x29, 0x65, //   Usage Maximum (101)
                0x81, 0x00, //   Input (Data, Array) - 6 keycodes
                0xC0        // End Collection
            ])
        }

        return Data(bytes)
    }
}

enum HotkeyModifier: String, CaseIterable, Identifiable {
    case option = "Option (⌥)"
    case control = "Control (⌃)"
    case controlOption = "Control + Option (⌃⌥)"

    var id: String { rawValue }
}

struct PairedClassicDevice: Identifiable, Hashable {
    let address: String
    let name: String
    let isConnected: Bool
    let isPaired: Bool

    var id: String { address }
}

struct DiscoveredBLEPeer: Identifiable, Hashable {
    let identifier: UUID
    let name: String
    let rssi: Int
    let isConnectable: Bool
    let advertisedServices: [String]

    var id: UUID { identifier }
}

struct AMSMediaState: Equatable {
    var playerName: String = "—"
    var playbackState: String = "—"
    var volume: Float? = nil
    var trackTitle: String = "—"
    var trackArtist: String = "—"
    var supportedCommands: [String] = []
}
