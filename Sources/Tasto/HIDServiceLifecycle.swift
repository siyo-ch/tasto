import Foundation

enum HIDServiceLifecycleAction: Equatable {
    case none
    case publishNow
    case schedulePublish(delay: TimeInterval, reason: String)
    case teardown(removeSDPRecord: Bool, restoreCoD: Bool)
    case refreshPairedDevices
}

/// Pure, testable state machine coordinating Classic HID SDP lifecycle across
/// Bluetooth power cycles, macOS sleep/wake, publish retries, and newly-paired peer hydration.
struct HIDServiceLifecycleState {
    private(set) var desiredActive = false
    private(set) var isPublished = false
    private(set) var isPublishScheduled = false
    private(set) var isBluetoothPoweredOn = false
    private(set) var isSystemSleeping = false
    private(set) var publishRetriesExhausted = false
    private(set) var publishRetryCount = 0
    private(set) var needsPeerHydrationAfterReset = false
    private(set) var hasCompletedInitialDiscovery = false
    private(set) var knownPairedAddresses: Set<String> = []

    let maxPublishRetries: Int
    let powerOnRestartDelay: TimeInterval
    let wakeRestartDelay: TimeInterval
    let retryPublishDelay: TimeInterval

    init(
        maxPublishRetries: Int = 3,
        powerOnRestartDelay: TimeInterval = 0.6,
        wakeRestartDelay: TimeInterval = 1.0,
        retryPublishDelay: TimeInterval = 1.5
    ) {
        self.maxPublishRetries = maxPublishRetries
        self.powerOnRestartDelay = powerOnRestartDelay
        self.wakeRestartDelay = wakeRestartDelay
        self.retryPublishDelay = retryPublishDelay
    }

    mutating func requestStart(bluetoothPoweredOn: Bool) -> HIDServiceLifecycleAction {
        if isPublished {
            // Switching profiles tears down the retained Classic peers before republishing.
            needsPeerHydrationAfterReset = true
        }
        publishRetriesExhausted = false
        desiredActive = true
        isBluetoothPoweredOn = bluetoothPoweredOn
        publishRetryCount = 0
        isPublishScheduled = false

        guard !isSystemSleeping, bluetoothPoweredOn else {
            return .none
        }
        return .publishNow
    }

    mutating func requestStop() -> HIDServiceLifecycleAction {
        publishRetriesExhausted = false
        desiredActive = false
        publishRetryCount = 0
        isPublishScheduled = false
        needsPeerHydrationAfterReset = false

        guard isPublished else {
            return .none
        }
        isPublished = false
        return .teardown(removeSDPRecord: true, restoreCoD: true)
    }

    mutating func beginScheduledPublish() {
        isPublishScheduled = false
    }

    mutating func didPublish(succeeded: Bool) -> HIDServiceLifecycleAction {
        isPublishScheduled = false
        if succeeded {
            publishRetriesExhausted = false
            isPublished = true
            publishRetryCount = 0
            return .refreshPairedDevices
        }

        isPublished = false
        guard desiredActive, isBluetoothPoweredOn, !isSystemSleeping else { return .none }
        guard publishRetryCount < maxPublishRetries else {
            publishRetriesExhausted = true
            return .none
        }
        publishRetryCount += 1
        isPublishScheduled = true
        return .schedulePublish(
            delay: retryPublishDelay,
            reason: "Retry HID SDP publish (\(publishRetryCount)/\(maxPublishRetries))"
        )
    }

    mutating func bluetoothPowerDidChange(isOn: Bool) -> HIDServiceLifecycleAction {
        let wasOn = isBluetoothPoweredOn
        isBluetoothPoweredOn = isOn

        if !isOn {
            publishRetriesExhausted = false
            let shouldTeardown = isPublished || wasOn || isPublishScheduled
            isPublished = false
            isPublishScheduled = false
            publishRetryCount = 0
            needsPeerHydrationAfterReset = true
            return shouldTeardown ? .teardown(removeSDPRecord: false, restoreCoD: false) : .none
        }

        guard desiredActive, !isSystemSleeping else {
            return .none
        }
        if (!wasOn || !isPublished), !isPublishScheduled, !publishRetriesExhausted {
            publishRetryCount = 0
            isPublishScheduled = true
            return .schedulePublish(delay: powerOnRestartDelay, reason: "Bluetooth powered ON")
        }
        return .none
    }

    mutating func systemWillSleep() -> HIDServiceLifecycleAction {
        publishRetriesExhausted = false
        isSystemSleeping = true
        isPublishScheduled = false
        publishRetryCount = 0
        needsPeerHydrationAfterReset = true

        guard isPublished else {
            return .none
        }
        isPublished = false
        return .teardown(removeSDPRecord: true, restoreCoD: false)
    }

    mutating func systemDidWake(bluetoothPoweredOn: Bool) -> HIDServiceLifecycleAction {
        publishRetriesExhausted = false
        isSystemSleeping = false
        isBluetoothPoweredOn = bluetoothPoweredOn

        guard desiredActive, bluetoothPoweredOn, !isPublishScheduled else {
            return .none
        }
        publishRetryCount = 0
        isPublishScheduled = true
        return .schedulePublish(delay: wakeRestartDelay, reason: "System woke from sleep")
    }

    /// Updates known paired addresses and returns the minimal set of devices whose Classic peer
    /// metadata should be hydrated in the main process (`IOBluetoothDevice(addressString:)`).
    ///
    /// Cold starts leave existing dual-mode peers alone. After a reset, restore media targets
    /// and user preferences as well as newly paired devices, even if discovery was interrupted.
    mutating func recordDiscoveredPairedDevices(
        _ devices: [PairedClassicDevice],
        preferredAddresses: Set<String> = [],
        canHydrate: Bool = true
    ) -> [PairedClassicDevice] {
        guard canHydrate else { return [] }

        var candidates = hasCompletedInitialDiscovery
            ? devices.filter { !knownPairedAddresses.contains($0.id) }
            : []
        if needsPeerHydrationAfterReset {
            let normalizedPreferred = Set(preferredAddresses.map(PairedClassicDevice.normalizeAddress))
            candidates += devices.filter { $0.isLikelyMediaTarget || normalizedPreferred.contains($0.id) }
            needsPeerHydrationAfterReset = false
        }

        hasCompletedInitialDiscovery = true
        knownPairedAddresses = Set(devices.map(\.id))
        // Keep newly paired peers first and preserve discovery order within each group.
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.id).inserted }
    }
}
