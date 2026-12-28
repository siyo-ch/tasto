import Carbon
import CoreGraphics
import Foundation

enum HotkeyAction: String, CaseIterable, Codable, Identifiable {
    case volumeUp, volumeDown, mute, playPause, previousTrack, nextTrack
    case cycleTargetDevice, ejectKeyboardToggle

    var id: Self { self }

    var command: MediaCommand? {
        switch self {
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .mute: return .mute
        case .playPause: return .playPause
        case .previousTrack: return .previousTrack
        case .nextTrack: return .nextTrack
        case .cycleTargetDevice: return nil
        case .ejectKeyboardToggle: return .ejectKeyboardToggle
        }
    }

    var isVolume: Bool { self == .volumeUp || self == .volumeDown }

    func presetBinding(_ preset: HotkeyModifier) -> ShortcutBinding? {
        guard let command, command != .ejectKeyboardToggle else { return nil }
        return ShortcutBinding(trigger: .mediaKey(command), modifiers: ShortcutModifiers(preset))
    }
}

struct ShortcutModifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt64
    static let control = Self(rawValue: CGEventFlags.maskControl.rawValue)
    static let option = Self(rawValue: CGEventFlags.maskAlternate.rawValue)
    static let shift = Self(rawValue: CGEventFlags.maskShift.rawValue)
    static let command = Self(rawValue: CGEventFlags.maskCommand.rawValue)
    static let supported: Self = [.control, .option, .shift, .command]

    init(rawValue: UInt64) { self.rawValue = rawValue }

    init(flags: CGEventFlags) {
        rawValue = flags.rawValue & Self.supported.rawValue
    }

    init(_ preset: HotkeyModifier) {
        switch preset {
        case .option: self = .option
        case .control: self = .control
        case .controlOption: self = [.control, .option]
        }
    }

    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

extension MediaCommand: Codable {}

enum ShortcutTrigger: Hashable, Codable {
    case mediaKey(MediaCommand)
    case virtualKey(CGKeyCode)

    static func keyboard(_ code: CGKeyCode) -> Self {
        if let key = MediaKeyEvent(virtualKey: Int(code), isDown: true, isRepeat: false) {
            return .mediaKey(key.command)
        }
        return .virtualKey(code)
    }

    var isVolumeKey: Bool { self == .mediaKey(.volumeUp) || self == .mediaKey(.volumeDown) }

    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    var functionNumber: Int? {
        guard case .virtualKey(let code) = self else { return nil }
        return Self.functionKeys.firstIndex(of: Int(code)).map { $0 + 1 }
    }
}

struct ShortcutBinding: Hashable, Codable {
    let trigger: ShortcutTrigger
    let modifiers: ShortcutModifiers

    var isValid: Bool {
        guard modifiers.isSubset(of: .supported) else { return false }
        switch trigger {
        case .mediaKey(let command):
            return !modifiers.isEmpty && command != .stop && command != .ejectKeyboardToggle
        case .virtualKey(let code):
            guard code != kVK_Escape, ShortcutTrigger.keyboard(code) == trigger else { return false }
            if !modifiers.intersection([.control, .option, .command]).isEmpty { return true }
            guard let number = trigger.functionNumber else { return false }
            return modifiers == .shift || number >= 13
        }
    }

    enum RecordingResult: Equatable {
        case cancel, clear, invalid, bind(ShortcutBinding)
    }

    var recordingResult: RecordingResult {
        if case .virtualKey(let code) = trigger {
            if code == kVK_Escape { return .cancel }
            if modifiers.isEmpty && (code == kVK_Delete || code == kVK_ForwardDelete) { return .clear }
        }
        return isValid ? .bind(self) : .invalid
    }
}

struct ShortcutTable: Codable, Equatable {
    private var bindings: [HotkeyAction: ShortcutBinding] = [:]
    private static let bindingsKey = "tasto.shortcutBindings"
    private static let modifierKey = "tasto.hotkeyModifier"

    init(preset: HotkeyModifier = .option) {
        apply(preset)
    }

    subscript(action: HotkeyAction) -> ShortcutBinding? { bindings[action] }

    func action(for binding: ShortcutBinding) -> HotkeyAction? {
        bindings.first { $0.value == binding }?.key
    }

    mutating func set(_ binding: ShortcutBinding?, for action: HotkeyAction) {
        if let binding {
            guard binding.isValid else { return }
            if let owner = self.action(for: binding) { bindings[owner] = nil }
        }
        bindings[action] = binding
    }

    mutating func apply(_ preset: HotkeyModifier) {
        for action in HotkeyAction.allCases {
            if let binding = action.presetBinding(preset) { set(binding, for: action) }
        }
    }

    var volumePreset: HotkeyModifier? {
        HotkeyModifier.allCases.first { preset in
            self[.volumeUp] == HotkeyAction.volumeUp.presetBinding(preset)
                && self[.volumeDown] == HotkeyAction.volumeDown.presetBinding(preset)
        }
    }

    var activePreset: HotkeyModifier? {
        guard let preset = volumePreset else { return nil }
        for action in HotkeyAction.allCases {
            if let expected = action.presetBinding(preset), self[action] != expected { return nil }
        }
        return preset
    }

    static func decode(_ data: Data) -> Self? {
        guard let table = try? JSONDecoder().decode(Self.self, from: data),
              table.bindings.values.allSatisfy(\.isValid),
              Set(table.bindings.values).count == table.bindings.count else { return nil }
        return table
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: bindingsKey), let table = decode(data) {
            return table
        }
        let preset = defaults.string(forKey: modifierKey).flatMap(HotkeyModifier.init(rawValue:))
        let table = Self(preset: preset ?? .option)
        table.save(to: defaults)
        return table
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.bindingsKey)
        if let activePreset { defaults.set(activePreset.rawValue, forKey: Self.modifierKey) }
    }
}
