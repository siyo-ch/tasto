import Carbon
import AppKit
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

    @MainActor
    func testVolumeCaptureAndHoldStayResponsiveWhileMainThreadIsBlocked() {
        let loop = HotkeyEventLoop()
        let repeatReceived = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { command, repeated in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(command, .volumeUp)
            if repeated { repeatReceived.signal() }
        }, log: { _ in }, liveFlags: { .maskAlternate })
        let press = up
        let keyUp = release
        loop.perform {
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertTrue(context.handle(press, flags: .maskAlternate, at: 0))
        }
        // Intentionally block the main run loop longer than the initial hold
        // delay. An event source or timer on RunLoop.main cannot pass this.
        XCTAssertEqual(repeatReceived.wait(timeout: .now() + 2), .success)
        loop.perform {
            XCTAssertTrue(context.handle(keyUp, flags: [], at: 450_000_000))
            context.uninstallTap()
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
    }

    @MainActor
    func testSystemDefinedVolumeBurstNeverReachesMacDuringUIStall() throws {
        let loop = HotkeyEventLoop()
        let finished = DispatchSemaphore(value: 0)
        // The Mini sent another volume step during an 83 ms UI interval.
        // Decode real NX-formatted events locally, without posting any keys.
        let events = try [0x10a00, 0x10b00, 0x10a00, 0x10b00, 0x0a00, 0x0b00].enumerated().map { index, data in
            let event = try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: index < 4 ? .option : [],
                timestamp: 5, windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1
            )?.cgEvent)
            event.timestamp = [0, 45, 83, 110, 900, 940][index] * 1_000_000
            return event
        }
        loop.perform {
            var delivered: [MediaCommand] = []
            let context = GlobalHotkeyMonitor.CallbackContext(
                handler: { command, _ in delivered.append(command) }, log: { _ in }, liveFlags: { [] }
            )
            let consumed = events.map {
                GlobalHotkeyMonitor.shouldConsume($0, type: $0.type, context: context)
            }
            XCTAssertEqual(consumed, [true, true, true, true, false, false])
            XCTAssertEqual(delivered, [.volumeDown, .volumeDown])
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
    }

    func testTimeoutRecoveryKeepsReleaseOwnershipAndDoesNotStealNextPress() {
        let recorder = Recorder()
        let context = recorder.context
        XCTAssertTrue(context.handle(up, flags: .maskAlternate, at: 0))
        context.recoverDisabledTap(.tapDisabledByTimeout)
        XCTAssertTrue(context.handle(hardwareRepeat, flags: [], at: 600_000_000))
        XCTAssertTrue(context.handle(release, flags: [], at: 610_000_000))
        XCTAssertFalse(context.handle(release, flags: [], at: 620_000_000))
        XCTAssertTrue(context.handle(up, flags: .maskAlternate, at: 700_000_000))
        context.recoverDisabledTap(.tapDisabledByTimeout)
        // Even if the original release never arrived, a new, unmodified
        // press and its own release both belong to the Mac.
        XCTAssertFalse(context.handle(up, flags: [], at: 810_000_000))
        XCTAssertFalse(context.handle(release, flags: [], at: 820_000_000))
        XCTAssertEqual(recorder.commands, [.volumeUp, .volumeUp])
    }

    func testEventLoopDrainsQueuedTeardownAfterLastOwnerIsReleased() {
        let stopped = DispatchSemaphore(value: 0)
        var loop: HotkeyEventLoop? = HotkeyEventLoop()
        let context = GlobalHotkeyMonitor.CallbackContext(handler: { _, _ in }, log: { _ in })
        let press = down
        loop?.perform {
            XCTAssertTrue(context.handle(press, flags: .maskAlternate, at: 0))
        }
        loop?.perform {
            context.uninstallTap()
            XCTAssertFalse(context.handle(.mediaKey(.volumeDown), isDown: false,
                                          isRepeat: false, flags: [], at: 1))
            stopped.signal()
        }
        loop = nil
        XCTAssertEqual(stopped.wait(timeout: .now() + 1), .success)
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
