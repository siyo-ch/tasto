import SwiftUI
import AppKit

enum RemoteSurface {
    case window
    case popover
}

private enum InspectorTab: Hashable {
    case settings
    case logs
}

struct RemoteDeckView: View {
    let surface: RemoteSurface
    @ObservedObject var coordinator: TastoCoordinator
    @ObservedObject var hid: ClassicHIDTransport
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @ObservedObject var logger: LogStore
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @ObservedObject var updater: UpdateChecker

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.openWindow) private var openWindow

    @State private var showInspector = false
    @State private var showPairingGuide = false
    @State private var inspectorTab: InspectorTab = .settings
    @State private var highlightedCommand: MediaCommand?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var copiedLogsRecently = false
    @State private var keyboardSentRecently = false
    @State private var refreshedRecently = false
    @State private var bluetoothOpenedRecently = false
    @State private var awaitingManualRefresh = false
    @State private var chipFeedbackResetTask: Task<Void, Never>?

    private var isConnected: Bool {
        hid.isReadyToSend
    }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let l10n = L10n(locale: locale)
        let stateAnim = reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange

        VStack(spacing: TastoLayout.sectionGap) {
            headerBar(palette: palette, l10n: l10n)

            VStack(spacing: TastoLayout.sectionGap) {
                if updater.shouldShowBanner, let newVersion = updater.availableVersion {
                    updateBannerCard(
                        version: newVersion,
                        notes: updater.availableNotes,
                        palette: palette,
                        l10n: l10n
                    )
                }

                deviceStageCard(palette: palette, l10n: l10n)
                remoteDeckTray(palette: palette, l10n: l10n)
                hotkeyDockCard(palette: palette, l10n: l10n)

                if showInspector {
                    inspectorPanel(palette: palette, l10n: l10n)
                }
            }
            .padding(.horizontal, TastoLayout.outerPadding)
            .padding(.bottom, TastoLayout.outerPadding)
        }
        .frame(width: TastoLayout.windowWidth, alignment: .top)
        .padding(.top, surface == .window ? -26 : 0)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if surface == .popover {
                GeometryReader { proxy in
                    PopoverWindowSizer(targetSize: proxy.size)
                }
                .allowsHitTesting(false)
            } else {
                MainWindowConfigurator()
                    .allowsHitTesting(false)
            }
        }
        .background {
            if reduceTransparency {
                palette.windowTint.ignoresSafeArea()
            } else if surface == .window {
                ZStack {
                    VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                    palette.windowTint
                }
                .allowsHitTesting(false)
                .ignoresSafeArea()
            } else {
                ZStack {
                    VisualEffectBackdrop(material: .popover, blendingMode: .behindWindow)
                    palette.windowTint
                }
                .allowsHitTesting(false)
                .ignoresSafeArea()
            }
        }
        .onAppear {
            hotkeys.refreshAccessibilityStatus()
            if hotkeys.isAccessibilityTrusted && hotkeys.isEnabled && !hotkeys.isTapRunning {
                hotkeys.start()
            }
            hid.refreshPairedDevices()
            launchAtLogin.refresh()
        }
        .onChange(of: coordinator.lastFeedback?.id) { _, _ in
            guard let feedback = coordinator.lastFeedback else { return }
            triggerCommandHighlight(feedback.command)
        }
        .onChange(of: hid.isRefreshingDevices) { wasRefreshing, isRefreshing in
            if wasRefreshing && !isRefreshing && awaitingManualRefresh {
                awaitingManualRefresh = false
                if showInspector {
                    flashChipFeedback(.refresh, duration: 1.1)
                }
            }
        }
        .onChange(of: hid.connectedCount) { oldCount, newCount in
            if newCount > oldCount {
                showPairingGuide = false
                if !coordinator.hasCompletedOnboarding {
                    coordinator.hasCompletedOnboarding = true
                }
            }
        }
        .onDisappear {
            highlightResetTask?.cancel()
            chipFeedbackResetTask?.cancel()
        }
        .animation(stateAnim, value: isConnected)
        .animation(stateAnim, value: hid.connectedCount)
        .animation(stateAnim, value: hid.isAnyConnecting)
        .animation(stateAnim, value: coordinator.broadcastToAllConnected)
        .animation(stateAnim, value: coordinator.selectedTargetAddress)
    }

    // MARK: - 1. Native Liquid Glass Toolbar Header

    private func headerBar(palette: TastoPalette, l10n: L10n) -> some View {
        ZStack {
            if surface == .window {
                brandLockup(palette: palette)
            }

            HStack(spacing: 6) {
                if surface == .popover {
                    brandLockup(palette: palette)
                }

                Spacer(minLength: 8)

                TastoGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        if isConnected, let ms = hid.lastLatencyMs {
                            latencyPill(ms: ms, palette: palette, l10n: l10n)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .scale(scale: 0.95))
                                )
                        }

                        GlassIconButton(
                            "slider.horizontal.3",
                            isActive: showInspector,
                            help: showInspector ? l10n.hideInspectorHelp : l10n.showInspectorHelp
                        ) {
                            showInspector.toggle()
                        }

                        if surface == .popover {
                            GlassIconButton(
                                "macwindow",
                                help: l10n.openWindowHelp
                            ) {
                                NSApp.activate(ignoringOtherApps: true)
                                openWindow(id: "main")
                            }

                            GlassIconButton(
                                "power",
                                help: l10n.quitAppHelp
                            ) {
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, TastoLayout.outerPadding)
        }
        .frame(height: 44)
        .padding(.top, surface == .window ? 0 : 4)
    }

    private func brandLockup(palette: TastoPalette) -> some View {
        HStack(spacing: 7) {
            TastoMark(isConnected: isConnected)
            Text("Tasto")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// Single-line native Liquid Glass latency capsule (never wraps in popover or window).
    private func latencyPill(ms: Double, palette: TastoPalette, l10n: L10n) -> some View {
        Text(l10n.latencyBadge(ms))
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(palette.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .tastoLiquidGlass(
                in: Capsule(style: .continuous),
                reduceTransparency: reduceTransparency,
                fallbackColor: palette.fallbackGlassFill
            )
    }

    // MARK: - 2. Device List Card (Apple Find My Layout + Native Liquid Glass Controls)

    private func deviceStageCard(palette: TastoPalette, l10n: L10n) -> some View {
        let devices = coordinator.visibleStageDevices
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)

        return VStack(spacing: 4) {
            // Find My section title — no leading green dot
            HStack(spacing: 8) {
                Text(
                    l10n.stageHeaderTitle(
                        connectedCount: hid.connectedCount,
                        isBroadcastActive: coordinator.isBroadcastActive,
                        isAnyConnecting: hid.isAnyConnecting,
                        hasCheckedBluetooth: hid.hasCheckedBluetooth,
                        bluetoothPoweredOn: hid.bluetoothPoweredOn
                    )
                )
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.1)
                .foregroundStyle(palette.textSecondary)
                .monospacedDigit()
                .lineLimit(1)

                Spacer(minLength: 4)

                TastoGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        if hid.connectedCount >= 2 {
                            Button {
                                coordinator.broadcastToAllConnected.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(l10n.syncAllLabel)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(coordinator.isBroadcastActive ? palette.accent : palette.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .contentShape(Capsule(style: .continuous))
                                .tastoLiquidGlass(
                                    in: Capsule(style: .continuous),
                                    tint: coordinator.isBroadcastActive ? palette.accentTint.opacity(0.20) : nil,
                                    interactive: true,
                                    reduceTransparency: reduceTransparency,
                                    fallbackColor: coordinator.isBroadcastActive ? palette.accentSoftFill : palette.fallbackGlassFill
                                )
                            }
                            .buttonStyle(.plain)
                            .help(l10n.syncAllHelp)
                        }

                        addDeviceMenu(devices: devices, palette: palette, l10n: l10n)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            if devices.isEmpty {
                VStack(spacing: 8) {
                    emptyDeviceRow(palette: palette, l10n: l10n)
                    if hid.hasCheckedBluetooth && hid.bluetoothPoweredOn {
                        pairingGuideCard(palette: palette, l10n: l10n, dismissible: false)
                    }
                }
                .padding(.horizontal, TastoLayout.trayPadding)
                .padding(.bottom, TastoLayout.trayPadding)
            } else {
                let hasFailed = devices.contains { hid.state(for: $0.id).isFailed }

                VStack(spacing: 8) {
                    TastoGlassGroup(spacing: 6) {
                        VStack(spacing: 0) {
                            ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                                let snap = hid.snapshot(for: device.id)
                                let state = snap?.state ?? .disconnected
                                let isTargeted = coordinator.effectiveTargetAddresses.contains(device.id)

                                FindMyDeviceRow(
                                    device: device,
                                    state: state,
                                    latencyMs: snap?.lastLatencyMs,
                                    isTargeted: isTargeted,
                                    isBroadcast: coordinator.isBroadcastActive,
                                    showTargetBadge: hid.connectedCount >= 2 && state.isConnected,
                                    palette: palette,
                                    l10n: l10n,
                                    reduceMotion: reduceMotion,
                                    reduceTransparency: reduceTransparency,
                                    onSelectRow: {
                                        if state.isConnected {
                                            coordinator.selectConnectedTarget(device)
                                        } else if !state.isConnecting {
                                            coordinator.connect(device: device)
                                        }
                                    },
                                    onConnect: { coordinator.connect(device: device) },
                                    onDisconnect: { coordinator.disconnect(device: device) }
                                )

                                // Apple Find My inset hairline separator aligned strictly with text column
                                if index < devices.count - 1 {
                                    Rectangle()
                                        .fill(palette.divider)
                                        .frame(height: 0.5)
                                        .padding(.leading, 44)
                                        .padding(.trailing, 6)
                                }
                            }
                        }
                    }

                    if showPairingGuide || (!coordinator.hasCompletedOnboarding && !hid.isReadyToSend) {
                        pairingGuideCard(palette: palette, l10n: l10n, dismissible: true)
                    } else if hasFailed {
                        failedPairingHintRow(palette: palette, l10n: l10n)
                    }
                }
                .padding(.horizontal, TastoLayout.trayPadding)
                .padding(.bottom, TastoLayout.trayPadding)
            }
        }
        .background(shape.fill(palette.sectionFill))
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    private func addDeviceMenu(
        devices: [PairedClassicDevice],
        palette: TastoPalette,
        l10n: L10n
    ) -> some View {
        NativePopupMenuButton(
            entries: {
                var items: [NativeMenuEntry] = []

                if !coordinator.otherPairedDevices.isEmpty {
                    items.append(.sectionHeader(l10n.menuOtherPairedSection))
                    for dev in coordinator.otherPairedDevices {
                        items.append(.item(title: dev.name, symbolName: dev.symbolName) {
                            coordinator.connect(device: dev)
                        })
                    }
                    items.append(.separator)
                }

                var hasBatchActions = false
                if devices.count >= 2 && hid.connectedCount < devices.count {
                    items.append(.item(title: l10n.menuConnectAll, symbolName: "link") {
                        coordinator.connectAllVisibleDevices()
                    })
                    hasBatchActions = true
                }
                if hid.connectedCount >= 2 {
                    items.append(.item(title: l10n.menuDisconnectAll, symbolName: "xmark.circle") {
                        hid.disconnectAll()
                    })
                    hasBatchActions = true
                }
                if hasBatchActions {
                    items.append(.separator)
                }

                items.append(.item(title: l10n.menuPairNewDevice, symbolName: "plus.circle") {
                    showPairingGuide = true
                })
                items.append(.item(title: l10n.menuRefreshDevices, symbolName: "arrow.clockwise") {
                    hid.refreshPairedDevices(logResult: true, force: true)
                })
                items.append(.item(title: l10n.menuOpenBluetoothSettings, symbolName: "gear") {
                    coordinator.openBluetoothSettings()
                })
                return items
            },
            helpText: l10n.addDeviceHelp,
            accessibilityLabelText: l10n.addDeviceHelp
        ) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .tastoLiquidGlass(
                    in: Circle(),
                    interactive: true,
                    reduceTransparency: reduceTransparency,
                    fallbackColor: palette.fallbackGlassFill
                )
        }
    }

    private func emptyDeviceRow(palette: TastoPalette, l10n: L10n) -> some View {
        HStack(spacing: 12) {
            DeviceGlyph(
                symbolName: "iphone",
                isConnected: false,
                isConnecting: !hid.hasCheckedBluetooth,
                isTargeted: false,
                palette: palette,
                reduceMotion: reduceMotion
            )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(hid.hasCheckedBluetooth ? l10n.emptyNoDevicesTitle : l10n.emptyWaitingBluetoothTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(
                    hid.hasCheckedBluetooth
                        ? (hid.bluetoothPoweredOn ? l10n.emptyPairHint : l10n.emptyBluetoothOffHint)
                        : l10n.emptyRequestingPermission
                )
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hid.hasCheckedBluetooth {
                if !hid.bluetoothPoweredOn {
                    Button {
                        coordinator.openBluetoothSettings()
                    } label: {
                        Text(l10n.actionPair)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 13)
                            .frame(height: 28)
                            .contentShape(Capsule(style: .continuous))
                            .tastoLiquidGlass(
                                in: Capsule(style: .continuous),
                                tint: palette.accentTint.opacity(0.20),
                                interactive: true,
                                reduceTransparency: reduceTransparency,
                                fallbackColor: palette.accentSoftFill
                            )
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
    }

    private func pairingGuideCard(
        palette: TastoPalette,
        l10n: L10n,
        dismissible: Bool
    ) -> some View {
        let hostDisplayName = (hid.hostName.isEmpty || hid.hostName == "—")
            ? l10n.pairingDefaultHostName
            : hid.hostName
        let innerShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.accent)

                Text(l10n.pairingGuideTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                Spacer(minLength: 4)

                if dismissible {
                    Button {
                        showPairingGuide = false
                        if !coordinator.hasCompletedOnboarding {
                            coordinator.hasCompletedOnboarding = true
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                pairingStepRow(number: "1", text: l10n.pairingGuideStep1, palette: palette)

                VStack(alignment: .leading, spacing: 3) {
                    pairingStepRow(number: "2", text: l10n.pairingGuideStep2(hostName: hostDisplayName), palette: palette)
                    Text(l10n.pairingGuideAndroidNote)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 22)
                }

                pairingStepRow(number: "3", text: l10n.pairingGuideStep3, palette: palette)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.textTertiary)
                    .padding(.top, 1.5)

                Text(l10n.pairingGuideRepairNote(hostName: hostDisplayName))
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TastoGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        coordinator.openBluetoothSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text(l10n.pairingGuideOpenSettings)
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .contentShape(Capsule(style: .continuous))
                        .tastoLiquidGlass(
                            in: Capsule(style: .continuous),
                            tint: palette.accentTint.opacity(0.20),
                            interactive: true,
                            reduceTransparency: reduceTransparency,
                            fallbackColor: palette.accentSoftFill
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        hid.refreshPairedDevices(logResult: true, force: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(hid.isRefreshingDevices ? 360 : 0))
                                .animation(
                                    hid.isRefreshingDevices && !reduceMotion
                                        ? .linear(duration: 0.7).repeatForever(autoreverses: false)
                                        : .default,
                                    value: hid.isRefreshingDevices
                                )
                            Text(l10n.pairingGuideRefresh)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .contentShape(Capsule(style: .continuous))
                        .tastoLiquidGlass(
                            in: Capsule(style: .continuous),
                            interactive: !hid.isRefreshingDevices,
                            reduceTransparency: reduceTransparency,
                            fallbackColor: palette.fallbackGlassFill
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(hid.isRefreshingDevices)
                }
            }
        }
        .padding(10)
        .background(innerShape.fill(palette.recessedTray))
        .overlay(innerShape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    private func pairingStepRow(number: String, text: String, palette: TastoPalette) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(number)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.accent)
                .frame(width: 16, height: 16)
                .background(Circle().fill(palette.accentSoftFill))

            Text(text)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func failedPairingHintRow(palette: TastoPalette, l10n: L10n) -> some View {
        let innerShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)

        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.caution)

            Text(l10n.pairingFailedHint)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                showPairingGuide = true
            } label: {
                Text(l10n.pairingFailedAction)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .contentShape(Capsule(style: .continuous))
                    .tastoLiquidGlass(
                        in: Capsule(style: .continuous),
                        interactive: true,
                        reduceTransparency: reduceTransparency,
                        fallbackColor: palette.fallbackGlassFill
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(innerShape.fill(palette.recessedTray))
        .overlay(innerShape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    // MARK: - 3. Native Liquid Glass Remote Control Deck (Concentric 12pt Keys in 20pt Tray)

    private func remoteDeckTray(palette: TastoPalette, l10n: L10n) -> some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)

        return VStack(spacing: 8) {
            // Stable target device title (never changes when adjusting volume)
            HStack(spacing: 8) {
                Text(isConnected ? coordinator.activeControlLabel : l10n.remoteStandby)
                    .font(.system(size: isConnected ? 12.5 : 10.5, weight: .semibold))
                    .tracking(isConnected ? -0.1 : 0.7)
                    .foregroundStyle(isConnected ? palette.textPrimary : palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(isConnected ? coordinator.activeControlLabel : l10n.remoteStandby)

                Spacer(minLength: 8)

                AcousticPulseStrip(
                    isConnected: isConnected,
                    feedback: coordinator.lastFeedback
                )
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            TastoGlassGroup(spacing: 8) {
                VStack(spacing: 8) {
                    // Row 1: Volume Down | Mute | Volume Up
                    HStack(spacing: 8) {
                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.volumeDown.symbolName,
                            label: l10n.commandLabel(.volumeDown),
                            accessibilityTitle: l10n.commandHUDTitle(.volumeDown),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .volumeDown,
                            highlightTint: palette.volumeDown,
                            repeatOnHold: true
                        ) {
                            coordinator.send(.volumeDown, source: .ui)
                        }

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.mute.symbolName,
                            label: l10n.commandLabel(.mute),
                            accessibilityTitle: l10n.commandHUDTitle(.mute),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .mute,
                            highlightTint: palette.destructive
                        ) {
                            coordinator.send(.mute, source: .ui)
                        }
                        .frame(width: 80)

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.volumeUp.symbolName,
                            label: l10n.commandLabel(.volumeUp),
                            accessibilityTitle: l10n.commandHUDTitle(.volumeUp),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .volumeUp,
                            repeatOnHold: true
                        ) {
                            coordinator.send(.volumeUp, source: .ui)
                        }
                    }
                    .frame(height: 56)

                    // Row 2: Previous | Play / Pause | Next
                    HStack(spacing: 8) {
                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.previousTrack.symbolName,
                            accessibilityTitle: l10n.commandHUDTitle(.previousTrack),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .previousTrack
                        ) {
                            coordinator.send(.previousTrack, source: .ui)
                        }
                        .frame(width: 80)

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.playPause.symbolName,
                            accessibilityTitle: l10n.commandHUDTitle(.playPause),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .playPause,
                            isEmphasized: true
                        ) {
                            coordinator.send(.playPause, source: .ui)
                        }

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.nextTrack.symbolName,
                            accessibilityTitle: l10n.commandHUDTitle(.nextTrack),
                            isEnabled: isConnected,
                            isHighlighted: highlightedCommand == .nextTrack
                        ) {
                            coordinator.send(.nextTrack, source: .ui)
                        }
                        .frame(width: 80)
                    }
                    .frame(height: 44)
                }
            }
        }
        .padding(TastoLayout.trayPadding)
        .background(shape.fill(palette.recessedTray))
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    // MARK: - 4. Global Shortcut Bar (Native Liquid Glass Keycaps & Switch)

    private func hotkeyDockCard(palette: TastoPalette, l10n: L10n) -> some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TastoGlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        NativePopupMenuButton(
                            entries: {
                                HotkeyModifier.allCases.map { mod in
                                    .item(
                                        title: mod.rawValue,
                                        isChecked: hotkeys.modifier == mod
                                    ) {
                                        hotkeys.modifier = mod
                                    }
                                }
                            },
                            helpText: l10n.hotkeyModifierHelp,
                            accessibilityLabelText: l10n.hotkeyModifierHelp
                        ) {
                            HStack(spacing: 3) {
                                ForEach(hotkeys.modifier.symbols, id: \.self) { sym in
                                    KeycapBadge(
                                        sym,
                                        isAccent: hotkeys.isEnabled && hotkeys.isAccessibilityTrusted,
                                        interactive: true
                                    )
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous))
                        }

                        Text("+")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textTertiary)

                        KeycapBadge(symbol: "speaker.wave.2.fill", isAccent: false)
                    }
                    .fixedSize()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.hotkeyTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(
                        hotkeys.isEnabled && hotkeys.isTapRunning
                            ? l10n.hotkeyActiveSubtitle
                            : l10n.hotkeyIdleSubtitle
                    )
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(
                        hotkeys.isEnabled && hotkeys.isTapRunning
                            ? palette.accent
                            : palette.textSecondary
                    )
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("", isOn: Binding(
                    get: { hotkeys.isEnabled },
                    set: { newValue in
                        if newValue && !hotkeys.isAccessibilityTrusted {
                            hotkeys.requestAccessibilityPermission()
                        }
                        hotkeys.isEnabled = newValue
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(palette.accentTint)
            }
            .padding(TastoLayout.cardPadding)

            if !hotkeys.isAccessibilityTrusted {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.horizontal, TastoLayout.cardPadding)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.raised")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)

                        Text(l10n.accessibilityRequired)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            hotkeys.isEnabled = true
                            hotkeys.requestAccessibilityPermission()
                            hotkeys.openAccessibilitySettings()
                        } label: {
                            Text(l10n.accessibilityGrant)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .contentShape(Capsule(style: .continuous))
                                .tastoLiquidGlass(
                                    in: Capsule(style: .continuous),
                                    interactive: true,
                                    reduceTransparency: reduceTransparency,
                                    fallbackColor: palette.fallbackGlassFill
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if hotkeys.isEnabled {
                        Text(l10n.accessibilityMacOS27Hint)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, TastoLayout.cardPadding)
                .padding(.vertical, 8)
            }
        }
        .background(shape.fill(palette.sectionFill))
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    // MARK: - 5. Expandable Preferences & Diagnostics Inspector

    private func inspectorPanel(palette: TastoPalette, l10n: L10n) -> some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)

        return VStack(spacing: 12) {
            Picker("", selection: $inspectorTab) {
                Text(l10n.tabSettings).tag(InspectorTab.settings)
                Text(l10n.tabLogs(count: logger.entries.count)).tag(InspectorTab.logs)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if inspectorTab == .settings {
                settingsInspectorContent(palette: palette, l10n: l10n)
            } else {
                logsInspectorContent(palette: palette, l10n: l10n)
            }
        }
        .padding(TastoLayout.cardPadding)
        .background(shape.fill(palette.sectionFill))
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    private func settingsInspectorContent(palette: TastoPalette, l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.hudSettingTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(l10n.hudSettingSubtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)

                Button {
                    coordinator.previewHUD()
                } label: {
                    Text(l10n.hudPreview)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .contentShape(Capsule(style: .continuous))
                        .tastoLiquidGlass(
                            in: Capsule(style: .continuous),
                            interactive: true,
                            reduceTransparency: reduceTransparency,
                            fallbackColor: palette.fallbackGlassFill
                        )
                }
                .buttonStyle(.plain)

                Toggle("", isOn: $coordinator.showHUD)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(palette.accentTint)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            launchAtLoginRow(palette: palette, l10n: l10n)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            updatesRow(palette: palette, l10n: l10n)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            HStack {
                Text(l10n.hidProfileTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Picker("", selection: $hid.profileMode) {
                    Text(l10n.hidProfileRemote).tag(HIDProfileMode.pureConsumerRemote)
                    Text(l10n.hidProfileKeyboard).tag(HIDProfileMode.pureConsumerKeyboardCoD)
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .onChange(of: hid.profileMode) { _, _ in
                    hid.startService()
                }
            }

            TastoGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    inspectorChipButton(
                        keyboardSentRecently ? "checkmark" : "keyboard.chevron.compact.down",
                        keyboardSentRecently ? l10n.chipSoftKeyboardSent : l10n.chipSoftKeyboard,
                        isEnabled: isConnected,
                        isHighlighted: keyboardSentRecently,
                        help: isConnected ? l10n.chipSoftKeyboardHelp : l10n.chipSoftKeyboardDisabledHelp,
                        palette: palette
                    ) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        coordinator.send(.ejectKeyboardToggle, source: .ui)
                        flashChipFeedback(.keyboard, duration: 0.9)
                    }

                    inspectorChipButton(
                        refreshedRecently ? "checkmark" : "arrow.clockwise",
                        refreshedRecently ? l10n.chipRefreshed : l10n.chipRefresh,
                        isEnabled: !hid.isRefreshingDevices,
                        isHighlighted: refreshedRecently,
                        isSpinning: hid.isRefreshingDevices,
                        help: l10n.chipRefreshHelp,
                        palette: palette
                    ) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        awaitingManualRefresh = true
                        hid.refreshPairedDevices(logResult: true, force: true)
                    }

                    inspectorChipButton(
                        "dot.radiowaves.left.and.right",
                        l10n.chipBluetooth,
                        isEnabled: true,
                        isHighlighted: bluetoothOpenedRecently,
                        help: l10n.chipBluetoothHelp,
                        palette: palette
                    ) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        flashChipFeedback(.bluetooth, duration: 0.5)
                        coordinator.openBluetoothSettings()
                    }
                }
            }

            HStack(spacing: 12) {
                telemetryItem(title: "HOST", value: hid.hostName, palette: palette)
                telemetryItem(
                    title: "SDP",
                    value: hid.isServicePublished ? String(format: "0x%04X", hid.publishedPSM) : "OFF",
                    palette: palette
                )
                telemetryItem(title: "PEERS", value: "\(hid.pairedDevices.count)", palette: palette)
                telemetryItem(title: "VER", value: updater.currentVersion, palette: palette)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous)
                    .fill(palette.recessedTray)
            )
        }
    }

    private func updateBannerCard(
        version: String,
        notes: String,
        palette: TastoPalette,
        l10n: L10n
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)
        return HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.updateBannerTitle(version: version))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(notes.isEmpty ? l10n.updateBannerSubtitle : notes)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button {
                updater.openDownloadPortal()
            } label: {
                Text(l10n.updatesDownloadAction)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .contentShape(Capsule(style: .continuous))
                    .tastoLiquidGlass(
                        in: Capsule(style: .continuous),
                        tint: palette.accentTint.opacity(0.20),
                        interactive: true,
                        reduceTransparency: reduceTransparency,
                        fallbackColor: palette.accentSoftFill
                    )
            }
            .buttonStyle(.plain)

            Button {
                updater.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(l10n.updateBannerDismissHelp)
        }
        .padding(.horizontal, TastoLayout.cardPadding)
        .padding(.vertical, 9)
        .background(shape.fill(palette.sectionFill))
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.accent.opacity(0.28), lineWidth: 0.75).allowsHitTesting(false))
    }

    private func launchAtLoginRow(palette: TastoPalette, l10n: L10n) -> some View {
        let subtitle: String
        let subtitleColor: Color
        if launchAtLogin.requiresApproval {
            subtitle = l10n.launchAtLoginNeedsApproval
            subtitleColor = palette.caution
        } else if launchAtLogin.statusError != nil {
            subtitle = l10n.launchAtLoginMoveToAppsHint
            subtitleColor = palette.caution
        } else {
            subtitle = l10n.launchAtLoginSubtitle
            subtitleColor = palette.textSecondary
        }

        let binding = Binding<Bool>(
            get: { launchAtLogin.isEnabled },
            set: { launchAtLogin.setEnabled($0) }
        )

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.launchAtLoginTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if launchAtLogin.requiresApproval {
                Button {
                    launchAtLogin.openLoginItemsSettings()
                } label: {
                    Text(l10n.launchAtLoginOpenSettings)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.caution)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .contentShape(Capsule(style: .continuous))
                        .tastoLiquidGlass(
                            in: Capsule(style: .continuous),
                            tint: palette.caution.opacity(0.18),
                            interactive: true,
                            reduceTransparency: reduceTransparency,
                            fallbackColor: palette.fallbackGlassFill
                        )
                }
                .buttonStyle(.plain)
            }

            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.accentTint)
        }
    }

    private func updatesRow(palette: TastoPalette, l10n: L10n) -> some View {
        let subtitle: String
        let subtitleColor: Color
        switch updater.state {
        case .idle:
            subtitle = l10n.updatesAutoSubtitle
            subtitleColor = palette.textSecondary
        case .checking:
            subtitle = l10n.updatesChecking
            subtitleColor = palette.textSecondary
        case .upToDate:
            subtitle = l10n.updatesUpToDate
            subtitleColor = palette.accent
        case let .available(version, _):
            subtitle = l10n.updatesAvailableSubtitle(version: version)
            subtitleColor = palette.accent
        case .failed:
            subtitle = l10n.updatesFailed
            subtitleColor = palette.caution
        }

        let isChecking = updater.state == .checking
        let hasUpdate = updater.availableVersion != nil

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.updatesTitle(version: updater.currentVersion))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            Button {
                if hasUpdate {
                    updater.openDownloadPortal()
                } else {
                    updater.checkNow(manual: true)
                }
            } label: {
                Text(hasUpdate ? l10n.updatesDownloadAction : l10n.updatesCheckAction)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(
                        hasUpdate
                            ? palette.accent
                            : (isChecking ? palette.textTertiary.opacity(0.65) : palette.textPrimary)
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .contentShape(Capsule(style: .continuous))
                    .tastoLiquidGlass(
                        in: Capsule(style: .continuous),
                        tint: hasUpdate ? palette.accentTint.opacity(0.20) : nil,
                        interactive: !isChecking,
                        reduceTransparency: reduceTransparency,
                        fallbackColor: hasUpdate ? palette.accentSoftFill : palette.fallbackGlassFill
                    )
            }
            .buttonStyle(.plain)
            .disabled(isChecking)

            Toggle("", isOn: $updater.autoCheckEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.accentTint)
        }
    }

    private func inspectorChipButton(
        _ symbol: String,
        _ title: String,
        isEnabled: Bool,
        isHighlighted: Bool = false,
        isSpinning: Bool = false,
        help: String,
        palette: TastoPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isSpinning ? 360 : 0))
                    .animation(
                        isSpinning && !reduceMotion
                            ? .linear(duration: 0.7).repeatForever(autoreverses: false)
                            : .default,
                        value: isSpinning
                    )
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(
                isHighlighted
                    ? palette.accent
                    : (isEnabled ? palette.textPrimary : palette.textTertiary.opacity(0.65))
            )
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .contentShape(Capsule(style: .continuous))
            .tastoLiquidGlass(
                in: Capsule(style: .continuous),
                tint: isHighlighted ? palette.accentTint.opacity(0.20) : nil,
                interactive: isEnabled,
                reduceTransparency: reduceTransparency,
                fallbackColor: isHighlighted ? palette.accentSoftFill : palette.fallbackGlassFill
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.65)
        .help(help)
        .accessibilityLabel(title)
    }

    private func telemetryItem(title: String, value: String, palette: TastoPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(palette.textTertiary)
            Text(value)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
        }
    }

    private func logsInspectorContent(palette: TastoPalette, l10n: L10n) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(l10n.logsHeader)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button(copiedLogsRecently ? l10n.logsCopied : l10n.logsCopy) {
                    logger.copyAllToPasteboard()
                    copiedLogsRecently = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        copiedLogsRecently = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(copiedLogsRecently ? palette.accent : palette.textPrimary)
                .padding(.trailing, 8)

                Button(l10n.logsClear) {
                    logger.clear()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.textSecondary)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(logger.entries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(entry.category.rawValue)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(logCategoryColor(entry.category))
                                    .frame(width: 24, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.86))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(entry.id)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 146)
                .background(
                    RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous)
                        .fill(palette.consoleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )
                .onChange(of: logger.entries.count) { _, _ in
                    if let last = logger.entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func logCategoryColor(_ category: LogCategory) -> Color {
        switch category {
        case .system: return Color(red: 0.62, green: 0.68, blue: 0.78)
        case .hid: return Color(red: 0.48, green: 0.77, blue: 0.51)
        case .hotkey: return Color(red: 0.92, green: 0.72, blue: 0.28)
        }
    }

    private enum ChipFeedbackKind {
        case keyboard
        case refresh
        case bluetooth
    }

    private func flashChipFeedback(_ kind: ChipFeedbackKind, duration: Double) {
        chipFeedbackResetTask?.cancel()
        keyboardSentRecently = (kind == .keyboard)
        refreshedRecently = (kind == .refresh)
        bluetoothOpenedRecently = (kind == .bluetooth)

        chipFeedbackResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            keyboardSentRecently = false
            refreshedRecently = false
            bluetoothOpenedRecently = false
        }
    }

    private func triggerCommandHighlight(_ command: MediaCommand) {
        highlightResetTask?.cancel()
        highlightedCommand = command

        highlightResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            highlightedCommand = nil
        }
    }
}

