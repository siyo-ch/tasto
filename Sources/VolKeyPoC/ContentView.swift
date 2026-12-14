import SwiftUI

struct ContentView: View {
    @ObservedObject var coordinator: PoCCoordinator
    @ObservedObject var hid: ClassicHIDTransport
    @ObservedObject var ams: BLEAMSTransport
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @ObservedObject var logger: LogStore

    @State private var showDebugDrawer = false

    private var isConnected: Bool {
        switch coordinator.activeRoute {
        case .classicHID: return hid.isReadyToSend
        case .bleAMS:     return ams.isReadyToSend
        case .auto:       return hid.isReadyToSend || ams.isReadyToSend
        }
    }

    private var statusText: String {
        if ams.isReadyToSend {
            return "已连接 \(ams.connectedPeerName ?? "iPhone")（BLE AMS）"
        }
        if hid.isReadyToSend {
            return "已连接 \(hid.connectedDeviceName ?? "iPhone")（蓝牙 HID）"
        }
        if coordinator.activeRoute == .bleAMS {
            return ams.isAdvertising ? "等待连接：在 iPhone / 手表蓝牙选 VolKey BLE" : "BLE 未启动"
        }
        if hid.isConnectingOutgoing { return "正在建立蓝牙 HID 连接…" }
        if !hid.isServicePublished { return "蓝牙服务未启动" }
        if hid.connectionFailed { return "未能连接，请在 iPhone 打开蓝牙设置后重试" }
        return primaryIPhone == nil ? "请在 iPhone 蓝牙设置中配对本 Mac" : "点击下方按钮连接已配对的 iPhone"
    }

    private var primaryIPhone: PairedClassicDevice? {
        hid.pairedDevices.first(where: { $0.name.localizedCaseInsensitiveContains("iphone") })
    }

