import Foundation

struct ClassicDeviceDetoxReport: Equatable, Sendable {
    let unregisteredBLEEvents: Bool
    let clearedStalePeripheral: Bool
    let stillHasPeripheral: Bool
    let classicPeerState: Int?
}

protocol ClassicBluetoothSanitizing {
    @MainActor func disableCoordinatorBLEConnectionEvents(completion: (@MainActor (Bool) -> Void)?)
    @MainActor func prepareClassicDevice(_ device: AnyObject, completion: @escaping @MainActor (ClassicDeviceDetoxReport) -> Void)
    func inspectClassicDevice(_ device: AnyObject) -> (hasPeripheral: Bool, classicPeerState: Int?)
}

/// macOS 27 can attach a BLE peripheral to the shared Classic device, masking its ACL state.
struct LiveClassicBluetoothSanitizer: ClassicBluetoothSanitizing {
    private let coordinatorClass: AnyClass?

    init(coordinatorClass: AnyClass? = NSClassFromString("IOBluetoothCoreBluetoothCoordinator")) {
        self.coordinatorClass = coordinatorClass
    }

    @MainActor func disableCoordinatorBLEConnectionEvents(completion: (@MainActor (Bool) -> Void)?) {
        onCoordinatorQueue { disabled in
            if let completion { DispatchQueue.main.async { completion(disabled) } }
        }
    }

    @MainActor func prepareClassicDevice(_ device: AnyObject, completion: @escaping @MainActor (ClassicDeviceDetoxReport) -> Void) {
        onCoordinatorQueue { disabled in
            let hadPeripheral = object(device, "peripheral") != nil
            if hadPeripheral { _ = sendNil(device, "setPeripheral:") }
            let after = inspectClassicDevice(device)
            let report = ClassicDeviceDetoxReport(
                unregisteredBLEEvents: disabled,
                clearedStalePeripheral: hadPeripheral && !after.hasPeripheral,
                stillHasPeripheral: after.hasPeripheral,
                classicPeerState: after.classicPeerState
            )
            DispatchQueue.main.async { completion(report) }
        }
    }

    func inspectClassicDevice(_ device: AnyObject) -> (hasPeripheral: Bool, classicPeerState: Int?) {
        (object(device, "peripheral") != nil, object(device, "peer").flatMap(state))
    }

    // Serialize the manager access and device mutation with Apple's BLE delegate callbacks.
    private func onCoordinatorQueue(_ work: @escaping (Bool) -> Void) {
        guard let coordinatorClass, let coordinator = object(coordinatorClass as AnyObject, "sharedInstance"),
              let queue = object(coordinator, "coordinatorQueue") as? DispatchQueue else {
            work(false)
            return
        }
        queue.async {
            let disabled = object(coordinator, "centralManager").map { manager in
                state(manager) == 5 && sendNil(manager, "registerForConnectionEventsWithOptions:")
            } ?? false
            work(disabled)
        }
    }

    // These ObjC getters return +0 objects. An owning IMP return type would over-release them.
    private func object(_ target: AnyObject, _ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard target.responds(to: selector), let imp = target.method(for: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        return unsafeBitCast(imp, to: Getter.self)(target, selector)?.takeUnretainedValue()
    }

    private func state(_ target: AnyObject) -> Int? {
        let selector = NSSelectorFromString("state")
        guard target.responds(to: selector), let imp = target.method(for: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        return unsafeBitCast(imp, to: Getter.self)(target, selector)
    }

    private func sendNil(_ target: AnyObject, _ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard target.responds(to: selector), let imp = target.method(for: selector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(imp, to: Setter.self)(target, selector, nil)
        return true
    }
}