// MARK: - Find My Inspired Device Row (No Icon Circle Frame + Native Liquid Glass Actions)

private struct FindMyDeviceRow: View {
    let device: PairedClassicDevice
    let state: DeviceConnectionState
    let latencyMs: Double?
    let isTargeted: Bool
    let isBroadcast: Bool
    let showTargetBadge: Bool
    let palette: TastoPalette
    let l10n: L10n
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let onSelectRow: () -> Void
    let onConnect: () -> Void
    let onDisconnect: () -> Void

    @State private var isHovered = false

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)

        HStack(spacing: 12) {
            DeviceGlyph(
                symbolName: device.symbolName,
                isConnected: state.isConnected,
                isConnecting: state.isConnecting,
                isTargeted: isTargeted,
                palette: palette,
                reduceMotion: reduceMotion
            )

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(device.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(device.name)

                    if showTargetBadge && isTargeted {
                        Text(isBroadcast ? l10n.badgeSync : l10n.badgeActive)
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.15)
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.accentSoftFill)
                            )
                    }
                }

                Text(
                    l10n.deviceSubtitle(
                        state: state,
                        latencyMs: latencyMs,
                        isTargeted: isTargeted
                    )
                )
                .font(.system(size: 11.5, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(state.isFailed ? palette.caution : palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                onSelectRow()
            }

            ConnectionActionControl(
                isConnected: state.isConnected,
                isConnecting: state.isConnecting,
                palette: palette,
                l10n: l10n,
                reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency,
                onConnect: onConnect,
                onDisconnect: onDisconnect
            )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 9)
        .background(
            rowShape.fill(rowBackground)
        )
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.hover, value: isHovered)
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange, value: isTargeted)
    }

    private var rowBackground: Color {
        if isHovered {
            return palette.rowHover
        }
        if state.isConnected && isTargeted && showTargetBadge {
            return palette.rowSelected
        }
        return Color.clear
    }
}

