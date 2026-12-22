import Foundation

/// A single serial run loop for the event tap and its hold timer. Bluetooth,
/// HUD rendering and SwiftUI layout must never delay a WindowServer reply.
final class HotkeyEventLoop: @unchecked Sendable {
    private final class Startup: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var loop: CFRunLoop!
    }

    private let loop: CFRunLoop

    init() {
        let startup = Startup()
        let thread = Thread {
            // Keep the loop alive between stop/start operations. In particular,
            // removing a tap must not lose an already queued replacement.
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            startup.loop = CFRunLoopGetCurrent()
            startup.ready.signal()
            CFRunLoopRun()
            port.invalidate()
        }
        thread.name = "Tasto hotkeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        // Only wait for the loop itself, never for a callback or a tap operation.
        startup.ready.wait()
        loop = startup.loop
    }

    func perform(_ operation: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            autoreleasepool(invoking: operation)
        }
        CFRunLoopWakeUp(loop)
    }

    deinit {
        // Run after queued tap teardown, even if the last owner is going away.
        perform { CFRunLoopStop(CFRunLoopGetCurrent()) }
    }
}
