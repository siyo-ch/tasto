import Foundation

enum HIDConnectionPhase: Equatable {
    case idle, openingACL, openingControl, openingInterrupt, resettingLink, connected
    case failed(String)
}

enum HIDConnectionRecoveryAction: Equatable {
    case none
    case openACL(timeout: TimeInterval)
    case openControl(watchdog: TimeInterval)
    case openInterrupt(watchdog: TimeInterval)
    case resetLinkAndRetry(closeACL: Bool, maxDisconnectWait: TimeInterval, settleDelay: TimeInterval, reason: String)
    case connected
    case fail(reason: String, closeACL: Bool, requiresAppRestart: Bool = false)
}

/// One outgoing HID connection, including a bounded number of Classic link resets.
struct HIDConnectionAttemptState {
    private(set) var phase: HIDConnectionPhase = .idle
    private(set) var recoveryAttempt = 0
    private(set) var aclWasPreConnected = false
    private(set) var aclCompletedFast = false

    var isInProgress: Bool {
        switch phase {
        case .openingACL, .openingControl, .openingInterrupt, .resettingLink: true
        case .idle, .connected, .failed: false
        }
    }

    let maxRecoveryAttempts: Int
    let fastACLThreshold: TimeInterval
    let aclOpenTimeout: TimeInterval
    let fastControlOpenTimeout: TimeInterval
    let normalControlOpenTimeout: TimeInterval
    let interruptOpenTimeout: TimeInterval
    let maxACLDisconnectWait: TimeInterval
    let postDisconnectSettleDelay: TimeInterval

    init(
        maxRecoveryAttempts: Int = 2,
        fastACLThreshold: TimeInterval = 0.4,
        aclOpenTimeout: TimeInterval = 12,
        fastControlOpenTimeout: TimeInterval = 2.5,
        normalControlOpenTimeout: TimeInterval = 10,
        interruptOpenTimeout: TimeInterval = 2.5,
        maxACLDisconnectWait: TimeInterval = 2,
        postDisconnectSettleDelay: TimeInterval = 0.6
    ) {
        self.maxRecoveryAttempts = maxRecoveryAttempts
        self.fastACLThreshold = fastACLThreshold
        self.aclOpenTimeout = aclOpenTimeout
        self.fastControlOpenTimeout = fastControlOpenTimeout
        self.normalControlOpenTimeout = normalControlOpenTimeout
        self.interruptOpenTimeout = interruptOpenTimeout
        self.maxACLDisconnectWait = maxACLDisconnectWait
        self.postDisconnectSettleDelay = postDisconnectSettleDelay
    }

    mutating func beginOutgoing(aclAlreadyConnected: Bool) -> HIDConnectionRecoveryAction {
        recoveryAttempt = 0
        return openACL(alreadyConnected: aclAlreadyConnected)
    }

    mutating func aclDidComplete(succeeded: Bool, elapsed: TimeInterval, errorCode: Int32) -> HIDConnectionRecoveryAction {
        guard phase == .openingACL else { return .none }
        guard succeeded else {
            let reason = "ACL failed (\(errorCode))"
            if aclWasPreConnected && recoveryAttempt < maxRecoveryAttempts {
                return retry(reason, closeACL: true)
            }
            return fail(reason, closeACL: false)
        }
        aclCompletedFast = aclWasPreConnected || elapsed < fastACLThreshold
        phase = .openingControl
        return .openControl(watchdog: aclCompletedFast ? fastControlOpenTimeout : normalControlOpenTimeout)
    }

    mutating func aclDidTimeOut(isACLConnected: Bool) -> HIDConnectionRecoveryAction {
        guard phase == .openingACL else { return .none }
        return fail("HID connection timed out", closeACL: isACLConnected)
    }

    mutating func aclUnavailableBeforeChannel(
        psm: UInt16, aclLikelyLive: Bool = false, stillPoisonedAfterDetox: Bool = false
    ) -> HIDConnectionRecoveryAction {
        guard isOpening(psm: psm) else { return .none }
        let reason = "Classic ACL unavailable before PSM \(psm)"
        if !stillPoisonedAfterDetox && recoveryAttempt < maxRecoveryAttempts {
            return retry(reason, closeACL: aclLikelyLive)
        }
        // Only PSM 17 immediately follows a successful ACL callback.
        return fail(reason, closeACL: aclLikelyLive, requiresAppRestart: stillPoisonedAfterDetox || psm == 17)
    }

    mutating func controlChannelDidOpen() -> HIDConnectionRecoveryAction {
        guard phase == .openingControl else { return .none }
        phase = .openingInterrupt
        return .openInterrupt(watchdog: interruptOpenTimeout)
    }

    mutating func interruptChannelDidOpen() -> HIDConnectionRecoveryAction {
        guard phase == .openingInterrupt else { return .none }
        phase = .connected
        return .connected
    }

    mutating func channelDidFail(psm: UInt16, errorCode: Int32, isACLConnected: Bool) -> HIDConnectionRecoveryAction {
        guard isOpening(psm: psm) else { return .none }
        let reason = "PSM \(psm) open failed (\(errorCode))"
        if recoveryAttempt < maxRecoveryAttempts && (aclCompletedFast || psm == 19 || isACLConnected) {
            return retry(reason, closeACL: isACLConnected)
        }
        return fail(reason, closeACL: isACLConnected)
    }

    mutating func channelWatchdogDidFire(psm: UInt16, isACLConnected: Bool) -> HIDConnectionRecoveryAction {
        guard isOpening(psm: psm) else { return .none }
        // A freshly paged ACL may still be waiting for an OS pairing prompt on PSM 17.
        // Retrying that timeout could present the same prompt twice.
        if recoveryAttempt < maxRecoveryAttempts && (aclCompletedFast || psm == 19) {
            return retry("PSM \(psm) stalled (likely stale incoming channel)", closeACL: isACLConnected)
        }
        return fail("HID connection timed out", closeACL: isACLConnected)
    }

    mutating func linkResetDidFinish(aclStillConnected: Bool) -> HIDConnectionRecoveryAction {
        guard phase == .resettingLink else { return .none }
        return openACL(alreadyConnected: aclStillConnected)
    }

    private func isOpening(psm: UInt16) -> Bool {
        (phase == .openingControl && psm == 17) || (phase == .openingInterrupt && psm == 19)
    }

    private mutating func openACL(alreadyConnected: Bool) -> HIDConnectionRecoveryAction {
        aclWasPreConnected = alreadyConnected
        aclCompletedFast = alreadyConnected
        phase = .openingACL
        return .openACL(timeout: aclOpenTimeout)
    }

    private mutating func retry(_ reason: String, closeACL: Bool) -> HIDConnectionRecoveryAction {
        recoveryAttempt += 1
        phase = .resettingLink
        return .resetLinkAndRetry(
            closeACL: closeACL,
            maxDisconnectWait: maxACLDisconnectWait,
            settleDelay: postDisconnectSettleDelay,
            reason: "\(reason) — resetting Classic link and retrying (\(recoveryAttempt)/\(maxRecoveryAttempts))"
        )
    }

    private mutating func fail(_ reason: String, closeACL: Bool, requiresAppRestart: Bool = false) -> HIDConnectionRecoveryAction {
        phase = .failed(reason)
        return .fail(reason: reason, closeACL: closeACL, requiresAppRestart: requiresAppRestart)
    }
}
