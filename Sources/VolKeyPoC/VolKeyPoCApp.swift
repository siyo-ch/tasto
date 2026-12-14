import SwiftUI
import AppKit

@MainActor
final class PoCCoordinator: ObservableObject {
    let logger: LogStore
    let hid: ClassicHIDTransport
    let ams: BLEAMSTransport
    lazy var hotkeys: GlobalHotkeyMonitor = {
        GlobalHotkeyMonitor(logger: logger) { [weak self] cmd in
            self?.send(cmd)
        }
    }()

    @Published var activeRoute: ActiveTransportRoute = .auto

    init() {
        let logStore = LogStore()
        self.logger = logStore
        self.hid = ClassicHIDTransport(logger: logStore)
        self.ams = BLEAMSTransport(logger: logStore)
        logStore.log(.system, "VolKey Phase 0 PoC initialized (unsandboxed local build).")
        logStore.log(.system, "Recommended order: 1) Start HID SDP (Pure Consumer 0x0C) -> pair iPhone; 2) Or try BLE AMS Advertising -> pair iPhone/Watch.")
    }

    func send(_ command: MediaCommand) {
        switch activeRoute {
        case .classicHID:
            hid.send(command)
        case .bleAMS:
            ams.send(command)
        case .auto:
            if ams.isReadyToSend && command.amsCommandID != nil {
                ams.send(command)
            } else if hid.isReadyToSend {
                hid.send(command)
            } else if ams.isReadyToSend {
                ams.send(command)
            } else {
                logger.log(.system, "No transport connected yet for '\(command.rawValue)'. Connect via Classic BT HID (Tab A) or BLE AMS (Tab B) first.")
            }
        }
    }

    func shutdown() {
        hotkeys.stop()
        hid.stopService()
        ams.stopAdvertising()
        ams.disconnect()
        logger.log(.system, "Clean shutdown complete (SDP record removed, L2CAP/BLE closed, CGEventTap stopped).")
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: PoCCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            coordinator?.shutdown()
        }
    }
}

@main
struct VolKeyPoCApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var coordinator = PoCCoordinator()

    var body: some Scene {
        WindowGroup("VolKey Phase 0 PoC", id: "main") {
            ContentView(
                coordinator: coordinator,
                hid: coordinator.hid,
                ams: coordinator.ams,
                hotkeys: coordinator.hotkeys,
                logger: coordinator.logger
            )
            .onAppear {
                appDelegate.coordinator = coordinator
                _ = coordinator.hotkeys
            }
        }
        .defaultSize(width: 820, height: 760)

        MenuBarExtra("VolKey PoC", systemImage: "speaker.wave.2.fill") {
            Button("Volume Up") { coordinator.send(.volumeUp) }
            Button("Volume Down") { coordinator.send(.volumeDown) }
            Button("Play / Pause") { coordinator.send(.playPause) }
            Button("Mute (HID)") { coordinator.send(.mute) }
            Divider()
            Button(coordinator.hid.isServicePublished ? "Stop HID SDP" : "Start HID SDP") {
                if coordinator.hid.isServicePublished {
                    coordinator.hid.stopService()
                } else {
                    coordinator.hid.startService()
                }
            }
            Button(coordinator.hotkeys.isTapRunning ? "Stop Hotkeys" : "Start Hotkeys") {
                coordinator.hotkeys.isEnabled.toggle()
            }
            Divider()
            Button("Show PoC Window") {
                NSApp.activate(ignoringOtherApps: true)
                for win in NSApp.windows {
                    win.makeKeyAndOrderFront(nil)
                }
            }
            Button("Quit VolKey PoC") {
                coordinator.shutdown()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
