import SwiftUI
import AppKit

enum RemoteSurface {
    case window
    case popover
}

struct GlobalShortcutToggle: View {
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    let title: String
    let palette: TastoPalette
    var paused = false
    @Environment(\.locale) private var locale
    @State private var showAccessHelp = false

    var body: some View {
        let l10n = L10n(locale: locale)
        Toggle(title, isOn: Binding(
            get: { !paused && hotkeys.status == .active },
            set: { enabled in
                hotkeys.setShortcutsEnabled(enabled)
                showAccessHelp = enabled && hotkeys.status == .permissionRequired
            }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(palette.accentTint)
        .disabled(paused)
        .accessibilityHint(paused ? l10n.shortcutsPaused : l10n.hotkeyStatus(hotkeys.status))
        .onChange(of: hotkeys.isAccessibilityTrusted) { _, trusted in
            if trusted { showAccessHelp = false }
        }
        .alert(l10n.shortcutAccessMissing, isPresented: $showAccessHelp) {
            Button(l10n.showInspectorHelp, action: hotkeys.openAccessibilitySettings)
            Button(l10n.revealTasto) {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
            Button(l10n.cancel, role: .cancel, action: hotkeys.cancelActivation)
        } message: {
            Text(l10n.shortcutAccessRecovery)
        }
    }
}

/// Keep the switch tied to a working listener while still letting the user
/// withdraw a pending request from either shortcut panel.
struct ShortcutActivationHelp: View {
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @Environment(\.locale) private var locale

    var body: some View {
        let l10n = L10n(locale: locale)
        HStack(spacing: 8) {
            Text(hotkeys.status == .unavailable ? l10n.shortcutRetryHint : l10n.accessibilityMacOS27Hint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hotkeys.canCancelActivation {
                Button(l10n.cancel, action: hotkeys.cancelActivation)
                    .buttonStyle(.link)
                    .fixedSize()
            }
        }
    }
}

private final class MenuBarAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct MenuBarWindowAnchor: NSViewRepresentable {
    let coordinator: TastoCoordinator

    func makeNSView(context: Context) -> NSView {
        let view = MenuBarAnchorNSView()
        coordinator.menuBarAnchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct RemoteDeckView: View {
    let surface: RemoteSurface
    @ObservedObject var coordinator: TastoCoordinator
    @ObservedObject var license: LicenseManager
    @ObservedObject var hid: ClassicHIDTransport
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @ObservedObject var launchAtLogin: LaunchAtLoginController

    #if DEBUG
    var previewL10n: L10n?
    #else
    private var previewL10n: L10n? { nil }
    #endif

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var showPairingGuide = false
    @State private var guideRefreshStarted: Date?
    @State private var guideRefreshed = false
    @State private var highlightedCommand: MediaCommand?
    @State private var highlightResetTask: Task<Void, Never>?
    @State private var deviceMotion = DeviceCommandMotion()

    private var isConnected: Bool {
        hid.isReadyToSend
    }

    private var canSend: Bool { isConnected && license.status != .trialExpired }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let l10n = previewL10n ?? L10n(locale: locale)
        let stateAnim = reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange

        VStack(spacing: TastoLayout.sectionGap) {
            headerBar(palette: palette, l10n: l10n)

            VStack(spacing: TastoLayout.sectionGap) {
                if license.status == .trialExpired {
                    HStack(spacing: 8) {
                        Text(l10n.trialEnded)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer(minLength: 0)
                        Button(l10n.unlock, action: coordinator.openLicenseSettings)
                            .buttonStyle(LicenseButtonStyle(palette: palette))
                    }
                    .padding(.horizontal, 6)
                }
                deviceStageCard(palette: palette, l10n: l10n)
                remoteDeckTray(palette: palette, l10n: l10n)
                hotkeyDockCard(palette: palette, l10n: l10n)
            }
            .padding(.horizontal, TastoLayout.outerPadding)
            .padding(.bottom, TastoLayout.outerPadding)
        }
        .frame(width: TastoLayout.windowWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if surface == .popover && previewL10n == nil {
                GeometryReader { proxy in
                    PopoverWindowSizer(targetSize: proxy.size)
                        .background(MenuBarWindowAnchor(coordinator: coordinator))
                }
                .allowsHitTesting(false)
            }
        }
        .background {
            if reduceTransparency || surface == .window {
                // The standalone window owns the full-frame glass material.
                palette.windowTint.ignoresSafeArea()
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
            guard previewL10n == nil else { return }
            license.refresh()
            hotkeys.refreshStatus()
            hid.refreshPairedDevices()
            launchAtLogin.refresh()
        }
        .onReceive(hid.$isRefreshingDevices) { refreshing in
            guard !refreshing, let started = guideRefreshStarted else { return }
            guideRefreshStarted = nil
            guideRefreshed = (hid.lastRefreshDate ?? .distantPast) >= started
        }
        .task(id: guideRefreshed) {
            guard guideRefreshed else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { guideRefreshed = false }
        }
        .onChange(of: coordinator.effectiveTargetAddresses) { _, _ in
            deviceMotion = DeviceCommandMotion()
        }
        .onChange(of: coordinator.lastFeedback?.id) { _, _ in
            guard let feedback = coordinator.lastFeedback else { return }
            triggerCommandFeedback(feedback)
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
            highlightedCommand = nil
            deviceMotion.clearPulse()
        }
        .animation(stateAnim, value: isConnected)
        .animation(stateAnim, value: hid.connectedCount)
        .animation(stateAnim, value: hid.isAnyConnecting)
        .animation(stateAnim, value: coordinator.broadcastToAllConnected)
        .animation(stateAnim, value: coordinator.selectedTargetAddress)
    }

    // MARK: - 1. Native Liquid Glass Toolbar Header

    private func headerBar(palette: TastoPalette, l10n: L10n) -> some View {
        // The window's traffic lights occupy the leading edge. Center the brand in the
        // remaining space so wider trailing controls cannot overlap it.
        let windowControlsWidth: CGFloat = 78
        return HStack(spacing: 6) {
            if surface == .window {
                Spacer(minLength: 58).frame(maxWidth: windowControlsWidth)
            }
            Group {
                if surface == .popover {
                    Button(action: coordinator.openMainWindow) {
                        brandLockup(palette: palette).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l10n.openMainWindow)
                    .accessibilityLabel(l10n.openMainWindow)
                } else {
                    brandLockup(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: surface == .window ? .center : .leading)

            TastoGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    UpdatePill(updater: coordinator.updater, install: coordinator.manualUpdates.installAvailableUpdate,
                               status: license.status,
                               openLicense: coordinator.openLicenseSettings, palette: palette, l10n: l10n)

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
                        help: l10n.showInspectorHelp
                    ) {
                        coordinator.openSettingsWindow()
                    }
                }
            }
            .frame(minWidth: surface == .window ? windowControlsWidth : nil, alignment: .trailing)
            .layoutPriority(1)
        }
        .padding(.horizontal, TastoLayout.outerPadding)
        .frame(height: 44)
        .padding(.top, 4)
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
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(palette.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: TastoLayout.headerControlHeight)
            .tastoLiquidGlass(
                in: Capsule(style: .continuous),
                reduceTransparency: reduceTransparency,
                fallbackColor: palette.fallbackGlassFill
            )
    }

    // MARK: - 2. Device List Card (Apple Find My Layout + Native Liquid Glass Controls)

    private func sectionTitle(_ title: String, palette: TastoPalette) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .tracking(-0.1)
            .foregroundStyle(palette.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func deviceStageCard(palette: TastoPalette, l10n: L10n) -> some View {
        let devices = coordinator.visibleStageDevices
        let targets = coordinator.effectiveTargetAddresses
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                sectionTitle(
                    l10n.stageHeaderTitle(
                        connectedCount: hid.connectedCount,
                        isAnyConnecting: hid.isAnyConnecting,
                        hasCheckedBluetooth: hid.hasCheckedBluetooth,
                        bluetoothPoweredOn: hid.bluetoothPoweredOn
                    ),
                    palette: palette
                )
                .monospacedDigit()

                Spacer(minLength: 4)

                if hid.connectedCount >= 2 {
                    SyncAllButton(isActive: coordinator.isBroadcastActive, palette: palette, l10n: l10n) {
                        coordinator.broadcastToAllConnected.toggle()
                    }
                }

                addDeviceMenu(devices: devices, palette: palette, l10n: l10n)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            VStack(spacing: 8) {
                if devices.isEmpty {
                    emptyDeviceRow(palette: palette, l10n: l10n)
                } else {
                    TastoGlassGroup(spacing: 6) {
                        VStack(spacing: 0) {
                            ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                                let snap = hid.snapshot(for: device.id)
                                let state = snap?.state ?? .disconnected
                                let isTargeted = targets.contains(device.id)

                                FindMyDeviceRow(
                                    device: device,
                                    state: state,
                                    latencyMs: snap?.lastLatencyMs,
                                    isTargeted: isTargeted,
                                    pulse: isTargeted ? deviceMotion.pulse(for: device.id) : nil,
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
                    .overlayPreferenceValue(DeviceRingCenters.self) { centers in
                        DeviceControlRings(
                            centers: centers, targets: targets, selected: coordinator.selectedTargetAddress,
                            motion: deviceMotion, palette: palette
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }

                if hid.requiresAppRestart {
                    restartRequiredHintRow(palette: palette, l10n: l10n)
                }
                let showGuide = devices.isEmpty
                    ? hid.hasCheckedBluetooth && hid.bluetoothPoweredOn
                    : showPairingGuide || (!coordinator.hasCompletedOnboarding && !hid.isReadyToSend)
                if showGuide {
                    pairingGuideCard(palette: palette, l10n: l10n, dismissible: !devices.isEmpty)
                } else if !hid.requiresAppRestart && devices.contains(where: { hid.state(for: $0.id).isFailed }) {
                    failedPairingHintRow(palette: palette, l10n: l10n)
                }
            }
            .padding(.horizontal, TastoLayout.trayPadding)
            .padding(.bottom, TastoLayout.trayPadding)
        }
        .background(shape.fill(palette.translucentCardFill))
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
                .foregroundStyle(palette.translucentSecondary)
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
                    .accessibilityLabel(l10n.close)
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
                        guideRefreshed = false
                        guideRefreshStarted = Date()
                        hid.refreshPairedDevices(logResult: true, force: true)
                    } label: {
                        let confirmed = guideRefreshed && !hid.isRefreshingDevices
                        HStack(spacing: 4) {
                            Image(systemName: confirmed ? "checkmark" : "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(hid.isRefreshingDevices && !reduceMotion ? 360 : 0))
                                .animation(
                                    hid.isRefreshingDevices && !reduceMotion
                                        ? .linear(duration: 0.7).repeatForever(autoreverses: false)
                                        : nil,
                                    value: hid.isRefreshingDevices
                                )
                            Text(confirmed ? l10n.chipRefreshed : l10n.pairingGuideRefresh)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(confirmed ? palette.accent : palette.textPrimary)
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
                .font(.system(size: 9.5, weight: .bold))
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

    private func restartRequiredHintRow(palette: TastoPalette, l10n: L10n) -> some View {
        hintRow(l10n.restartRequiredHint, button: l10n.restartRequiredAction, palette: palette, action: coordinator.relaunchApp)
    }

    private func failedPairingHintRow(palette: TastoPalette, l10n: L10n) -> some View {
        hintRow(l10n.pairingFailedHint, button: l10n.pairingFailedAction, palette: palette) { showPairingGuide = true }
    }

    private func hintRow(_ hint: String, button: String, palette: TastoPalette, action: @escaping () -> Void) -> some View {
        let innerShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)

        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.caution)

            Text(hint)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: action) {
                Text(button)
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
        let target = isConnected ? coordinator.activeControlLabel(using: l10n) : l10n.remoteStandby

        return VStack(spacing: 8) {
            sectionTitle(target, palette: palette)
                .help(target)
                .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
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
                            isEnabled: canSend,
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
                            isEnabled: canSend,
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
                            isEnabled: canSend,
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
                            isEnabled: canSend,
                            isHighlighted: highlightedCommand == .previousTrack
                        ) {
                            coordinator.send(.previousTrack, source: .ui)
                        }
                        .frame(width: 80)

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.playPause.symbolName,
                            accessibilityTitle: l10n.commandHUDTitle(.playPause),
                            isEnabled: canSend,
                            isHighlighted: highlightedCommand == .playPause,
                            isEmphasized: true
                        ) {
                            coordinator.send(.playPause, source: .ui)
                        }

                        LiquidGlassDeckKey(
                            symbolName: MediaCommand.nextTrack.symbolName,
                            accessibilityTitle: l10n.commandHUDTitle(.nextTrack),
                            isEnabled: canSend,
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
        let status = hotkeys.status

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TastoGlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        NativePopupMenuButton(
                            entries: {
                                HotkeyModifier.allCases.map { mod in
                                    .item(title: l10n.modifierName(mod), isChecked: hotkeys.shortcuts.activePreset == mod) {
                                        hotkeys.applyPreset(mod)
                                    }
                                } + [
                                    .separator,
                                    .item(title: l10n.customizeShortcuts) { coordinator.openSettingsWindow(tab: .shortcuts) }
                                ]
                            },
                            helpText: l10n.hotkeyModifierHelp,
                            accessibilityLabelText: l10n.hotkeyModifierHelp
                        ) {
                            HStack(spacing: 3) {
                                let active = status == .active && license.status != .trialExpired
                                if let preset = hotkeys.shortcuts.volumePreset {
                                    ForEach(preset.symbols, id: \.self) { sym in
                                        KeycapBadge(sym, isAccent: active, interactive: true)
                                    }
                                } else {
                                    ForEach([HotkeyAction.volumeUp, .volumeDown]) { action in
                                        let label = hotkeys.shortcuts[action]?.compactLabel(using: l10n)
                                        KeycapBadge(label ?? "—", isAccent: active && label != nil, interactive: true)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.65)
                                            .frame(maxWidth: 66)
                                            .accessibilityLabel(l10n.shortcutTitle(action) + " " + (label ?? "—"))
                                    }
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: TastoLayout.compactRadius, style: .continuous))
                        }

                        if hotkeys.shortcuts.volumePreset != nil {
                            Text("+")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.textTertiary)

                            KeycapBadge(symbol: "speaker.wave.2.fill", isAccent: false)
                        }
                    }
                    .fixedSize()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.hotkeyTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(license.status == .trialExpired ? l10n.shortcutsPaused : l10n.hotkeyStatus(status))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(license.status == .trialExpired
                            ? palette.translucentSecondary
                            : palette.hotkeyStatusColor(status, inPanel: true))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                GlobalShortcutToggle(hotkeys: hotkeys, title: l10n.hotkeyTitle, palette: palette,
                                     paused: license.status == .trialExpired)
            }
            .padding(TastoLayout.cardPadding)

            if license.status != .trialExpired && (status == .permissionRequired || status == .unavailable) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.horizontal, TastoLayout.cardPadding)

                VStack(alignment: .leading, spacing: 5) {
                    if status == .permissionRequired {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.raised")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.translucentSecondary)

                            Text(l10n.accessibilityRequired)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(palette.translucentSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button(action: hotkeys.requestShortcutAccess) {
                                Text(hotkeys.hasRequestedAccess ? l10n.showInspectorHelp : l10n.accessibilityGrant)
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
                    }

                    if hotkeys.isEnabled {
                        ShortcutActivationHelp(hotkeys: hotkeys)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                .padding(.horizontal, TastoLayout.cardPadding)
                .padding(.vertical, 8)
            }
        }
        .background(shape.fill(palette.translucentCardFill))
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    private func triggerCommandFeedback(_ feedback: CommandFeedback) {
        highlightResetTask?.cancel()
        highlightedCommand = feedback.command
        deviceMotion.trigger(feedback, reduceMotion: reduceMotion)

        highlightResetTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(220))
                highlightedCommand = nil
                if deviceMotion.hasPulse && !reduceMotion {
                    try await Task.sleep(for: .milliseconds(200))
                }
                deviceMotion.clearPulse()
            } catch { return }
        }
    }
}

private struct SyncAllButton: View {
    let isActive: Bool
    let palette: TastoPalette
    let l10n: L10n
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let neutralFill = palette.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 10, weight: .medium))
                    .accessibilityHidden(true)
                Text(l10n.syncAllLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? palette.accent : palette.textPrimary.opacity(0.80))
            .padding(.horizontal, 9)
            .frame(height: 24)
            .fixedSize()
            .background(isActive ? palette.accentSoftFill : neutralFill, in: Capsule())
            .background(isHovered ? palette.rowHover : .clear, in: Capsule())
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(l10n.syncAllHelp)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct UpdatePill: View {
    @ObservedObject var updater: UpdateChecker
    let install: () -> Void
    let status: LicenseStatus
    let openLicense: () -> Void
    let palette: TastoPalette
    let l10n: L10n

    var body: some View {
        if updater.shouldShowBanner, let version = updater.availableVersion {
            let tint = Color(white: palette.isDark ? 0.94 : 0.12)
            let ink = palette.isDark ? Color(white: 0.12) : Color.white
            let shape = Capsule(style: .continuous)
            Button(action: install) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10, weight: .semibold))
                    Text(l10n.updateVersionLabel(version))
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(ink.opacity(updater.canCheckForUpdates ? 1 : 0.55))
                .padding(.horizontal, 9)
                .frame(height: TastoLayout.headerControlHeight)
                .contentShape(shape)
                .tastoLiquidGlass(
                    in: shape,
                    tint: tint.opacity(0.9),
                    interactive: updater.canCheckForUpdates,
                    reduceTransparency: palette.reduceTransparency,
                    fallbackColor: tint
                )
            }
            .buttonStyle(.plain)
            .disabled(!updater.canCheckForUpdates)
            .accessibilityLabel(l10n.installUpdateHelp(version: version))
            .help(l10n.updateBannerTitle(version: version))
            .contextMenu {
                Button(l10n.dismissUpdate, action: updater.dismissBanner)
            }
        } else if case .trial(let remaining, let lastDay) = status {
            Button(action: openLicense) {
                Text(l10n.trialBadge(remaining: remaining, lastDay: lastDay))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(height: TastoLayout.headerControlHeight)
                    .background(palette.accentSoftFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(l10n.licenseState(status))
            .accessibilityLabel(l10n.licenseTitle + " " + l10n.licenseState(status))
        }
    }
}

// MARK: - Device row and active control target

private struct FindMyDeviceRow: View {
    let device: PairedClassicDevice
    let state: DeviceConnectionState
    let latencyMs: Double?
    let isTargeted: Bool
    let pulse: DeviceCommandPulse?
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
                reduceMotion: reduceMotion,
                pulse: pulse
            )
            .anchorPreference(key: DeviceRingCenters.self, value: .center) { [device.id: $0] }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(device.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .tracking(-0.1)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(device.name)

                subtitle
                    .font(.system(size: 11.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(state.isFailed ? palette.caution : palette.translucentSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(state.isFailed ? 0.8 : 1)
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
                isTargeted: isTargeted,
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
            rowShape.fill(isHovered ? palette.rowHover : Color.clear)
        )
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.hover, value: isHovered)
        .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.stateChange, value: isTargeted)
    }

    @ViewBuilder
    private var subtitle: some View {
        let status = l10n.deviceSubtitle(state: state, latencyMs: latencyMs, isTargeted: isTargeted)
        if showTargetBadge && isTargeted {
            let badge = isBroadcast ? l10n.badgeSync : l10n.badgeActive
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(badge)
                    .font(.system(size: 10, weight: isBroadcast ? .medium : .semibold))
                    .foregroundStyle(palette.accent)
                    .fixedSize(horizontal: true, vertical: false)
                if let latencyMs {
                    Text(l10n.latencyBadge(latencyMs))
                }
            }
            // Match the 11.5 pt subtitle line until the first latency sample arrives.
            .frame(minHeight: 14, alignment: .bottomLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(badge)\u{2002}\(status)"))
        } else {
            Text(status)
                .allowsTightening(state.isConnected && !isTargeted)
        }
    }
}

/// Keep the bare symbol and its label at fixed positions as the ring moves between rows.
private struct DeviceGlyph: View {
    let symbolName: String
    let isConnected: Bool
    let isConnecting: Bool
    let isTargeted: Bool
    let palette: TastoPalette
    let reduceMotion: Bool
    var pulse: DeviceCommandPulse?

    @State private var pulseDim = false

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 18, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .opacity(isConnecting && pulseDim ? 0.35 : 1.0)
            .frame(width: 26, height: 26, alignment: .center)
            .modifier(DeviceSymbolFeedback(symbol: symbolName, pulse: pulse, palette: palette, idleColor: glyphColor))
            .onAppear {
                updatePulse()
            }
            .onChange(of: isConnecting) { _, _ in
                updatePulse()
            }
    }

    private var glyphColor: Color {
        if isConnected && isTargeted { return palette.accent }
        return isConnected || isConnecting ? palette.textPrimary : palette.translucentSecondary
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

/// Reserve both labels only for the connected button so hovering never moves the text column.
private struct ConnectionActionControl: View {
    let isConnected: Bool
    let isConnecting: Bool
    let isTargeted: Bool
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
                pill {
                    ZStack {
                        Text(l10n.actionConnected)
                            .foregroundStyle(isTargeted ? palette.accent : palette.textPrimary)
                            .opacity(isHovered ? 0 : 1)
                        Text(l10n.actionDisconnect)
                            .foregroundStyle(palette.destructive)
                            .opacity(isHovered ? 1 : 0)
                    }
                }
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? TastoMotion.reduced : TastoMotion.hover, value: isHovered)
            .accessibilityLabel(l10n.actionDisconnect)
            .accessibilityValue(l10n.actionConnected)
        } else if isConnecting {
            pill {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.68)
                    .frame(width: 14, height: 14)
                    .accessibilityLabel(l10n.actionConnecting)
            }
        } else {
            Button(action: onConnect) {
                pill {
                    Text(l10n.actionConnect)
                        .foregroundStyle(palette.textPrimary)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func pill<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let showTint = isConnected && (isTargeted || isHovered)
        let tint = isHovered ? palette.destructive : palette.accentTint
        let shape = Capsule(style: .continuous)
        return content()
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(minWidth: 40)
            .frame(height: 24)
            .tastoLiquidGlass(
                in: shape,
                tint: showTint ? tint.opacity(0.20) : nil,
                interactive: !isConnecting,
                reduceTransparency: reduceTransparency,
                fallbackColor: showTint ? tint.opacity(0.14) : palette.fallbackGlassFill
            )
            // Keep the original hit height outside the visible glass.
            .frame(height: 28)
            .contentShape(shape)
    }
}
