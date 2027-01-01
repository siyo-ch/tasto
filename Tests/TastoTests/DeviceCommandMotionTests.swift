import XCTest
@testable import Tasto

final class DeviceCommandMotionTests: XCTestCase {
    private func feedback(_ command: MediaCommand, to addresses: [String] = ["tablet"]) -> CommandFeedback {
        CommandFeedback(command: command, source: .ui, targetAddresses: addresses)
    }

    func testVolumePulsesContractTogetherAndRotateInOppositeDirections() throws {
        var motion = DeviceCommandMotion()
        motion.trigger(feedback(.volumeDown), reduceMotion: false, now: 0)
        let down = try XCTUnwrap(motion.pulse(for: "tablet"))
        motion.trigger(feedback(.volumeUp), reduceMotion: false, now: 1)
        let up = try XCTUnwrap(motion.pulse(for: "tablet"))

        for time in [0.0, 0.036, 0.075, 0.125, 0.22, 0.414] {
            XCTAssertEqual(up.pose(at: time).y, down.pose(at: time).y)
            XCTAssertEqual(up.pose(at: time).ringScale, down.pose(at: time).ringScale)
            let plus = try XCTUnwrap(up.volumeWaves(at: time).first)
            let minus = try XCTUnwrap(down.volumeWaves(at: time).first)
            XCTAssertEqual(plus.radius, minus.radius)
            XCTAssertEqual(plus.rotation, -minus.rotation)
            XCTAssertEqual(plus.opacity, minus.opacity)
        }
        XCTAssertEqual(up.pose(at: 0.075).ringScale, 0.90)
        XCTAssertEqual(up.pose(at: 0.075).warmth, 0)
        XCTAssertEqual(down.pose(at: 0.075).warmth, 1)
        XCTAssertGreaterThan(try XCTUnwrap(up.volumeWaves(at: 0.15).first).rotation, 0)
        XCTAssertTrue(down.volumeWaves(at: 0.42).isEmpty)
    }

    func testHoldCapsWavesAndReversalDoesNotCarryOppositeArcs() throws {
        var motion = DeviceCommandMotion()
        for index in 0..<50 {
            motion.trigger(feedback(.volumeUp), reduceMotion: false, now: Double(index) * 0.06)
        }
        let held = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertEqual(held.volumeWaves(at: 0.04).count, 3)
        motion.trigger(feedback(.volumeDown), reduceMotion: false, now: 3)
        let reversed = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertEqual(reversed.volumeWaves(at: 0.04).count, 1)
        XCTAssertEqual(reversed.pose(at: 0), held.pose(at: 3 - held.start))
    }

    func testTransportAndMuteMatchThePressedCommandAndReturnToRest() throws {
        var motion = DeviceCommandMotion()
        motion.trigger(feedback(.previousTrack), reduceMotion: false, now: 0)
        let previous = try XCTUnwrap(motion.pulse(for: "tablet"))
        motion.trigger(feedback(.nextTrack), reduceMotion: false, now: 1)
        let next = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertEqual(next.pose(at: 0.085).x, 0.38)
        XCTAssertEqual(previous.pose(at: 0.085).x, -0.38)
        XCTAssertEqual(previous.pose(at: 0.085).degrees, -next.pose(at: 0.085).degrees)
        motion.trigger(feedback(.playPause), reduceMotion: false, now: 1.08)
        let play = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertEqual(play.pose(at: 0), next.pose(at: play.start - next.start))
        XCTAssertLessThan(play.pose(at: 0.075).scale, 1)
        XCTAssertGreaterThan(play.pose(at: 0.17).scale, 1)
        motion.clearPulse()
        motion.trigger(feedback(.playPause), reduceMotion: false, now: 2)
        let pause = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertNotEqual(play.showPlay, pause.showPlay)
        motion.trigger(feedback(.mute), reduceMotion: false, now: 3)
        let mute = try XCTUnwrap(motion.pulse(for: "tablet"))
        XCTAssertEqual(mute.pose(at: 0.105).coral, 1)
        XCTAssertLessThan(mute.pose(at: 0.045).shake, 0)
        XCTAssertGreaterThan(mute.pose(at: 0.105).shake, 0)
        for pulse in [previous, next, play, pause, mute] {
            XCTAssertEqual(pulse.pose(at: 0.42), .init())
        }
    }

    func testOnlyAddressedPeersRespondToPanelAndHotkeyCommands() {
        var motion = DeviceCommandMotion()
        motion.trigger(feedback(.mute), reduceMotion: false, now: 0)
        XCTAssertNil(motion.pulse(for: "phone"))
        let sync = CommandFeedback(command: .volumeUp, source: .hotkey, targetAddresses: ["tablet", "phone"])
        motion.trigger(sync, reduceMotion: false, now: 0.105)
        XCTAssertEqual(motion.pulse(for: "phone")?.pose(at: 0), .init())
        XCTAssertEqual(motion.pulse(for: "phone")?.start, motion.pulse(for: "tablet")?.start)
        XCTAssertNil(motion.pulse(for: "tv"))
        motion.clearPulse()
        XCTAssertFalse(motion.hasPulse)
        motion.trigger(feedback(.mute, to: []), reduceMotion: false, now: 1)
        XCTAssertFalse(motion.hasPulse)
    }

    func testReduceMotionKeepsGeometryFixed() throws {
        var motion = DeviceCommandMotion()
        for command in [MediaCommand.volumeUp, .volumeDown, .mute, .previousTrack, .playPause, .nextTrack] {
            motion.trigger(feedback(command), reduceMotion: true, now: 0)
            let pulse = try XCTUnwrap(motion.pulse(for: "tablet"))
            let pose = pulse.pose(at: 0.075, reduceMotion: true)
            XCTAssertEqual(pose.ringScale, 1)
            XCTAssertEqual(pose.scale, 1)
            XCTAssertEqual([pose.x, pose.y, pose.shake, pose.degrees], [0, 0, 0, 0])
            XCTAssertGreaterThan(pose.fade, 0)
            XCTAssertEqual(pulse.pose(at: 0.15, reduceMotion: true).fade, 0, accuracy: 1e-10)
        }
    }
}
