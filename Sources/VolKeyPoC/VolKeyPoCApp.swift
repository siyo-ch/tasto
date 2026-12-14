import SwiftUI
import AppKit

enum SimpleTransportMode: String, CaseIterable, Identifiable {
    case hid
    case bleAMS
    var id: String { rawValue }
}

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

    @Published var activeRoute: ActiveTransportRoute = .classicHID
    @Published var simpleMode: SimpleTransportMode = .hid {
        didSet {
            switch simpleMode {
            case .hid:
                activeRoute = .classicHID
                ams.stopAdvertising()
                if !hid.isServicePublished {
                    hid.startService()
                }
            case .bleAMS:
                activeRoute = .bleAMS
                hid.stopService()
                ams.startAdvertising()
                ams.probeConnectedAMSPeers()
            }
        }
    }

    init() {
        let logStore = LogStore()
        self.logger = logStore
        self.hid = ClassicHIDTransport(logger: logStore)
        self.ams = BLEAMSTransport(logger: logStore)
        logStore.log(.system, "VolKey PoC started (auto-starting Classic HID Pure Consumer 0x0C).")
        // Auto-start Classic HID SDP immediately so the user doesn't have to click extra setup buttons
        self.hid.startService()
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
                logger.log(.system, "Not connected yet for '\(command.rawValue)'.")
            }
        }
    }

    func shutdown() {
        hotkeys.stop()
        hid.stopService()
        ams.stopAdvertising()
        ams.disconnect()
        logger.log(.system, "Clean shutdown complete.")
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
        WindowGroup("VolKey PoC", id: "main") {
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
                coordinator.shutdown()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
