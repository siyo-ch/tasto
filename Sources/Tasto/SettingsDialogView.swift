import SwiftUI
import AppKit

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 720, height: 520)
    private var window: NSWindow?
    private weak var hostingView: NSHostingView<SettingsDialogView>?

    func show(for coordinator: TastoCoordinator, on screen: NSScreen?) {
        let window = self.window ?? makeWindow()
        self.window = window
        if hostingView == nil, let container = window.contentView {
            let rootView = SettingsDialogView(
                coordinator: coordinator,
                menuBar: coordinator.menuBar,
                license: coordinator.license,
                hid: coordinator.hid,
                hotkeys: coordinator.hotkeys,
                logger: coordinator.logger,
                launchAtLogin: coordinator.launchAtLogin,
                updater: coordinator.updater
            )
            let host = NSHostingView(rootView: rootView)
            host.safeAreaRegions = []
            host.sizingOptions = []
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            self.hostingView = host
        }
        coordinator.windows.showSettings(window, on: screen)
    }

    private func makeWindow() -> NSWindow {
        let window = TastoAppWindow(title: L10n().settingsWindowTitle, size: Self.size)
        window.delegate = self

        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.autoresizingMask = [.width, .height]
        window.contentView = backdrop
        window.setContentSize(Self.size)

        return window
    }

    func windowWillClose(_ notification: Notification) {
        // Release the view's coordinator reference and event monitor between presentations.
        hostingView?.removeFromSuperview()
        hostingView = nil
    }
}

enum SettingsTab: Hashable, CaseIterable {
    case general, shortcuts, bluetooth, logs

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .logs: "terminal"
        }
    }

    func title(_ l10n: L10n) -> String {
        switch self {
        case .general: l10n.tabGeneral
        case .shortcuts: l10n.tabShortcuts
        case .bluetooth: l10n.tabBluetooth
        case .logs: l10n.tabLogs
        }
    }

    func subtitle(_ l10n: L10n) -> String {
        switch self {
        case .general: l10n.generalSubtitle
        case .shortcuts: l10n.shortcutsSubtitle
        case .bluetooth: l10n.bluetoothSubtitle
        case .logs: l10n.logsHeader
        }
    }

    func showsLicenseFooter(for status: LicenseStatus) -> Bool {
        self == .general && !status.canActivate && !status.isActivated
    }

    func rowVerticalPadding(for status: LicenseStatus) -> CGFloat {
        guard self == .general else { return 13 }
        // Leave room for the activation or deactivation controls below Software Updates.
        return showsLicenseFooter(for: status) ? 15 : 10
    }
}

enum GeneralSettingsSection: CaseIterable, Hashable {
    case preferences, softwareUpdates, license
}

struct SettingsDialogView: View {
    @ObservedObject var coordinator: TastoCoordinator
    @ObservedObject var menuBar: MenuBarVisibility
    @ObservedObject var license: LicenseManager
    @ObservedObject var hid: ClassicHIDTransport
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    @ObservedObject var logger: LogStore
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @ObservedObject var updater: UpdateChecker

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var copiedLogsRecently = false
    @State private var awaitingManualRefresh = false
    @State private var feedback: ChipFeedbackKind?
    @State private var deactivationError: LicenseFailure?