/// Bare, optically aligned device SF Symbol — no circular border or container.
private struct DeviceGlyph: View {
    let symbolName: String
    let isConnected: Bool
    let isConnecting: Bool
    let isTargeted: Bool
    let palette: TastoPalette
    let reduceMotion: Bool

    @State private var pulseDim = false

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 18, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(glyphColor)
            .opacity(isConnecting && pulseDim ? 0.35 : 1.0)
            .frame(width: 26, height: 26, alignment: .center)
            .onAppear {
                updatePulse()
            }
            .onChange(of: isConnecting) { _, _ in
                updatePulse()
            }
    }

    private var glyphColor: Color {
        if isConnected {
            return isTargeted ? palette.accent : palette.textPrimary
        }
        if isConnecting {
            return palette.textPrimary
        }
        return palette.textSecondary
    }

    private func updatePulse() {
        guard isConnecting, !reduceMotion else {
            pulseDim = false
            return
        }
        withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
            pulseDim = true
        }
    }
}

/// Native Liquid Glass connection pill with strictly uniform width & height across
/// Connect, Connecting, Connected, and Disconnect states (zero size jump or hover flicker).
private struct ConnectionActionControl: View {
    let isConnected: Bool
    let isConnecting: Bool
    let palette: TastoPalette
    let l10n: L10n
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let onConnect: () -> Void
    let onDisconnect: () -> Void

