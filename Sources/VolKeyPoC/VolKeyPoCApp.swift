import SwiftUI
import AppKit

@MainActor
final class PoCCoordinator: ObservableObject {
    let logger: LogStore
    let hid: ClassicHIDTransport
    lazy var hotkeys: GlobalHotkeyMonitor = {
        GlobalHotkeyMonitor(logger: logger) { [weak self] cmd in
            self?.send(cmd)
        }
    }()

    init() {
        let logStore = LogStore()
        self.logger = logStore
        self.hid = ClassicHIDTransport(logger: logStore)
        logStore.log(.system, "VolKey PoC initialized (starting Classic BT HID once main RunLoop is active).")
        DispatchQueue.main.async { [weak self] in
            self?.hid.startService()
        }
    }

    func send(_ command: MediaCommand) {
        hid.send(command)
    }

    func shutdown() {
        hotkeys.stop()
        hid.stopService()
        logger.log(.system, "Clean shutdown complete.")
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: PoCCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            coordinator?.shutdown()
        }
    }
}

struct VolKeyPoCApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var coordinator = PoCCoordinator()

    var body: some Scene {
        WindowGroup("VolKey PoC", id: "main") {
            ContentView(
                coordinator: coordinator,
                hid: coordinator.hid,
                hotkeys: coordinator.hotkeys,
                logger: coordinator.logger
            )
            .onAppear {
                appDelegate.coordinator = coordinator
                _ = coordinator.hotkeys
            }
        }
        .windowResizability(.contentSize)

        MenuBarExtra("VolKey PoC", systemImage: "speaker.wave.2.fill") {
            Button("音量 +") { coordinator.send(.volumeUp) }
            Button("音量 -") { coordinator.send(.volumeDown) }
            Button("播放 / 暂停") { coordinator.send(.playPause) }
            Button("静音") { coordinator.send(.mute) }
            Divider()
            Button("打开窗口") {
                NSApp.activate(ignoringOtherApps: true)
                for win in NSApp.windows {
                    win.makeKeyAndOrderFront(nil)
                }
            }
            Button("退出") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
