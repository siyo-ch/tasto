import Carbon
import XCTest
@testable import Tasto

final class ShortcutTests: XCTestCase {
    private func key(_ code: Int, _ modifiers: ShortcutModifiers = []) -> ShortcutBinding {
        ShortcutBinding(trigger: .keyboard(CGKeyCode(code)), modifiers: modifiers)
    }

    func testMediaKeycapsKeepModifierOrderAndCompactLabel() {
        let l10n = L10n(language: .english)
        let volume = key(kVK_VolumeUp, [.command, .shift, .option, .control])
        XCTAssertEqual(volume.keyTokens(using: l10n), [
            .text("⌃"), .text("⌥"), .text("⇧"), .text("⌘"), .symbol("speaker.wave.3.fill")
        ])
        XCTAssertEqual(volume.compactLabel(using: l10n), "⌃⌥⇧⌘Vol+")
        let play = ShortcutBinding(trigger: .mediaKey(.playPause), modifiers: .option)
        XCTAssertEqual(play.keyTokens(using: l10n), [.text("⌥"), .symbol("playpause.fill")])
    }

    func testVirtualKeycapsKeepEachKeyInOneToken() {
        let l10n = L10n(language: .english)
        let letter = key(kVK_ANSI_P).compactLabel(using: l10n)
        XCTAssertEqual(key(kVK_ANSI_P, [.option, .control]).keyTokens(using: l10n),
                       [.text("⌃"), .text("⌥"), .text(letter)])
        XCTAssertEqual(key(kVK_Return, .command).keyTokens(using: l10n), [.text("⌘"), .text("↩")])
        XCTAssertEqual(key(kVK_F12, .shift).keyTokens(using: l10n), [.text("⇧"), .text("F12")])
        XCTAssertEqual(key(kVK_F20).keyTokens(using: l10n), [.text("F20")])
    }

    func testShortcutStatusRequiresPermissionAndRunningTap() {
        // A saved preference can outlive macOS trust for the installed app.
        XCTAssertEqual(GlobalShortcutStatus(enabled: true, trusted: false, tapRunning: false), .permissionRequired)
        XCTAssertEqual(GlobalShortcutStatus(enabled: true, trusted: false, tapRunning: true), .permissionRequired)
        XCTAssertEqual(GlobalShortcutStatus(enabled: false, trusted: false, tapRunning: false), .permissionRequired)
        XCTAssertEqual(GlobalShortcutStatus(enabled: true, trusted: true, tapRunning: false), .unavailable)
        XCTAssertEqual(GlobalShortcutStatus(enabled: true, trusted: true, tapRunning: false, starting: true), .starting)
        XCTAssertEqual(GlobalShortcutStatus(enabled: false, trusted: true, tapRunning: false, starting: true), .off)
        XCTAssertEqual(GlobalShortcutStatus(enabled: false, trusted: true, tapRunning: false), .off)
        XCTAssertEqual(GlobalShortcutStatus(enabled: true, trusted: true, tapRunning: true), .active)
    }

    @MainActor
    func testCancelPendingActivationStaysOffAfterGrant() {
        var trusted = false
        let monitor = GlobalHotkeyMonitor(logger: LogStore(), checkAccessibility: { trusted },
                                         onCycle: { XCTFail() }, onCommand: { _ in XCTFail() })
        defer { monitor.stop() }
        XCTAssertFalse(monitor.canCancelActivation)
        monitor.setShortcutsEnabled(true)
        XCTAssertTrue(monitor.canCancelActivation)
        XCTAssertEqual(monitor.status, .permissionRequired)
        monitor.cancelActivation()
        XCTAssertFalse(monitor.isEnabled)
        XCTAssertFalse(monitor.canCancelActivation)

        // macOS can grant access after the user has already cancelled in Tasto.
        trusted = true
        monitor.refreshStatus()
        XCTAssertEqual(monitor.status, .off)
        XCTAssertFalse(monitor.isTapRunning)
    }