    private var tab: SettingsTab { coordinator.selectedSettingsTab }
    private var showsLicenseFooter: Bool { tab.showsLicenseFooter(for: license.status) }
    private var rowVerticalPadding: CGFloat { tab.rowVerticalPadding(for: license.status) }
    private var l10n: L10n { L10n(locale: locale) }
    private var palette: TastoPalette {
        TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            SettingsSidebar(
                tab: $coordinator.selectedSettingsTab, isConnected: hid.isReadyToSend,
                version: updater.currentVersion, logCount: logger.entries.count,
                l10n: l10n, palette: palette
            )
            palette.hairline
                .frame(width: 0.75)
                .frame(maxHeight: .infinity)
            if tab == .logs {
                SettingsContentColumn(rowVerticalPadding: rowVerticalPadding, bottomPadding: 20) {
                    pageHeader
                } content: {
                    console
                }
            } else {
                ScrollView(.vertical) {
                    SettingsContentColumn(rowVerticalPadding: rowVerticalPadding) {
                        pageHeader
                    } content: {
                        VStack(alignment: .leading, spacing: showsLicenseFooter ? 24 : 14) {
                            switch tab {
                            case .general: general
                            case .shortcuts: shortcuts
                            case .bluetooth: bluetooth
                            case .logs: EmptyView()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(tab)
            }
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
        .ignoresSafeArea()
        .foregroundStyle(palette.textPrimary)
        .background(palette.windowTint.ignoresSafeArea().allowsHitTesting(false))
        .background(SettingsWindowBridge(hotkeys: hotkeys).allowsHitTesting(false))
        .sheet(isPresented: $coordinator.showingActivation) {
            ActivationSheet(license: license)
        }
        .onAppear {
            license.refresh()
            hotkeys.refreshStatus()
            launchAtLogin.refresh()
        }
        .onChange(of: tab) { _, _ in hotkeys.cancelRecording() }
        .onChange(of: hid.isRefreshingDevices) { wasRefreshing, isRefreshing in
            if wasRefreshing && !isRefreshing && awaitingManualRefresh {
                awaitingManualRefresh = false
                feedback = .refresh
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { feedback = nil }
        }
        .onDisappear { hotkeys.cancelRecording() }
    }
}

struct SettingsContentColumn<Header: View, Content: View>: View {
    let rowVerticalPadding: CGFloat
    var bottomPadding: CGFloat = 24
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        // Keep the first row's text 29 points below the header across row densities.
        VStack(alignment: .leading, spacing: 29 - rowVerticalPadding) {
            header
            content
        }
        .padding(.top, 42)
        .padding(.horizontal, 24)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SettingsSidebar: View {
    @Binding var tab: SettingsTab
    let isConnected: Bool
    let version: String
    let logCount: Int
    let l10n: L10n
    let palette: TastoPalette

    @State private var hoveredTab: SettingsTab?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TastoMark(isConnected: isConnected, size: 32)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Tasto")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(l10n.sidebarVersionLabel(version))
                        .font(.system(size: 11.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(palette.translucentSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            palette.divider
                .frame(height: 0.5)
                .padding(.horizontal, 6)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { item in
                    sidebarButton(item)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 42)
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .frame(width: 212)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(palette.settingsSidebarFill.ignoresSafeArea().allowsHitTesting(false))
    }

    private func sidebarButton(_ item: SettingsTab) -> some View {
        let selected = item == tab
        let rowShape = RoundedRectangle(cornerRadius: TastoLayout.nestedRadius, style: .continuous)
        return Button {
            tab = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? palette.accent : palette.translucentSecondary)
                    .frame(width: 18)
                Text(item.title(l10n))
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .tracking(-0.05)
                    .foregroundStyle(selected ? palette.textPrimary : palette.translucentSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if item == .logs {
                    Text(logCount.formatted())
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(selected ? palette.accent : palette.translucentSecondary)
                        .padding(.horizontal, 6.5)
                        .frame(height: 18)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? palette.accentSoftFill : palette.recessedTray)
                        )
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                rowShape.fill(
                    selected
                        ? palette.accentSoftFill
                        : (hoveredTab == item ? palette.rowHover : Color.clear)
                )
            )
            .overlay(
                rowShape
                    .strokeBorder(selected ? palette.accent.opacity(0.22) : Color.clear, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside { hoveredTab = item }
            else if hoveredTab == item { hoveredTab = nil }
        }
    }
}

extension SettingsDialogView {
    private var pageHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(tab.title(l10n))
                    .font(.system(size: 16.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(palette.textPrimary)
                Text(tab == .shortcuts ? shortcutHelp : tab.subtitle(l10n))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(tab == .shortcuts && hotkeys.invalidRecording ? palette.caution : palette.translucentSecondary)
            }
            Spacer(minLength: 0)
            if tab == .logs {
                TastoGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        capsule(copiedLogsRecently ? l10n.logsCopied : l10n.logsCopy,
                                enabled: !logger.entries.isEmpty, highlighted: copiedLogsRecently) {
                            logger.copyAllToPasteboard()
                            copiedLogsRecently = true
                        }
                        .task(id: copiedLogsRecently) {
                            guard copiedLogsRecently else { return }
                            try? await Task.sleep(for: .seconds(1.2))
                            if !Task.isCancelled { copiedLogsRecently = false }
                        }
                        capsule(l10n.logsClear, enabled: !logger.entries.isEmpty) {
                            copiedLogsRecently = false
                            logger.clear()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private static let cardHorizontalInset: CGFloat = 16

    private func card(@ViewBuilder content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, Self.cardHorizontalInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(palette.translucentCardFill))
            .clipShape(shape)
            .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
    }

    private var divider: some View { palette.divider.frame(height: 0.5) }

    private func row(_ title: String, _ subtitle: String? = nil, color: Color? = nil,
                     @ViewBuilder controls: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.1)
                    .foregroundStyle(palette.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(color ?? palette.translucentSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            controls()
        }
        .padding(.vertical, rowVerticalPadding)
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(palette.accentTint)
    }

    private func capsule(_ title: String, symbol: String? = nil, enabled: Bool = true,
                         highlighted: Bool = false, spinning: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .symbolEffect(.rotate, isActive: spinning && !reduceMotion)
                }
                Text(title)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(!enabled ? palette.textTertiary.opacity(0.65) : (highlighted ? palette.accent : palette.textPrimary))
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 28)
            .contentShape(Capsule())
            .tastoLiquidGlass(
                in: Capsule(),
                tint: highlighted ? palette.accentTint.opacity(0.20) : nil,
                interactive: enabled,
                reduceTransparency: reduceTransparency,
                fallbackColor: highlighted ? palette.accentSoftFill : palette.fallbackGlassFill
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - General

    private var general: some View {
        ForEach(GeneralSettingsSection.allCases, id: \.self) { section in
            switch section {
            case .preferences: preferencesCard
            case .softwareUpdates: softwareUpdatesCard
            case .license:
                if showsLicenseFooter {
                    licenseContent.padding(.horizontal, Self.cardHorizontalInset)
                } else {
                    card { licenseContent }
                }
            }
        }
    }

    private var preferencesCard: some View {
        card {
            row(l10n.launchAtLoginTitle, loginSubtitle,
                color: launchAtLogin.requiresApproval || launchAtLogin.statusError != nil ? palette.caution : nil) {
                if launchAtLogin.requiresApproval {
                    capsule(l10n.launchAtLoginOpenSettings, action: launchAtLogin.openLoginItemsSettings)
                }
                toggle(l10n.launchAtLoginTitle, Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
            }
            divider
            row(l10n.hudSettingTitle, l10n.hudSettingSubtitle) {
                capsule(l10n.hudPreview, action: coordinator.previewHUD)
                toggle(l10n.hudSettingTitle, $coordinator.showHUD)
            }
            divider
            row(l10n.showInMenuBarTitle, l10n.showInMenuBarSubtitle) {
                toggle(l10n.showInMenuBarTitle, $menuBar.showInMenuBar)
            }
        }
    }

    private var softwareUpdatesCard: some View {
        card {
            if license.status.permitsAutomaticUpdates {
                row(l10n.updatesTitle, updater.versionLabel(using: l10n)) {
                    capsule(l10n.updatesCheckAction, enabled: updater.canCheckForUpdates,
                            action: coordinator.manualUpdates.checkForUpdates)
                }
                divider
                row(l10n.updatesAutoSubtitle) {
                    toggle(l10n.updatesAutoSubtitle, Binding(
                        get: { updater.autoCheckEnabled },
                        set: updater.setAutomaticChecks
                    ))
                    .disabled(!updater.isAvailable)
                }
            } else if license.status == .openSourceBuild {
                row(l10n.updatesTitle, l10n.sourceUpdates) {
                    Text(updater.versionLabel(using: l10n))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.translucentSecondary)
                }
            } else {
                row(l10n.updatesTitle, l10n.trialUpdates) {
                    capsule(l10n.updatesCheckAction, enabled: updater.canCheckForUpdates,
                            action: coordinator.manualUpdates.checkForUpdates)
                }
            }
        }
    }

    private var supporterGradient: LinearGradient {
        LinearGradient(
            colors: [palette.isDark ? .white : palette.textPrimary, palette.accent],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var licenseContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text(l10n.licenseTitle)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                let value = Text(l10n.licenseState(license.status))
                    .font(.system(size: 12, weight: .medium))
                if license.status == .legacyComplimentary {
                    value.foregroundStyle(supporterGradient)
                } else {
                    value.foregroundStyle(license.status == .trialExpired ? palette.textPrimary : palette.accent)
                }
            }
            if case .trial = license.status {
                Text(l10n.trialHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.translucentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if license.status.canActivate || license.status.isActivated {
                Text(license.configurationMissing ? l10n.licenseError(.configuration) : l10n.licenseTerms)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.translucentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if license.status.canActivate {
                HStack(spacing: 14) {
                    Button(l10n.enterKey, action: coordinator.presentActivation)
                        .buttonStyle(LicenseButtonStyle(palette: palette))
                    BuyLicenseLink(palette: palette)
                }
            } else if license.status.isActivated {
                capsule(license.busy ? l10n.deactivating : l10n.deactivate, enabled: !license.busy) {
                    deactivationError = nil
                    Task {
                        do { try await license.deactivate() }
                        catch { deactivationError = error as? LicenseFailure ?? .service }
                    }
                }
                if let deactivationError {
                    Text(l10n.licenseError(deactivationError))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, showsLicenseFooter ? 4 : rowVerticalPadding)
    }

    private var loginSubtitle: String {
        if launchAtLogin.requiresApproval { return l10n.launchAtLoginNeedsApproval }
        if launchAtLogin.statusError != nil { return l10n.launchAtLoginMoveToAppsHint }
        return l10n.launchAtLoginSubtitle
    }

    // MARK: - Shortcuts

    private var shortcutHelp: String {
        if hotkeys.invalidRecording { return l10n.shortcutHint }
        return hotkeys.recording == nil ? l10n.shortcutsSubtitle : l10n.shortcutInstructions
    }

    @ViewBuilder private var shortcuts: some View {
        let status = hotkeys.status
        card {
            row(l10n.enableShortcuts, license.status == .trialExpired ? l10n.shortcutsPaused : l10n.hotkeyStatus(status),
                color: license.status == .trialExpired ? palette.translucentSecondary : palette.hotkeyStatusColor(status)) {
                if license.status != .trialExpired && status == .permissionRequired {
                    capsule(hotkeys.hasRequestedAccess ? l10n.showInspectorHelp : l10n.accessibilityGrant,
                            action: hotkeys.requestShortcutAccess)
                }
                GlobalShortcutToggle(hotkeys: hotkeys, title: l10n.enableShortcuts, palette: palette,
                                     paused: license.status == .trialExpired)
            }
            if license.status != .trialExpired && (status == .permissionRequired || status == .unavailable) {
                ShortcutActivationHelp(hotkeys: hotkeys)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.translucentSecondary)
                    .padding(.bottom, 14)
            }
        }
        shortcutGroup(l10n.mediaShortcuts, [.volumeUp, .volumeDown, .mute, .playPause, .previousTrack, .nextTrack])
        shortcutGroup(l10n.deviceShortcuts, [.cycleTargetDevice, .ejectKeyboardToggle])
        HStack {
            Text(shortcutHelp)
                .font(.system(size: 11.5))
                .foregroundStyle(hotkeys.invalidRecording ? palette.caution : palette.translucentSecondary)
            Spacer()
            capsule(l10n.resetShortcuts) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                hotkeys.resetShortcuts()
            }
        }
    }

    private func shortcutGroup(_ title: String, _ actions: [HotkeyAction]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.translucentSecondary)
                .padding(.leading, 6)
            card {
                ForEach(actions) { action in
                    if action != actions.first { divider }
                    SettingsShortcutRow(action: action, hotkeys: hotkeys, paused: license.status == .trialExpired,
                                        l10n: l10n, palette: palette)
                }
            }
        }
    }

    // MARK: - Bluetooth & HID

    private enum ChipFeedbackKind { case keyboard, refresh, bluetooth }

    @ViewBuilder private var bluetooth: some View {
        card {
            row(l10n.hidProfileTitle, l10n.hidProfileHint) {
                Picker(l10n.hidProfileTitle, selection: $hid.profileMode) {
                    Text(l10n.hidProfileRemote).tag(HIDProfileMode.pureConsumerRemote)
                    Text(l10n.hidProfileKeyboard).tag(HIDProfileMode.pureConsumerKeyboardCoD)
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .onChange(of: hid.profileMode) { _, _ in hid.startService() }
            }
            divider
            TastoGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    capsule(feedback == .keyboard ? l10n.chipSoftKeyboardSent : l10n.chipSoftKeyboard,
                            symbol: feedback == .keyboard ? "checkmark" : "keyboard.chevron.compact.down",
                            enabled: hid.isReadyToSend && license.status != .trialExpired, highlighted: feedback == .keyboard) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        logger.log(.system, "Requested software keyboard toggle")
                        coordinator.send(.ejectKeyboardToggle, source: .ui)
                        feedback = .keyboard
                    }
                    .help(hid.isReadyToSend ? l10n.chipSoftKeyboardHelp : l10n.chipSoftKeyboardDisabledHelp)
                    capsule(feedback == .refresh ? l10n.chipRefreshed : l10n.chipRefresh,
                            symbol: feedback == .refresh ? "checkmark" : "arrow.clockwise",
                            enabled: !hid.isRefreshingDevices, highlighted: feedback == .refresh,
                            spinning: hid.isRefreshingDevices) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        feedback = nil
                        awaitingManualRefresh = true
                        hid.refreshPairedDevices(logResult: true, force: true)
                    }
                    .help(l10n.chipRefreshHelp)
                    capsule(l10n.chipBluetooth, symbol: "arrow.up.right",
                            highlighted: feedback == .bluetooth) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                        feedback = .bluetooth
                        coordinator.openBluetoothSettings()
                    }
                    .help(l10n.chipBluetoothHelp)
                }
                .padding(.vertical, 14)
            }
        }
        card {
            infoRow(l10n.infoHostName, hid.hostName)
            divider
            infoRow(
                l10n.infoHIDService,
                hid.isServicePublished ? l10n.infoHIDActive(psm: hid.publishedPSM) : l10n.infoHIDInactive,
                valueColor: hid.isServicePublished ? palette.accent : palette.translucentSecondary
            )
            divider
            infoRow(l10n.infoPairedPeers, "\(hid.pairedDevices.count)")
            divider
            infoRow(l10n.infoAppVersion, updater.currentVersion)
        }
    }

    private func infoRow(_ title: String, _ value: String, valueColor: Color? = nil) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .tracking(-0.05)
                .foregroundStyle(palette.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(valueColor ?? palette.translucentSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
        .padding(.vertical, 12)
    }

    // MARK: - Logs

    private var console: some View {
        let shape = RoundedRectangle(cornerRadius: TastoLayout.sectionRadius, style: .continuous)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(logger.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.category.rawValue)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(logCategoryColor(entry.category))
                            Text(entry.message)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(entry.id)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, minHeight: 340, maxHeight: .infinity)
            .background(palette.consoleFill)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75).allowsHitTesting(false))
            .onChange(of: logger.entries.last?.id, initial: true) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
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
}

private struct SettingsShortcutRow: View {
    let action: HotkeyAction
    @ObservedObject var hotkeys: GlobalHotkeyMonitor
    let paused: Bool
    let l10n: L10n
    let palette: TastoPalette

    private enum Control: Hashable { case record, clear }
    @State private var hovered = false
    @FocusState private var focus: Control?
    @AccessibilityFocusState private var accessibilityFocus: Control?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var binding: ShortcutBinding? { hotkeys.shortcuts[action] }
    private var recording: Bool { hotkeys.recording == action }
    private var highlighted: Bool { hovered || focus != nil || accessibilityFocus != nil }
    private var title: String { l10n.shortcutTitle(action) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: action.command?.symbolName ?? "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.translucentSecondary)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .tracking(-0.05)
                .foregroundStyle(palette.textPrimary)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if binding != nil { clearButton }
                Button {
                    if recording { hotkeys.cancelRecording() }
                    else { hotkeys.beginRecording(action) }
                } label: {
                    recorderLabel.contentShape(Rectangle())
                }
                .disabled(paused)
                .pointerStyle(paused ? nil : .link)
                .focused($focus, equals: .record)
                .accessibilityFocused($accessibilityFocus, equals: .record)
                .accessibilityLabel(title + " " + (recording ? l10n.pressKeys : binding?.compactLabel(using: l10n) ?? l10n.recordShortcut))
                .help(recording ? l10n.shortcutInstructions : l10n.recordShortcut)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .animation(reduceMotion ? nil : TastoMotion.hover, value: highlighted)
        }
        .frame(minHeight: 28)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var clearButton: some View {
        Button {
            hotkeys.clearShortcut(action)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(palette.translucentSecondary)
                .frame(width: 20, height: 20)
                .background(palette.rowSelected, in: Circle())
                // Keep the button in the focus order and fade only its artwork.
                .opacity(highlighted || recording ? 1 : 0)
                .contentShape(Circle())
        }
        .pointerStyle(.link)
        .focused($focus, equals: .clear)
        .accessibilityFocused($accessibilityFocus, equals: .clear)
        .accessibilityLabel(l10n.clearShortcut + " " + title)
        .help(l10n.clearShortcut)
    }

    @ViewBuilder private var recorderLabel: some View {
        if recording {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            Text(l10n.pressKeys)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(palette.accentSoftFill, in: shape)
                .overlay(shape.strokeBorder(palette.accent, lineWidth: 1.25).allowsHitTesting(false))
        } else if let binding {
            HStack(spacing: 4) {
                ForEach(Array(binding.keyTokens(using: l10n).enumerated()), id: \.offset) { _, key in
                    keycap(key)
                }
            }
            .opacity(paused ? 0.55 : 1)
        } else {
            Text(l10n.record)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(paused ? palette.textTertiary : (highlighted ? palette.textPrimary : palette.translucentSecondary))
                .frame(height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(highlighted && !paused ? palette.rowHover : .clear)
                        .padding(.horizontal, -6)
                        .allowsHitTesting(false)
                }
        }
    }

    private func keycap(_ key: ShortcutKeyToken) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let ink: Color = palette.isDark ? .white : .black
        let fill = palette.isDark ? 0.055 : 0.035
        let border = palette.isDark ? 0.16 : 0.14
        let active = highlighted && !paused
        return Group {
            switch key {
            case .text(let value):
                Text(value)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary.opacity(0.86))
                    .offset(y: value == "⌃" ? 1.5 : 0)
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textPrimary.opacity(0.82))
                    .frame(width: 13)
            }
        }
        .padding(.horizontal, 6)
        .frame(minWidth: 24, minHeight: 24, maxHeight: 24)
        .background(ink.opacity(fill + (active ? 0.04 : 0)), in: shape)
        .overlay(shape.strokeBorder(ink.opacity(border + (active ? 0.10 : 0)), lineWidth: 0.75)
            .allowsHitTesting(false))
    }
}

/// The tap consumes recorded presses before AppKit. Without a tap only the key
/// settings window may record, and focus loss immediately disarms both paths.
private struct SettingsWindowBridge: NSViewRepresentable {
    let hotkeys: GlobalHotkeyMonitor

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.hotkeys = hotkeys
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.hotkeys = hotkeys
    }

    final class BridgeView: NSView {
        weak var hotkeys: GlobalHotkeyMonitor?
        private var monitor: Any?
        private var captured = Set<ShortcutTrigger>()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard let newWindow else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(endRecording),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .systemDefined, .flagsChanged]) {
                [weak self] event in
                guard let self, self.window?.isKeyWindow == true, let hotkeys = self.hotkeys,
                      !hotkeys.isTapRunning, hotkeys.recording != nil || !self.captured.isEmpty else { return event }
                return self.consume(event, hotkeys: hotkeys) ? nil : event
            }
        }

        @objc private func endRecording() {
            captured.removeAll()
            hotkeys?.cancelRecording()
        }

        private func consume(_ event: NSEvent, hotkeys: GlobalHotkeyMonitor) -> Bool {
            let trigger: ShortcutTrigger
            let down: Bool
            let repeated: Bool
            switch event.type {
            case .systemDefined:
                guard event.subtype.rawValue == 8, let key = MediaKeyEvent(data1: event.data1) else { return false }
                trigger = .mediaKey(key.command)
                down = key.isDown
                repeated = key.isRepeat
            case .keyDown, .keyUp:
                trigger = .keyboard(event.keyCode)
                down = event.type == .keyDown
                repeated = event.isARepeat
            default:
                return false
            }
            if !down { return captured.remove(trigger) != nil }
            if repeated { return captured.contains(trigger) }
            guard hotkeys.recording != nil else { return false }
            captured.insert(trigger)
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            hotkeys.record(ShortcutBinding(trigger: trigger, modifiers: ShortcutModifiers(flags: flags)))
            return true
        }
    }
}
