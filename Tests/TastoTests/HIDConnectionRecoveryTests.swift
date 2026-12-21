import XCTest
@testable import Tasto

final class HIDConnectionRecoveryTests: XCTestCase {
    private func expectedReset(_ reason: String, attempt: Int, closeACL: Bool = true) -> HIDConnectionRecoveryAction {
        .resetLinkAndRetry(
            closeACL: closeACL, maxDisconnectWait: 2, settleDelay: 0.6,
            reason: "\(reason) — resetting Classic link and retrying (\(attempt)/2)"
        )
    }

    private func assertFreshRetrySucceeds(_ state: inout HIDConnectionAttemptState, after attempts: Int) {
        XCTAssertEqual(state.phase, .resettingLink)
        XCTAssertTrue(state.isInProgress)
        XCTAssertEqual(state.linkResetDidFinish(aclStillConnected: false), .openACL(timeout: 12))
        XCTAssertFalse(state.aclWasPreConnected)
        XCTAssertFalse(state.aclCompletedFast)
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 2.5, errorCode: 0), .openControl(watchdog: 10))
        XCTAssertEqual(state.controlChannelDidOpen(), .openInterrupt(watchdog: 2.5))
        XCTAssertEqual(state.interruptChannelDidOpen(), .connected)
        XCTAssertEqual(state.phase, .connected)
        XCTAssertEqual(state.recoveryAttempt, attempts)
        XCTAssertFalse(state.isInProgress)
    }

    func testPreconnectedACLUsesShortWatchdogEvenWithSlowCallback() {
        var state = HIDConnectionAttemptState()
        XCTAssertEqual(state.beginOutgoing(aclAlreadyConnected: true), .openACL(timeout: 12))
        XCTAssertTrue(state.aclWasPreConnected)
        XCTAssertTrue(state.aclCompletedFast)
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 1, errorCode: 0), .openControl(watchdog: 2.5))
        XCTAssertEqual(
            state.channelWatchdogDidFire(psm: 17, isACLConnected: true),
            expectedReset("PSM 17 stalled (likely stale incoming channel)", attempt: 1)
        )
        assertFreshRetrySucceeds(&state, after: 1)
    }

    func testFastACLAndStillConnectedFirstResetRecoverOnThirdAttempt() {
        var state = HIDConnectionAttemptState()
        XCTAssertEqual(state.beginOutgoing(aclAlreadyConnected: false), .openACL(timeout: 12))
        XCTAssertFalse(state.aclWasPreConnected)
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 0.05, errorCode: 0), .openControl(watchdog: 2.5))
        XCTAssertTrue(state.aclCompletedFast)
        XCTAssertEqual(
            state.channelWatchdogDidFire(psm: 17, isACLConnected: true),
            expectedReset("PSM 17 stalled (likely stale incoming channel)", attempt: 1)
        )
        XCTAssertEqual(state.linkResetDidFinish(aclStillConnected: true), .openACL(timeout: 12))
        XCTAssertTrue(state.aclWasPreConnected)
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 1, errorCode: 0), .openControl(watchdog: 2.5))
        XCTAssertEqual(
            state.channelWatchdogDidFire(psm: 17, isACLConnected: true),
            expectedReset("PSM 17 stalled (likely stale incoming channel)", attempt: 2)
        )
        assertFreshRetrySucceeds(&state, after: 2)
    }

    func testRepeatedFastControlStallsExhaustBudgetUntilNewUserAttempt() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: false)
        for attempt in 1...2 {
            _ = state.aclDidComplete(succeeded: true, elapsed: 0.05, errorCode: 0)
            XCTAssertEqual(
                state.channelWatchdogDidFire(psm: 17, isACLConnected: true),
                expectedReset("PSM 17 stalled (likely stale incoming channel)", attempt: attempt)
            )
            _ = state.linkResetDidFinish(aclStillConnected: false)
        }
        _ = state.aclDidComplete(succeeded: true, elapsed: 0.05, errorCode: 0)
        XCTAssertEqual(state.channelWatchdogDidFire(psm: 17, isACLConnected: true),
                       .fail(reason: "HID connection timed out", closeACL: true))
        XCTAssertEqual(state.phase, .failed("HID connection timed out"))
        XCTAssertFalse(state.isInProgress)
        XCTAssertEqual(state.recoveryAttempt, 2)
        XCTAssertEqual(state.beginOutgoing(aclAlreadyConnected: false), .openACL(timeout: 12))
        XCTAssertEqual(state.recoveryAttempt, 0)
    }

    func testFreshControlStallDoesNotRepeatPairingPrompt() {
        for connected in [true, false] {
            var state = HIDConnectionAttemptState()
            _ = state.beginOutgoing(aclAlreadyConnected: false)
            XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 2.5, errorCode: 0), .openControl(watchdog: 10))
            XCTAssertEqual(state.channelWatchdogDidFire(psm: 17, isACLConnected: connected),
                           .fail(reason: "HID connection timed out", closeACL: connected))
            XCTAssertEqual(state.recoveryAttempt, 0)
            XCTAssertFalse(state.isInProgress)
        }
    }

    func testInterruptStallRetriesEvenAfterFreshPage() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: false)
        _ = state.aclDidComplete(succeeded: true, elapsed: 2.5, errorCode: 0)
        XCTAssertEqual(state.controlChannelDidOpen(), .openInterrupt(watchdog: 2.5))
        XCTAssertEqual(
            state.channelWatchdogDidFire(psm: 19, isACLConnected: true),
            expectedReset("PSM 19 stalled (likely stale incoming channel)", attempt: 1)
        )
        assertFreshRetrySucceeds(&state, after: 1)
    }

    func testLostACLBeforeChannelRetriesWithoutClosingLink() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: false)
        _ = state.aclDidComplete(succeeded: true, elapsed: 2.5, errorCode: 0)
        XCTAssertEqual(state.aclUnavailableBeforeChannel(psm: 17),
                       expectedReset("Classic ACL unavailable before PSM 17", attempt: 1, closeACL: false))
        assertFreshRetrySucceeds(&state, after: 1)
    }

    func testExplicitControlErrorOnLiveFreshACLCanRetryButHasABound() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: false)
        for attempt in 1...2 {
            _ = state.aclDidComplete(succeeded: true, elapsed: 2, errorCode: 0)
            XCTAssertEqual(state.channelDidFail(psm: 17, errorCode: 454, isACLConnected: true),
                           expectedReset("PSM 17 open failed (454)", attempt: attempt))
            _ = state.linkResetDidFinish(aclStillConnected: false)
        }
        _ = state.aclDidComplete(succeeded: true, elapsed: 2, errorCode: 0)
        XCTAssertEqual(state.channelDidFail(psm: 17, errorCode: 454, isACLConnected: true),
                       .fail(reason: "PSM 17 open failed (454)", closeACL: true))
        XCTAssertEqual(state.phase, .failed("PSM 17 open failed (454)"))
    }

    func testExplicitErrorOnDroppedFreshACLOnlyRetriesInterrupt() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: false)
        _ = state.aclDidComplete(succeeded: true, elapsed: 2, errorCode: 0)
        var interrupt = state
        XCTAssertEqual(state.channelDidFail(psm: 17, errorCode: -1, isACLConnected: false),
                       .fail(reason: "PSM 17 open failed (-1)", closeACL: false))
        _ = interrupt.controlChannelDidOpen()
        XCTAssertEqual(interrupt.channelDidFail(psm: 19, errorCode: -1, isACLConnected: false),
                       expectedReset("PSM 19 open failed (-1)", attempt: 1, closeACL: false))
    }

    func testACLFailureOnlyRetriesPreconnectedLink() {
        var state = HIDConnectionAttemptState()
        _ = state.beginOutgoing(aclAlreadyConnected: true)
        XCTAssertEqual(state.aclDidComplete(succeeded: false, elapsed: 0, errorCode: -1),
                       expectedReset("ACL failed (-1)", attempt: 1))
        _ = state.linkResetDidFinish(aclStillConnected: false)
        XCTAssertEqual(state.aclDidComplete(succeeded: false, elapsed: 0, errorCode: -1),
                       .fail(reason: "ACL failed (-1)", closeACL: false))
    }

    func testACLTimeoutClosesOnlyLiveLinkAndIgnoresLateCompletion() {
        for connected in [true, false] {
            var state = HIDConnectionAttemptState()
            _ = state.beginOutgoing(aclAlreadyConnected: true)
            XCTAssertEqual(state.aclDidTimeOut(isACLConnected: connected),
                           .fail(reason: "HID connection timed out", closeACL: connected))
            XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 13, errorCode: 0), .none)
            XCTAssertEqual(state.phase, .failed("HID connection timed out"))
        }
    }

    func testCustomTimingsThresholdAndSharedRetryBudget() {
        var state = HIDConnectionAttemptState(
            maxRecoveryAttempts: 1, fastACLThreshold: 1, aclOpenTimeout: 8,
            fastControlOpenTimeout: 3, normalControlOpenTimeout: 7, interruptOpenTimeout: 4,
            maxACLDisconnectWait: 5, postDisconnectSettleDelay: 1
        )
        XCTAssertEqual(state.beginOutgoing(aclAlreadyConnected: false), .openACL(timeout: 8))
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 0.99, errorCode: 0), .openControl(watchdog: 3))
        XCTAssertEqual(state.channelWatchdogDidFire(psm: 17, isACLConnected: false), .resetLinkAndRetry(
            closeACL: false, maxDisconnectWait: 5, settleDelay: 1,
            reason: "PSM 17 stalled (likely stale incoming channel) — resetting Classic link and retrying (1/1)"
        ))
        XCTAssertEqual(state.linkResetDidFinish(aclStillConnected: false), .openACL(timeout: 8))
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 1, errorCode: 0), .openControl(watchdog: 7))
        XCTAssertEqual(state.controlChannelDidOpen(), .openInterrupt(watchdog: 4))
        XCTAssertEqual(state.aclUnavailableBeforeChannel(psm: 19),
                       .fail(reason: "Classic ACL unavailable before PSM 19", closeACL: false))
    }

    func testStaleAndMismatchedCallbacksDoNotAdvanceOrConsumeRetries() {
        var state = HIDConnectionAttemptState()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isInProgress)
        XCTAssertEqual(state.aclDidComplete(succeeded: true, elapsed: 0, errorCode: 0), .none)
        XCTAssertEqual(state.aclUnavailableBeforeChannel(psm: 17), .none)
        _ = state.beginOutgoing(aclAlreadyConnected: true)
        XCTAssertTrue(state.isInProgress)
        XCTAssertEqual(state.linkResetDidFinish(aclStillConnected: false), .none)
        XCTAssertEqual(state.controlChannelDidOpen(), .none)
        _ = state.aclDidComplete(succeeded: true, elapsed: 0, errorCode: 0)
        XCTAssertEqual(state.aclDidTimeOut(isACLConnected: true), .none)
        XCTAssertEqual(state.interruptChannelDidOpen(), .none)
        XCTAssertEqual(state.channelDidFail(psm: 19, errorCode: 454, isACLConnected: true), .none)
        XCTAssertEqual(state.channelWatchdogDidFire(psm: 19, isACLConnected: true), .none)
        XCTAssertEqual(state.phase, .openingControl)
        _ = state.controlChannelDidOpen()
        XCTAssertEqual(state.controlChannelDidOpen(), .none)
        XCTAssertEqual(state.channelWatchdogDidFire(psm: 17, isACLConnected: true), .none)
        XCTAssertEqual(state.channelDidFail(psm: 17, errorCode: 454, isACLConnected: true), .none)
        XCTAssertEqual(state.phase, .openingInterrupt)
        XCTAssertEqual(state.recoveryAttempt, 0)
        _ = state.channelWatchdogDidFire(psm: 19, isACLConnected: true)
        XCTAssertEqual(state.interruptChannelDidOpen(), .none)
        XCTAssertEqual(state.channelWatchdogDidFire(psm: 19, isACLConnected: true), .none)
        assertFreshRetrySucceeds(&state, after: 1)
        XCTAssertEqual(state.channelDidFail(psm: 19, errorCode: 454, isACLConnected: true), .none)
        XCTAssertEqual(state.phase, .connected)
    }
}