    @MainActor
    func testShortcutSwitchRechecksSavedPreferenceWithoutAssumingAccess() {
        var checks = 0
        let monitor = GlobalHotkeyMonitor(logger: LogStore(), checkAccessibility: {
            checks += 1
            return false
        }, onCycle: { XCTFail() }, onCommand: { _ in XCTFail() })
        defer { monitor.stop() }
        monitor.isEnabled = true
        monitor.beginRecording(.mute)
        let beforeClick = checks
        monitor.setShortcutsEnabled(true)
        XCTAssertEqual(checks, beforeClick + 1)
        XCTAssertNil(monitor.recording)
        XCTAssertTrue(monitor.isEnabled)
        XCTAssertEqual(monitor.status, .permissionRequired)
        XCTAssertFalse(monitor.isTapRunning)
        XCTAssertFalse(monitor.hasRequestedAccess)
        monitor.setShortcutsEnabled(false)
        XCTAssertFalse(monitor.isEnabled)
    }

    func testNormalFunctionAndMediaKeyValidation() {
        for code in [kVK_ANSI_A, kVK_UpArrow, kVK_Space, kVK_Return] {
            XCTAssertFalse(key(code).isValid)
            XCTAssertFalse(key(code, .shift).isValid)
            for modifiers: ShortcutModifiers in [.command, .control, .option, [.command, .shift]] {
                XCTAssertTrue(key(code, modifiers).isValid)
            }
        }
        for code in [kVK_F1, kVK_F11, kVK_F12] {
            XCTAssertFalse(key(code).isValid)
            XCTAssertTrue(key(code, .shift).isValid)
        }
        for code in [kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20] {
            XCTAssertTrue(key(code).isValid)
        }
        XCTAssertEqual(key(kVK_VolumeUp).trigger, .mediaKey(.volumeUp))
        XCTAssertEqual(key(kVK_VolumeDown).trigger, .mediaKey(.volumeDown))
        for command: MediaCommand in [.volumeUp, .volumeDown, .mute, .playPause, .nextTrack, .previousTrack] {
            XCTAssertFalse(ShortcutBinding(trigger: .mediaKey(command), modifiers: []).isValid)
            XCTAssertTrue(ShortcutBinding(trigger: .mediaKey(command), modifiers: .shift).isValid)
        }
    }

    func testRecordingControls() {
        XCTAssertEqual(key(kVK_Escape, .command).recordingResult, .cancel)
        XCTAssertEqual(key(kVK_Escape).recordingResult, .cancel)
        for code in [kVK_Delete, kVK_ForwardDelete] {
            XCTAssertEqual(key(code).recordingResult, .clear)
            let modified = key(code, .command)
            XCTAssertEqual(modified.recordingResult, .bind(modified))
        }
        XCTAssertEqual(key(kVK_ANSI_T).recordingResult, .invalid)
        XCTAssertEqual(key(kVK_VolumeDown).recordingResult, .invalid)
    }

    func testCycleThroughConnectedPeersAndSyncAll() {
        let addresses = ["phone", "tablet", "other"]
        XCTAssertEqual(TastoCoordinator.nextTargetIndex(in: addresses, current: "phone"), 1)
        XCTAssertEqual(TastoCoordinator.nextTargetIndex(in: addresses, current: "tablet"), 2)
        XCTAssertNil(TastoCoordinator.nextTargetIndex(in: addresses, current: "other"))
        XCTAssertEqual(TastoCoordinator.nextTargetIndex(in: addresses, current: nil), 0)
        XCTAssertEqual(TastoCoordinator.nextTargetIndex(in: addresses, current: "removed"), 0)
    }

