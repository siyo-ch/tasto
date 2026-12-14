import SwiftUI

struct ContentView: View {
    @ObservedObject var coordinator: PoCCoordinator
    @ObservedObject var hid: ClassicHIDTransport
    @ObservedObject var ams: BLEAMSTransport
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @ObservedObject var logger: LogStore

    @State private var selectedTab: Int = 0

    var body: some View {
        VStack(spacing: 12) {
            statusHeader
            quickControlPanel
            hotkeyPanel
            transportTabsPanel
            logPanel
        }
        .padding(14)
        .frame(minWidth: 760, minHeight: 720)
    }

    // MARK: - Header Status Badges

    private var statusHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("VolKey Phase 0 — Bluetooth PoC")
                    .font(.headline)
                Text("Host: \(hid.hostName) (\(hid.hostAddress)) • macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            StatusPill(
                title: "HID",
                detail: hid.isReadyToSend ? (hid.connectedDeviceName ?? "Ready") : (hid.isServicePublished ? "SDP On" : "Off"),
                color: hid.isReadyToSend ? .green : (hid.isServicePublished ? .orange : .gray)
            )
            StatusPill(
                title: "AMS",
                detail: ams.isReadyToSend ? (ams.connectedPeerName ?? "Ready") : (ams.isAdvertising ? "Adv" : "Idle"),
                color: ams.isReadyToSend ? .green : (ams.isAdvertising ? .blue : .gray)
            )
            StatusPill(
                title: "Keys",
                detail: hotkeys.isTapRunning ? hotkeys.modifier.rawValue : "Off",
                color: hotkeys.isTapRunning ? .purple : .gray
            )
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Quick Remote Command Buttons

    private var quickControlPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Remote Controls")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Picker("Route", selection: $coordinator.activeRoute) {
                    ForEach(ActiveTransportRoute.allCases) { route in
                        Text(route.rawValue).tag(route)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
            }

            HStack(spacing: 8) {
                ForEach(MediaCommand.allCases) { cmd in
                    Button {
                        coordinator.send(cmd)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: cmd.symbolName)
                                .font(.system(size: 14, weight: .semibold))
                            Text(shortButtonLabel(cmd))
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(buttonTint(cmd))
                }
            }