    @State private var isHovered = false

    var body: some View {
        if isConnected {
            Button(action: onDisconnect) {
                uniformPillContainer {
                    connectedLabel(symbol: "checkmark", text: l10n.actionConnected)
                        .foregroundStyle(palette.accent)
                        .opacity(isHovered ? 0 : 1)

                    connectedLabel(symbol: "xmark", text: l10n.actionDisconnect)
                        .foregroundStyle(palette.destructive)
                        .opacity(isHovered ? 1 : 0)
                }
                .contentShape(Capsule(style: .continuous))
                .tastoLiquidGlass(
                    in: Capsule(style: .continuous),
                    tint: (isHovered ? palette.destructive : palette.accentTint).opacity(0.20),
                    interactive: true,
                    reduceTransparency: reduceTransparency,
                    fallbackColor: (isHovered ? palette.destructive : palette.accentTint).opacity(0.14)
                )
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.hover, value: isHovered)
            .accessibilityLabel(isHovered ? l10n.actionDisconnect : l10n.actionConnected)
        } else if isConnecting {
            uniformPillContainer {
                connectingLabel
            }
            .tastoLiquidGlass(
                in: Capsule(style: .continuous),
                reduceTransparency: reduceTransparency,
                fallbackColor: palette.fallbackGlassFill
            )
        } else {
            Button(action: onConnect) {
                uniformPillContainer {
                    Text(l10n.actionConnect)
                        .font(.system(size: 11.5, weight: .semibold))
                        .tracking(0.1)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Capsule(style: .continuous))
                .tastoLiquidGlass(
                    in: Capsule(style: .continuous),
                    interactive: true,
                    reduceTransparency: reduceTransparency,
                    fallbackColor: palette.fallbackGlassFill
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func uniformPillContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            // Shared hidden sizing references guarantee identical capsule width across all states
            connectedLabel(symbol: "checkmark", text: l10n.actionConnected)
                .opacity(0)
                .accessibilityHidden(true)
            connectedLabel(symbol: "xmark", text: l10n.actionDisconnect)
                .opacity(0)
                .accessibilityHidden(true)

            content()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
    }

    private var connectingLabel: some View {
        ProgressView()
            .controlSize(.small)
            .scaleEffect(0.68)
            .frame(width: 14, height: 14)
            .accessibilityLabel(l10n.actionConnecting)
    }

    private func connectedLabel(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(0.1)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
