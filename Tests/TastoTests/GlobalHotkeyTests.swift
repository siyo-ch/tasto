import Carbon
import XCTest
@testable import Tasto

final class GlobalHotkeyTests: XCTestCase {
    private let up = MediaKeyEvent(data1: 0x00000a00)!
    private let release = MediaKeyEvent(data1: 0x00000b00)!
    private let down = MediaKeyEvent(data1: 0x00010a00)!
    private let hardwareRepeat = MediaKeyEvent(data1: 0x00000a01)!

    private final class Recorder {
        var flags: CGEventFlags = []
        var commands: [MediaCommand] = []
        lazy var context = GlobalHotkeyMonitor.CallbackContext(
            handler: { [weak self] command, _ in self?.commands.append(command) },
            log: { _ in },
            liveFlags: { [weak self] in self?.flags ?? [] }
        )
    }

    func testDecoding() {
        XCTAssertTrue(hardwareRepeat.isRepeat)
        XCTAssertFalse(release.isDown)
        XCTAssertNil(MediaKeyEvent(data1: 0x00000c00))
        XCTAssertNil(MediaKeyEvent(data1: 0xffff0a00))
        XCTAssertNil(MediaKeyEvent(virtualKey: kVK_F11, isDown: true, isRepeat: false))
        XCTAssertNil(MediaKeyEvent(virtualKey: kVK_F12, isDown: true, isRepeat: false))
        XCTAssertEqual(MediaKeyEvent(virtualKey: kVK_VolumeUp, isDown: true, isRepeat: false)?.code, up.code)
        XCTAssertEqual(MediaKeyEvent(virtualKey: kVK_VolumeDown, isDown: false, isRepeat: false)?.code, down.code)
    }

    func testRotaryReversalAfterEarlyFlagsChange() {
        let r = Recorder()
        let ctx = r.context
        // Relative timings from 15:21:03.068. First release timing is synthetic.
        XCTAssertTrue(ctx.handle(down, flags: .maskAlternate, at: 0))
        let downRelease = MediaKeyEvent(data1: 0x00010b00)!
        XCTAssertTrue(ctx.handle(downRelease, flags: [], at: 7_000_000))
        ctx.flagsChanged([], at: 40_000_000)
        for ms: UInt64 in [61, 86, 153, 186, 219, 627, 686, 719, 834, 860, 944, 1032, 1483, 1553, 1586, 1653, 1696] {
            let increasing = (627...1032).contains(ms)
            let time = ms * 1_000_000
            XCTAssertTrue(ctx.handle(increasing ? up : down, flags: [], at: time))
            XCTAssertTrue(ctx.handle(increasing ? release : downRelease, flags: [], at: time + 5_000_000))
        }
        XCTAssertEqual(r.commands, Array(repeating: .volumeDown, count: 6)
            + Array(repeating: .volumeUp, count: 7) + Array(repeating: .volumeDown, count: 5))
        XCTAssertFalse(ctx.handle(up, flags: [], at: 2_300_000_000))
        XCTAssertFalse(ctx.handle(release, flags: [], at: 2_301_000_000))
    }

    func testIsolatedPressDoesNotClaimLaterLocalVolumeOrMedia() {
        let r = Recorder()
        let ctx = r.context
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 0))
        ctx.flagsChanged([], at: 40_000_000)
        XCTAssertTrue(ctx.handle(release, flags: [], at: 45_000_000))
        XCTAssertFalse(ctx.handle(down, flags: [], at: 260_000_000))
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 300_000_000))
        ctx.flagsChanged([], at: 305_000_000)
        let mute = MediaKeyEvent(data1: Int(NX_KEYTYPE_MUTE) << 16 | 0x0a00)!
        XCTAssertFalse(ctx.handle(mute, flags: [], at: 320_000_000))
        XCTAssertFalse(ctx.handle(down, flags: [], at: 330_000_000))
        XCTAssertEqual(r.commands, [.volumeUp, .volumeUp])
    }

    @MainActor
    func testHardwareHoldAfterEarlyModifierLoss() async throws {
        let r = Recorder()
        let ctx = r.context
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 0))
        ctx.flagsChanged([], at: 40_000_000)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(r.commands.count, 1)
        XCTAssertTrue(ctx.handle(hardwareRepeat, flags: [], at: 350_000_000))
        XCTAssertTrue(ctx.handle(release, flags: [], at: 360_000_000))
        XCTAssertEqual(r.commands, [.volumeUp, .volumeUp])
    }

    func testModifierReleaseAndConflicts() {
        let r = Recorder()
        let ctx = r.context
        XCTAssertFalse(ctx.handle(up, flags: [], at: 0))
        XCTAssertFalse(ctx.handle(up, flags: [.maskControl, .maskAlternate], at: 0))
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 1))
        ctx.flagsChanged([], at: 110_000_000)
        XCTAssertTrue(ctx.handle(release, flags: [], at: 115_000_000))
        XCTAssertFalse(ctx.handle(up, flags: [], at: 120_000_000))
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 130_000_000))
        ctx.flagsChanged([], at: 140_000_000)
        XCTAssertFalse(ctx.handle(down, flags: .maskCommand, at: 160_000_000))
        XCTAssertFalse(ctx.handle(up, flags: [], at: 180_000_000))
        ctx.modifier = .controlOption
        XCTAssertFalse(ctx.handle(up, flags: .maskControl, at: 190_000_000))
        XCTAssertTrue(ctx.handle(up, flags: [.maskControl, .maskAlternate], at: 200_000_000))
        ctx.resetGesture()
    }

    @MainActor
    func testHoldSurvivesIsolatedRepeatAndStopsOnKeyUp() async throws {
        let r = Recorder()
        r.flags = .maskAlternate
        let ctx = r.context
        XCTAssertTrue(ctx.handle(up, flags: r.flags, at: 0))
        XCTAssertTrue(ctx.handle(hardwareRepeat, flags: r.flags, at: 1))
        XCTAssertEqual(r.commands.count, 1)
        ctx.flagsChanged([], at: 30_000_000)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThanOrEqual(r.commands.count, 3)
        XCTAssertTrue(ctx.handle(release, flags: r.flags, at: 500_000_000))
        let count = r.commands.count
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(count, r.commands.count)
    }

    @MainActor
    func testNoSyntheticStepsAfterModifierLossOrShortTaps() async throws {
        let r = Recorder()
        let ctx = r.context
        XCTAssertTrue(ctx.handle(up, flags: .maskAlternate, at: 0))
        ctx.flagsChanged([], at: 42_000_000)
        XCTAssertTrue(ctx.handle(release, flags: [], at: 50_000_000))
        XCTAssertTrue(ctx.handle(hardwareRepeat, flags: [], at: 60_000_000))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(r.commands, [.volumeUp, .volumeUp])
        ctx.resetGesture()
        XCTAssertFalse(ctx.handle(down, flags: [], at: 470_000_000))
    }
}