    var body: some View {
        VStack(spacing: 16) {
            // 1. Minimal status header
            HStack(spacing: 10) {
                Circle()
                    .fill(isConnected ? Color.green : Color.orange)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isConnected ? "已连接" : "等待连接")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if let ms = ams.isReadyToSend ? ams.lastLatencyMs : hid.lastLatencyMs {
                    Text(String(format: "%.0f ms", ms))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.green.opacity(0.15)))
                        .foregroundStyle(.green)
                }
            }

            // 2. Simple 2-mode switch: HID vs BLE AMS
            Picker("模式", selection: $coordinator.simpleMode) {
                Text("蓝牙 HID（推荐）").tag(SimpleTransportMode.hid)
                Text("BLE AMS（含 Watch 实验）").tag(SimpleTransportMode.bleAMS)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // 3. One-click primary connect / disconnect action
            connectionActionRow

            // 4. Big, clean media controls
            HStack(spacing: 10) {
                bigControlButton(.volumeDown, label: "音量 -")
                bigControlButton(.volumeUp, label: "音量 +")
                bigControlButton(.playPause, label: "播放/暂停")
                bigControlButton(.mute, label: "静音")
            }

            // Live AMS Now Playing bar (only shown when AMS is connected)
            if ams.isReadyToSend {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                    Text("\(ams.mediaState.trackTitle) · \(ams.mediaState.trackArtist)")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    if let vol = ams.mediaState.volume {
                        Text(String(format: "%.0f%%", vol * 100))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            }

            Divider()

            // 5. Single toggle for global Option + Volume keys
            HStack {
                Toggle(isOn: Binding(
                    get: { hotkeys.isEnabled },
                    set: { newValue in
                        if newValue && !hotkeys.isAccessibilityTrusted {
                            hotkeys.requestAccessibilityPermission()
                        }
                        hotkeys.isEnabled = newValue
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("⌥ Option + 音量键 控制手机")
                            .font(.subheadline.weight(.medium))
                        Text(hotkeys.isAccessibilityTrusted
                             ? "正常音量键仍控 Mac，不抢打字焦点"
                             : "需在「隐私与安全性 → 辅助功能」勾选本应用")
                            .font(.caption)
                            .foregroundStyle(hotkeys.isAccessibilityTrusted ? Color.secondary : Color.orange)
                    }
                }
                .toggleStyle(.switch)

                if !hotkeys.isAccessibilityTrusted {
                    Button("去授权") {
                        hotkeys.requestAccessibilityPermission()
                        hotkeys.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
            }

            // 6. Collapsible debug & logs drawer (keeps default UI dead-simple)
            DisclosureGroup(isExpanded: $showDebugDrawer) {
                debugDrawerContent
                    .padding(.top, 8)
            } label: {
                HStack {
                    Text("调试选项与日志")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !logger.entries.isEmpty {
                        Button("复制日志") {
                            logger.copyAllToPasteboard()
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Primary Connection Button

    @ViewBuilder
    private var connectionActionRow: some View {
        if coordinator.simpleMode == .hid {
            HStack(spacing: 8) {
                if hid.isReadyToSend {
                    Button("断开连接") {
                        hid.disconnectChannels()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                } else if let phone = primaryIPhone {
                    Button(hid.isConnectingOutgoing ? "连接中…" : "连接 \(phone.name)") {
                        hid.connectToPairedDevice(address: phone.address)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(hid.isConnectingOutgoing)
                    .frame(maxWidth: .infinity)
                } else {
                    Button("打开 Mac 蓝牙设置（去 iPhone 点本 Mac 连接）") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if ams.isReadyToSend {
                        Button("断开 BLE") {
                            ams.disconnect()
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    } else {
                        Button(ams.isAdvertising ? "重新广播 BLE" : "开始 BLE 广播配对") {
                            ams.startAdvertising()
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)

                        Button("探测已连设备") {
                            ams.probeConnectedAMSPeers()
                        }
                        .buttonStyle(.bordered)

                        Button(ams.isScanning ? "停止扫描" : "扫描附近 BLE") {
                            ams.toggleScan()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let msg = ams.lastFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !ams.discoveredPeers.isEmpty && !ams.isAMSReady {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(ams.discoveredPeers.prefix(6)) { peer in
                                HStack {
                                    Text(peer.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Text("\(peer.rssi)dBm")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("直连试 AMS") {
                                        ams.connectToPeer(id: peer.identifier)
                                    }
                                    .controlSize(.mini)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                }

                Toggle("Apple Watch 模式（广播健康设备 0x180D）", isOn: $ams.enableWatchHeartRateExperiment)
                    .font(.caption)
                    .onChange(of: ams.enableWatchHeartRateExperiment) { _, _ in
                        if ams.isAdvertising {
                            ams.startAdvertising()
                        }
                    }
            }
        }
    }

    private func bigControlButton(_ cmd: MediaCommand, label: String) -> some View {
        Button {
            coordinator.send(cmd)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: cmd.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.bordered)
    }

    // MARK: - Collapsed Debug Drawer

    private var debugDrawerContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if coordinator.simpleMode == .hid {
                HStack {
                    Text("HID 配置:")
                        .font(.caption)
                    Picker("", selection: $hid.profileMode) {
                        ForEach(HIDProfileMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: hid.profileMode) { _, _ in
                        hid.startService()
                    }
                }

                HStack(spacing: 8) {
                    Button("上一曲") { coordinator.send(.previousTrack) }
                    Button("下一曲") { coordinator.send(.nextTrack) }
                    Button("键盘切换(Eject)") { coordinator.send(.ejectKeyboardToggle) }
                    Spacer()
                    Button("刷新设备") { hid.refreshPairedDevices() }
                }
                .controlSize(.small)

                if !hid.pairedDevices.isEmpty {
                    Menu("选择其他已配对设备连接…") {
                        ForEach(hid.pairedDevices) { dev in
                            Button("\(dev.name) [\(dev.address)]") {
                                hid.connectToPairedDevice(address: dev.address)
                            }
                        }
                    }
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Button(ams.isScanning ? "停止扫描" : "扫描附近 BLE") {
                        ams.toggleScan()
                    }
                    if ams.isAMSReady {
                        Button("刷新音量/曲目") { ams.refreshAMSState() }
                    }
                    Spacer()
                }
                .controlSize(.small)

                if !ams.discoveredPeers.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(ams.discoveredPeers.prefix(8)) { peer in
                                HStack {
                                    Text(peer.name).font(.caption)
                                    Text("\(peer.rssi)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("连接") { ams.connectToPeer(id: peer.identifier) }
                                        .controlSize(.mini)
                                }
                            }
                        }
                    }
                    .frame(height: 80)
                }
            }

            HStack {
                Text("快捷键修饰键:")
                    .font(.caption)
                Picker("", selection: $hotkeys.modifier) {
                    ForEach(HotkeyModifier.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            // Compact scrollable log box
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("日志 (\(logger.entries.count))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空") { logger.clear() }
                        .controlSize(.mini)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(logger.entries) { entry in
                                Text(entry.formattedLine)
                                    .font(.system(size: 10, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(entry.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .onChange(of: logger.entries.count) { _, _ in
                        if let last = logger.entries.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }
}