            HStack(spacing: 16) {
                if let ms = hid.lastLatencyMs {
                    Label(String(format: "HID Write: %.1f ms", ms), systemImage: "bolt.horizontal.fill")
                        .font(.caption)
                        .foregroundStyle(ms < 150 ? .green : .orange)
                }
                if let ms = ams.lastLatencyMs {
                    Label(String(format: "AMS ACK: %.1f ms", ms), systemImage: "antenna.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(ms < 150 ? .green : .orange)
                }
                if ams.isReadyToSend {
                    HStack(spacing: 6) {
                        Image(systemName: "music.note")
                        Text("\(ams.mediaState.playerName) [\(ams.mediaState.playbackState)]: \(ams.mediaState.trackTitle) — \(ams.mediaState.trackArtist)")
                            .lineLimit(1)
                        if let vol = ams.mediaState.volume {
                            Text(String(format: "• Vol %.0f%%", vol * 100))
                                .fontWeight(.semibold)
                                .foregroundStyle(.blue)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Global Hotkey CGEventTap Panel

    private var hotkeyPanel: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $hotkeys.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Global Hotkey Intercept (CGEventTap)")
                        .font(.subheadline.weight(.semibold))
                    Text("Hold modifier + Mac Volume/Media keys (swallows Sound Settings popup; normal Mac typing & volume stay untouched).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Spacer()

            Picker("Modifier", selection: $hotkeys.modifier) {
                ForEach(HotkeyModifier.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .labelsHidden()
            .frame(width: 170)

            if !hotkeys.isAccessibilityTrusted {
                Button("Grant Accessibility") {
                    hotkeys.requestAccessibilityPermission()
                }
                .buttonStyle(.bordered)
                Button("Settings") {
                    hotkeys.openAccessibilitySettings()
                }
                .buttonStyle(.bordered)
            } else {
                Label("AX Trusted", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Transport Tabs (A: Classic HID, B: BLE AMS)

    private var transportTabsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Transport", selection: $selectedTab) {
                Text("Transport A: Classic BT HID (iPhone / iPad)").tag(0)
                Text("Transport B: BLE AMS (iPhone + Watch Exp)").tag(1)
            }
            .pickerStyle(.segmented)

            if selectedTab == 0 {
                classicHIDTab
            } else {
                bleAMSTab
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var classicHIDTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("HID Profile", selection: $hid.profileMode) {
                    ForEach(HIDProfileMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .frame(maxWidth: 360)

                Button(hid.isServicePublished ? "Restart HID SDP" : "Start HID SDP") {
                    hid.startService()
                }
                .buttonStyle(.borderedProminent)

                if hid.isServicePublished {
                    Button("Stop HID SDP") {
                        hid.stopService()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if hid.isControlChannelOpen || hid.isInterruptChannelOpen {
                    Button("Disconnect L2CAP") {
                        hid.disconnectChannels()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Text(hid.profileMode.shortHint)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                Label("SDP: \(hid.isServicePublished ? String(format: "0x%08X (PSM 0x%04X)", hid.serviceHandle, hid.publishedPSM) : "Stopped")", systemImage: "dot.radiowaves.left.and.right")
                Label("Ctrl 0x11: \(hid.isControlChannelOpen ? "OPEN" : "closed")", systemImage: hid.isControlChannelOpen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(hid.isControlChannelOpen ? .green : .secondary)
                Label("Intr 0x13: \(hid.isInterruptChannelOpen ? "OPEN" : "closed")", systemImage: hid.isInterruptChannelOpen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(hid.isInterruptChannelOpen ? .green : .secondary)
                Spacer()
                Button("Refresh Paired") {
                    hid.refreshPairedDevices()
                }
                .controlSize(.small)
            }
            .font(.caption)

            // Paired devices list for outgoing HID reconnect
            VStack(alignment: .leading, spacing: 4) {
                Text("Paired Classic Bluetooth Devices (click Connect to test outgoing L2CAP 0x11/0x13, or connect from iPhone Settings -> Bluetooth):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(hid.pairedDevices) { dev in
                            HStack {
                                Image(systemName: dev.isConnected ? "link.circle.fill" : "circle.dashed")
                                    .foregroundStyle(dev.isConnected ? .green : .secondary)
                                Text(dev.name)
                                    .font(.callout)
                                Text("[\(dev.address)]")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Connect HID") {
                                    hid.connectToPairedDevice(address: dev.address)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                        }
                    }
                }
                .frame(height: 110)
            }
        }
    }

    private var bleAMSTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(ams.isAdvertising ? "Stop BLE Advertising" : "Start BLE Advertising") {
                    if ams.isAdvertising {
                        ams.stopAdvertising()
                    } else {
                        ams.startAdvertising()
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("Probe Connected AMS") {
                    ams.probeConnectedAMSPeers()
                }
                .buttonStyle(.bordered)

                Button(ams.isScanning ? "Stop BLE Scan" : "Scan Nearby BLE") {
                    ams.toggleScan()
                }
                .buttonStyle(.bordered)

                if ams.isAMSReady {
                    Button("Refresh Track/Vol") {
                        ams.refreshAMSState()
                    }
                    .buttonStyle(.bordered)
                }

                if ams.connectedPeerID != nil {
                    Button("Disconnect") {
                        ams.disconnect()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()
            }

            Toggle(isOn: $ams.enableWatchHeartRateExperiment) {
                Text("Apple Watch Experimental Mode: Advertise Heart Rate (0x180D) so Watch Settings -> Bluetooth -> Health Devices can discover & test AMS")
                    .font(.caption)
            }
            .onChange(of: ams.enableWatchHeartRateExperiment) { _, _ in
                if ams.isAdvertising {
                    ams.startAdvertising()
                }
            }

            HStack(spacing: 16) {
                Text("Central: \(ams.centralStateText)")
                Text("Peripheral: \(ams.peripheralStateText)")
                Text("BT Auth: \(ams.authorizationText)")
                Text("AMS Ready: \(ams.isAMSReady ? "YES" : "No")")
                    .foregroundStyle(ams.isAMSReady ? .green : .secondary)
                Spacer()
            }
            .font(.caption)

            if !ams.mediaState.supportedCommands.isEmpty {
                Text("AMS Supported Commands: \(ams.mediaState.supportedCommands.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Discovered Nearby BLE Peers (click Connect to inspect GATT services & AMS):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        if ams.discoveredPeers.isEmpty {
                            Text("No scanned peers yet. Click 'Start BLE Advertising' (then pair from iPhone/Watch) or click 'Scan Nearby BLE'.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                        } else {
                            ForEach(ams.discoveredPeers) { peer in
                                HStack {
                                    Text(peer.name)
                                        .font(.callout)
                                    Text("RSSI \(peer.rssi)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    if !peer.advertisedServices.isEmpty {
                                        Text(peer.advertisedServices.joined(separator: ","))
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("Connect") {
                                        ams.connectToPeer(id: peer.identifier)
                                    }
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                            }
                        }
                    }
                }
                .frame(height: 110)
            }
        }
    }

    // MARK: - Connection & Protocol Log

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Live Protocol & Connection Log (\(logger.entries.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Copy Logs") {
                    logger.copyAllToPasteboard()
                }
                .controlSize(.small)
                Button("Clear") {
                    logger.clear()
                }
                .controlSize(.small)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(logger.entries) { entry in
                            Text(entry.formattedLine)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(logColor(entry.category))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(entry.id)
                        }
                    }
                    .padding(8)
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .onChange(of: logger.entries.count) { _, _ in
                    if let last = logger.entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Formatting Helpers

    private func shortButtonLabel(_ cmd: MediaCommand) -> String {
        switch cmd {
        case .volumeUp:            return "Vol +"
        case .volumeDown:          return "Vol -"
        case .mute:                return "Mute"
        case .playPause:           return "Play/Pause"
        case .nextTrack:           return "Next"
        case .previousTrack:       return "Prev"
        case .stop:                return "Stop"
        case .ejectKeyboardToggle: return "Eject/KB"
        }
    }

    private func buttonTint(_ cmd: MediaCommand) -> Color {
        switch cmd {
        case .volumeUp, .volumeDown: return .accentColor
        case .playPause:             return .indigo
        case .mute:                  return .orange
        case .ejectKeyboardToggle:   return .gray
        default:                     return .secondary
        }
    }

    private func logColor(_ cat: LogCategory) -> Color {
        switch cat {
        case .system: return .primary
        case .hid:    return .blue
        case .ams:    return .teal
        case .hotkey: return .purple
        }
    }
}

private struct StatusPill: View {
    let title: String
    let detail: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(title): \(detail)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
    }
}