    @MainActor
    func testMonitorRecordingBeforeEnablingShortcuts() throws {
        let suite = "Tasto.RecordTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = GlobalHotkeyMonitor(logger: LogStore(), defaults: defaults,
                                          onCycle: { XCTFail() }, onCommand: { _ in XCTFail() })
        XCTAssertFalse(monitor.isTapRunning)
        monitor.beginRecording(.mute)
        monitor.record(key(kVK_ANSI_S))
        XCTAssertTrue(monitor.invalidRecording)
        XCTAssertEqual(monitor.recording, .mute)
        monitor.record(key(kVK_Escape))
        XCTAssertNil(monitor.recording)
        XCTAssertEqual(monitor.shortcuts, ShortcutTable())
        monitor.beginRecording(.playPause)
        monitor.record(key(kVK_VolumeUp, .option))
        XCTAssertNil(monitor.shortcuts[.volumeUp])
        XCTAssertEqual(monitor.shortcuts[.playPause], key(kVK_VolumeUp, .option))
        XCTAssertEqual(ShortcutTable.load(from: defaults), monitor.shortcuts)
        monitor.beginRecording(.playPause)
        monitor.record(key(kVK_Delete))
        XCTAssertNil(monitor.shortcuts[.playPause])
        monitor.applyPreset(.control)
        XCTAssertEqual(ShortcutTable.load(from: defaults).activePreset, .control)
        monitor.resetShortcuts()
        XCTAssertEqual(ShortcutTable.load(from: defaults), ShortcutTable())
    }

    func testConflictTransferAndPresetScope() {
        var table = ShortcutTable()
        XCTAssertNil(table[.cycleTargetDevice])
        XCTAssertNil(table[.ejectKeyboardToggle])
        let shortcut = key(kVK_UpArrow, .control)
        table.set(shortcut, for: .volumeUp)
        XCTAssertNil(table.volumePreset)
        table.set(shortcut, for: .cycleTargetDevice)
        XCTAssertNil(table[.volumeUp])
        XCTAssertEqual(table.action(for: shortcut), .cycleTargetDevice)
        table.set(key(kVK_ANSI_A), for: .cycleTargetDevice)
        XCTAssertEqual(table[.cycleTargetDevice], shortcut)
        table.set(key(kVK_VolumeDown, .control), for: .ejectKeyboardToggle)
        table.apply(.control)
        XCTAssertEqual(table.activePreset, .control)
        XCTAssertNil(table[.ejectKeyboardToggle])
        XCTAssertEqual(table[.cycleTargetDevice], shortcut)
        table.set(nil, for: .mute)
        XCTAssertNil(table.activePreset)
        XCTAssertEqual(table.volumePreset, .control)
    }

    func testMigrationAndPersistence() throws {
        let suite = "Tasto.ShortcutTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for preset in HotkeyModifier.allCases {
            defaults.removeObject(forKey: "tasto.shortcutBindings")
            defaults.set(preset.rawValue, forKey: "tasto.hotkeyModifier")
            var table = ShortcutTable.load(from: defaults)
            XCTAssertEqual(table.activePreset, preset)
            XCTAssertNotNil(defaults.data(forKey: "tasto.shortcutBindings"))
            table.set(key(kVK_DownArrow, [.command, .shift]), for: .volumeDown)
            table.set(nil, for: .playPause)
            table.save(to: defaults)
            XCTAssertEqual(ShortcutTable.load(from: defaults), table)
            table.apply(.controlOption)
            table.save(to: defaults)
            XCTAssertEqual(defaults.string(forKey: "tasto.hotkeyModifier"), HotkeyModifier.controlOption.rawValue)
            XCTAssertEqual(ShortcutTable.load(from: defaults).activePreset, .controlOption)
        }
    }

    func testExactFlagMaskAndReleaseOwnership() {
        var sent: [MediaCommand] = []
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { cmd, _ in sent.append(cmd) }, log: { _ in })
        let arrow = key(kVK_UpArrow, [.command, .shift, .control])
        context.table.set(arrow, for: .volumeUp)
        let flags: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskNumericPad, .maskSecondaryFn, .maskAlphaShift]
        XCTAssertEqual(ShortcutModifiers(flags: flags), arrow.modifiers)
        XCTAssertFalse(context.handle(arrow.trigger, isDown: true, isRepeat: false, flags: flags.union(.maskAlternate), at: 0))
        XCTAssertFalse(context.handle(arrow.trigger, isDown: false, isRepeat: false, flags: flags, at: 1))
        XCTAssertTrue(context.handle(arrow.trigger, isDown: true, isRepeat: false, flags: flags, at: 2))
        XCTAssertTrue(context.handle(arrow.trigger, isDown: true, isRepeat: true, flags: flags, at: 3))
        context.flagsChanged([], at: 4)
        XCTAssertTrue(context.handle(arrow.trigger, isDown: true, isRepeat: true, flags: [], at: 5))
        context.table.apply(.option)
        XCTAssertTrue(context.handle(arrow.trigger, isDown: false, isRepeat: false, flags: [], at: 6))
        XCTAssertFalse(context.handle(arrow.trigger, isDown: false, isRepeat: false, flags: [], at: 7))
        XCTAssertEqual(sent, [.volumeUp])
    }

    func testSeparateNXAndVirtualOwnershipAndNonRepeatingActions() {
        var cycles = 0
        var sent: [MediaCommand] = []
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { cmd, _ in sent.append(cmd) },
                                                          log: { _ in }, cycle: { cycles += 1 })
        let a = key(kVK_ANSI_A, .option)
        XCTAssertEqual(kVK_ANSI_A, Int(NX_KEYTYPE_SOUND_UP))
        context.table.set(a, for: .cycleTargetDevice)
        let f13 = key(kVK_F13)
        context.table.set(f13, for: .ejectKeyboardToggle)
        XCTAssertTrue(context.handle(.mediaKey(.volumeUp), isDown: true, isRepeat: false, flags: .maskAlternate, at: 0))
        XCTAssertTrue(context.handle(a.trigger, isDown: true, isRepeat: false, flags: .maskAlternate, at: 1))
        XCTAssertTrue(context.handle(a.trigger, isDown: true, isRepeat: true, flags: .maskAlternate, at: 2))
        XCTAssertTrue(context.handle(a.trigger, isDown: false, isRepeat: false, flags: [], at: 3))
        XCTAssertTrue(context.handle(.mediaKey(.volumeUp), isDown: false, isRepeat: false, flags: [], at: 4))
        XCTAssertTrue(context.handle(f13.trigger, isDown: true, isRepeat: false, flags: .maskSecondaryFn, at: 5))
        XCTAssertTrue(context.handle(f13.trigger, isDown: false, isRepeat: false, flags: [], at: 6))
        XCTAssertEqual(cycles, 1)
        XCTAssertEqual(sent, [.volumeUp, .ejectKeyboardToggle])
    }

    func testCaptureSuppressesCommandsAndRepeatsThroughRelease() {
        var recordings = [ShortcutBinding]()
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { _, _ in XCTFail("Unexpected command") }, log: { _ in })
        for shortcut in [key(kVK_VolumeUp, .option), key(kVK_UpArrow, .control)] {
            context.capture = { recordings.append($0) }
            let flags = CGEventFlags(rawValue: shortcut.modifiers.rawValue).union(.maskNumericPad)
            XCTAssertTrue(context.handle(shortcut.trigger, isDown: true, isRepeat: false, flags: flags, at: 0))
            context.capture = nil
            context.table.set(shortcut, for: .volumeUp)
            XCTAssertTrue(context.handle(shortcut.trigger, isDown: true, isRepeat: true, flags: flags, at: 1))
            XCTAssertTrue(context.handle(shortcut.trigger, isDown: false, isRepeat: false, flags: [], at: 2))
            XCTAssertEqual(recordings.last, shortcut)
        }
        XCTAssertEqual(recordings.count, 2)
    }

    func testBurstOnlyContinuesMatchingVolumePair() {
        var sent: [MediaCommand] = []
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { cmd, _ in sent.append(cmd) }, log: { _ in })
        context.table.set(key(kVK_VolumeUp, .shift), for: .volumeDown)
        context.table.set(key(kVK_VolumeDown, .command), for: .volumeUp)
        let up = ShortcutTrigger.mediaKey(.volumeUp)
        XCTAssertTrue(context.handle(up, isDown: true, isRepeat: false, flags: [.maskShift, .maskSecondaryFn], at: 0))
        XCTAssertTrue(context.handle(up, isDown: false, isRepeat: false, flags: [], at: 1))
        context.flagsChanged([], at: 65_000_000)
        XCTAssertTrue(context.handle(up, isDown: true, isRepeat: false, flags: [], at: 90_000_000))
        XCTAssertFalse(context.handle(.mediaKey(.volumeDown), isDown: true, isRepeat: false, flags: [], at: 100_000_000))
        XCTAssertEqual(sent, [.volumeDown, .volumeDown])
    }

    @MainActor
    func testVirtualHoldAndModifierRelease() async throws {
        var sent: [MediaCommand] = []
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { cmd, _ in sent.append(cmd) },
                                                          log: { _ in }, liveFlags: { .maskControl })
        let arrow = key(kVK_DownArrow, .control)
        context.table.set(arrow, for: .volumeDown)
        XCTAssertTrue(context.handle(arrow.trigger, isDown: true, isRepeat: false, flags: .maskControl, at: 0))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(sent.count, 2)
        context.flagsChanged([], at: 400_000_000)
        let count = sent.count
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(sent.count, count)
        XCTAssertTrue(context.handle(arrow.trigger, isDown: false, isRepeat: false, flags: [], at: 550_000_000))
    }
}
