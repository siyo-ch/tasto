import Foundation

/// Resolves app copy strictly according to macOS system / per-app preferred language.
/// Supports Simplified/Traditional Chinese (`zh*`) and English (default fallback).
enum AppLanguage: Equatable, Sendable {
    case chinese
    case english

    static var current: AppLanguage {
        let preferred = Locale.preferredLanguages.first
            ?? Locale.autoupdatingCurrent.identifier
        return preferred.lowercased().hasPrefix("zh") ? .chinese : .english
    }

    static func resolve(locale: Locale) -> AppLanguage {
        // Respect explicit SwiftUI `.environment(\.locale, ...)` overrides (e.g. previews / tests),
        // while relying on `Locale.preferredLanguages` at runtime because macOS separates UI language
        // (`AppleLanguages`) from formatting region (`Locale.current`).
        let isExplicitOverride = locale.identifier != Locale.current.identifier
            && locale.identifier != Locale.autoupdatingCurrent.identifier
        if isExplicitOverride, let code = locale.language.languageCode?.identifier.lowercased() {
            return code == "zh" ? .chinese : .english
        }
        return current
    }
}

struct L10n: Sendable {
    let language: AppLanguage

    init(locale: Locale = .autoupdatingCurrent) {
        self.language = AppLanguage.resolve(locale: locale)
    }

    init(language: AppLanguage) {
        self.language = language
    }

    var isChinese: Bool { language == .chinese }

    private func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    // MARK: - Header & Toolbar

    var showInspectorHelp: String { t("打开设置", "Open Settings") }
    var openWindowHelp: String { t("打开独立窗口", "Open Window") }
    var quitAppHelp: String { t("退出 Tasto", "Quit Tasto") }
    var addDeviceHelp: String { t("管理设备与蓝牙设置", "Manage Devices & Bluetooth") }

    func latencyBadge(_ ms: Double) -> String {
        let rounded = Int(max(1, ms.rounded()))
        return "\(rounded)\u{00A0}ms"
    }

    // MARK: - Device Section Header & Menu

    func stageHeaderTitle(
        connectedCount: Int,
        isBroadcastActive: Bool,
        isAnyConnecting: Bool,
        hasCheckedBluetooth: Bool,
        bluetoothPoweredOn: Bool
    ) -> String {
        if connectedCount >= 2 {
            return isBroadcastActive
                ? t("已连接 \(connectedCount) 台 · 同步控制", "\(connectedCount) Connected · Syncing All")
                : t("已连接 \(connectedCount) 台 · 点击切换目标", "\(connectedCount) Connected · Click to Switch")
        }
        if connectedCount == 1 {
            return t("我的设备 · 已连接 1 台", "My Devices · 1 Connected")
        }
        if isAnyConnecting { return t("正在连接…", "Connecting…") }
        if !hasCheckedBluetooth { return t("正在初始化蓝牙…", "Initializing Bluetooth…") }
        if !bluetoothPoweredOn { return t("蓝牙未开启", "Bluetooth Off") }
        return t("我的设备", "My Devices")
    }

    var syncAllLabel: String { t("全部同步", "Sync All") }
    var syncAllHelp: String {
        t("开启后，按钮与全局快捷键同时控制所有已连接设备", "Control all connected devices simultaneously")
    }
    var menuOtherPairedSection: String { t("其他已配对设备", "Other Paired Devices") }
    var menuPairNewDevice: String { t("配对新设备指引…", "Pair New Device…") }
    var menuConnectAll: String { t("连接列表内全部设备", "Connect All Listed Devices") }
    var menuDisconnectAll: String { t("断开全部设备", "Disconnect All Devices") }
    var menuRefreshDevices: String { t("刷新已配对设备", "Refresh Paired Devices") }
    var menuOpenBluetoothSettings: String { t("打开蓝牙设置…", "Open Bluetooth Settings…") }

    // MARK: - Device Rows & States

    var badgeSync: String { t("同步", "Sync") }
    var badgeActive: String { t("当前", "Active") }

    func deviceSubtitle(state: DeviceConnectionState, latencyMs: Double?, isTargeted: Bool) -> String {
        switch state {
        case .connected:
            if let ms = latencyMs {
                let lat = latencyBadge(ms)
                return isTargeted
                    ? t("已连接 · \(lat)", "Connected · \(lat)")
                    : t("在线 · \(lat) · 点击切换", "Online · \(lat) · Click to switch")
            }
            return isTargeted
                ? t("Bluetooth HID · 已就绪", "Bluetooth HID · Ready")
                : t("在线 · 点击设为目标", "Online · Click to control")
        case .connecting:
            return t("正在建立连接…", "Connecting…")
        case .failed(_, requiresAppRestart: true):
            return t("蓝牙状态异常 · 请重启 Tasto", "Bluetooth stuck · Restart Tasto")
        case .failed:
            return t("连接失败 · 请检查蓝牙后重试", "Failed · Check Bluetooth & retry")
        case .disconnected:
            return t("已配对", "Paired")
        }
    }

    var actionConnect: String { t("连接", "Connect") }
    var actionConnecting: String { t("连接中…", "Connecting…") }
    var actionConnected: String { t("已连接", "Connected") }
    var actionDisconnect: String { t("断开", "Disconnect") }
    var actionPair: String { t("去配对", "Pair") }

    // MARK: - Empty State

    var emptyNoDevicesTitle: String { t("未发现已配对设备", "No Paired Devices") }
    var emptyWaitingBluetoothTitle: String { t("等待蓝牙就绪…", "Waiting for Bluetooth…") }
    var emptyPairHint: String { t("按下方步骤配对你的 iPhone / iPad / Android", "Follow the steps below to pair your phone or tablet") }
    var emptyBluetoothOffHint: String { t("Mac 蓝牙未开启", "Mac Bluetooth is turned off") }
    var emptyRequestingPermission: String { t("正在检测蓝牙状态…", "Checking Bluetooth status…") }

    // MARK: - First-Time Pairing Guide

    var pairingGuideTitle: String { t("首次配对指引", "Pair a New Device") }
    var pairingGuideStep1: String {
        t("打开 Mac「蓝牙设置」并保持页面开启（Mac 才会对外可见）。", "Open Mac Bluetooth Settings and keep it open so this Mac stays discoverable.")
    }
    func pairingGuideStep2(hostName: String) -> String {
        t("在手机「设置 → 蓝牙」中搜索并配对「\(hostName)」。", "On your phone, open Settings → Bluetooth and pair with “\(hostName)”.")
    }
    var pairingGuideAndroidNote: String {
        t("Android（如 vivo / 小米）：配对后在蓝牙详情确认已开启「输入设备」。", "Android: enable “Input device” in this Mac’s Bluetooth details if shown.")
    }
    var pairingGuideStep3: String {
        t("回到 Tasto，新设备会自动出现，点击「连接」即可控制。", "Return to Tasto — the device appears automatically, then click Connect.")
    }
    func pairingGuideRepairNote(hostName: String) -> String {
        t("此前未开 Tasto 配对过导致连不上？先在手机蓝牙「忽略\(hostName)」，保持 Tasto 运行后重配。", "Paired before installing Tasto and can’t connect? Forget “\(hostName)” on your phone, then re-pair while Tasto is running.")
    }
    var pairingGuideOpenSettings: String { t("打开 Mac 蓝牙设置", "Open Bluetooth Settings") }
    var pairingGuideRefresh: String { t("刷新列表", "Refresh") }
    var restartRequiredHint: String { t("蓝牙连接状态异常，请重启 Tasto 恢复", "Bluetooth session stuck · Restart Tasto") }
    var restartRequiredAction: String { t("立即重启", "Restart") }
    var pairingFailedHint: String { t("连不上？可能需要重新配对", "Can’t connect? May need re-pairing") }
    var pairingFailedAction: String { t("查看指引", "Guide") }
    var pairingDefaultHostName: String { t("这台 Mac", "this Mac") }

    // MARK: - Remote Deck

    var remoteStandby: String { t("待机中", "STANDBY") }

    func allConnectedTargetLabel(count: Int) -> String {
        t("全部设备 (\(count))", "All Devices (\(count))")
    }

    func commandLabel(_ command: MediaCommand) -> String {
        switch command {
        case .volumeUp: return t("音量 +", "Vol +")
        case .volumeDown: return t("音量 −", "Vol −")
        case .mute: return t("静音", "Mute")
        case .playPause: return t("播放 / 暂停", "Play / Pause")
        case .nextTrack: return t("下一曲", "Next")
        case .previousTrack: return t("上一曲", "Previous")
        case .stop: return t("停止", "Stop")
        case .ejectKeyboardToggle: return t("软键盘切换", "Keyboard Toggle")
        }
    }

    func commandHUDTitle(_ command: MediaCommand) -> String {
        switch command {
        case .volumeUp: return t("音量增加", "Volume Up")
        case .volumeDown: return t("音量减小", "Volume Down")
        case .mute: return t("静音", "Mute")
        case .playPause: return t("播放 / 暂停", "Play / Pause")
        case .nextTrack: return t("下一曲", "Next Track")
        case .previousTrack: return t("上一曲", "Previous Track")
        case .stop: return t("停止", "Stop")
        case .ejectKeyboardToggle: return t("切换软键盘", "Toggle Keyboard")
        }
    }

    // MARK: - Hotkey Dock

    var hotkeyTitle: String { t("全局音量快捷键", "Global Volume Shortcut") }
    func hotkeyStatus(_ status: GlobalShortcutStatus) -> String {
        switch status {
        case .permissionRequired: t("需要辅助功能权限", "Accessibility required")
        case .off: t("已关闭", "Off")
        case .starting: t("正在启用…", "Starting…")
        case .unavailable: t("监听启动失败，请重试", "Couldn’t start shortcuts")
        case .active: t("已启用", "Active")
        }
    }

    var hotkeyModifierHelp: String { t("点击切换修饰键（Option / Control）", "Change modifier key (Option / Control)") }
    var accessibilityRequired: String { t("允许 Tasto 监听组合键", "Allow Tasto to detect shortcuts") }
    var accessibilityMacOS27Hint: String {
        t("系统设置中可能显示为「设备控制与数据访问」。如果已授权，点上方开关重新检查。", "Look for “Device Control and Data Access” in System Settings. If already enabled, click the switch above to check again.")
    }
    var accessibilityGrant: String { t("去授权", "Grant") }
    var shortcutRetryHint: String { t("点上方开关重试，或取消启用。", "Click the switch above to retry or cancel activation.") }
    var shortcutAccessMissing: String { t("Tasto 仍未获得辅助功能权限", "Tasto still needs access") }
    var shortcutAccessRecovery: String {
        t("请在系统设置中允许 Tasto。如果已经打开，请选中 Tasto，点 − 移除，再点 + 添加访达中显示的这份应用。", "Allow Tasto in System Settings. If it’s already on, select Tasto, click − to remove it, then click + to add the copy shown in Finder.")
    }
    var revealTasto: String { t("在访达中显示 Tasto", "Show Tasto in Finder") }
    var cancel: String { t("取消", "Cancel") }

    // MARK: - Inspector & Settings

    var tabGeneral: String { t("通用", "General") }
    var tabBluetooth: String { t("蓝牙与 HID", "Bluetooth & HID") }
    var tabLogs: String { t("连接日志", "Logs") }
    var generalSubtitle: String { t("管理启动方式、快捷键浮窗和软件更新", "Manage startup, shortcut feedback and updates") }
    var shortcutsSubtitle: String { t("点击快捷键进行录制", "Click a shortcut to record a new combination") }
    var bluetoothSubtitle: String { t("设置设备模式并查看本机蓝牙状态", "Choose a device profile and check Bluetooth status") }
    var mediaShortcuts: String { t("媒体与音量", "Media & Volume") }
    var deviceShortcuts: String { t("设备与工具", "Device & Utility") }
    var tabShortcuts: String { t("快捷键", "Shortcuts") }
    var customizeShortcuts: String { t("自定义快捷键…", "Customize Shortcuts…") }
    var enableShortcuts: String { t("启用全局快捷键", "Enable Global Shortcuts") }
    var recordShortcut: String { t("录制快捷键", "Record Shortcut") }
    var clearShortcut: String { t("清除快捷键", "Clear Shortcut") }
    var pressKeys: String { t("请按键…", "Press keys…") }
    var shortcutHint: String { t("请配合 ⌥ / ⌃ / ⌘ 组合键", "Include ⌥, ⌃, or ⌘") }
    var shortcutInstructions: String { t("按 Esc 取消，按 Delete 清除", "Esc to cancel, Delete to clear") }
    var resetShortcuts: String { t("恢复默认 (⌥ + 媒体键)", "Reset to Defaults") }

    func shortcutTitle(_ action: HotkeyAction) -> String {
        switch action {
        case .volumeUp: return t("音量 +", "Volume Up")
        case .volumeDown: return t("音量 −", "Volume Down")
        case .cycleTargetDevice: return t("切换受控设备", "Switch Target Device")
        default: return action.command.map(commandLabel) ?? ""
        }
    }

    var tabSettings: String { t("偏好设置", "Settings") }
    var settingsWindowTitle: String { t("Tasto 设置", "Tasto Settings") }

    var hudSettingTitle: String { t("快捷键浮窗 HUD", "Shortcut HUD Overlay") }
    var hudSettingSubtitle: String { t("按键时在屏幕下方轻提示", "Floating pill on key press") }
    var hudPreview: String { t("预览", "Preview") }

    var launchAtLoginTitle: String { t("登录时启动", "Launch at Login") }
    var launchAtLoginSubtitle: String { t("开机自动在菜单栏运行", "Start automatically in menu bar") }
    var launchAtLoginNeedsApproval: String { t("需在系统「登录项」中允许", "Approve in System Settings → Login Items") }
    var launchAtLoginOpenSettings: String { t("去允许", "Approve") }
    var launchAtLoginMoveToAppsHint: String { t("请先将 Tasto 移至「应用程序」文件夹", "Move Tasto to Applications first") }

    var updatesTitle: String { t("软件更新", "Software Updates") }
    var updatesAutoSubtitle: String { t("自动检查更新", "Automatically check for updates") }
    var updatesChecking: String { t("正在检查…", "Checking…") }
    var updatesUpToDate: String { t("已是最新版本", "Up to date") }
    var updatesFailed: String { t("检查失败，请稍后重试", "Check failed, try again later") }
    func updatesAvailableSubtitle(version: String) -> String { t("发现新版本 v\(version)", "v\(version) available") }
    var updatesCheckAction: String { t("检查", "Check") }
    var updatesDownloadAction: String { t("去下载", "Download") }
    func updateBannerTitle(version: String) -> String { t("新版本 v\(version) 已发布", "Tasto v\(version) is available") }
    var updateBannerSubtitle: String { t("前往 Creem 客户中心免费下载覆盖升级", "Download free update from Creem Customer Portal") }
    var updateBannerDismissHelp: String { t("忽略此版本提醒", "Dismiss update notice") }

    var hidProfileTitle: String { t("HID 设备模式", "HID Profile") }
    var hidProfileRemote: String { t("遥控器（推荐）", "Remote (Default)") }
    var hidProfileKeyboard: String { t("键盘 CoD", "Keyboard CoD") }

    var hidProfileHint: String {
        t("遥控器模式保留屏幕键盘。切换模式会断开当前连接。", "Remote keeps the on-screen keyboard available. Changing profiles disconnects active devices.")
    }
    var chipSoftKeyboard: String { t("软键盘", "Soft Keyboard") }
    var chipSoftKeyboardSent: String { t("已发送", "Sent") }
    var chipSoftKeyboardHelp: String {
        t("向已连接设备发送软键盘显示/隐藏指令（iOS/iPadOS）", "Toggle on-screen keyboard on the connected iOS/iPadOS device")
    }
    var chipSoftKeyboardDisabledHelp: String {
        t("请先连接一台设备后再切换软键盘", "Connect a device first to toggle its on-screen keyboard")
    }
    var chipRefresh: String { t("刷新设备", "Refresh") }
    var chipRefreshed: String { t("已刷新", "Updated") }
    var chipRefreshHelp: String {
        t("重新扫描已配对的经典蓝牙设备与本机状态", "Rescan paired Classic Bluetooth devices and host status")
    }
    var chipBluetooth: String { t("蓝牙设置", "Bluetooth") }
    var chipBluetoothHelp: String {
        t("打开 macOS 系统蓝牙设置以配对新设备", "Open macOS Bluetooth Settings to pair a new device")
    }

    var logsHeader: String { t("实时蓝牙与快捷键事件", "Bluetooth & Shortcut Events") }
    var logsCopy: String { t("复制", "Copy") }
    var logsCopied: String { t("已复制", "Copied") }
    var logsClear: String { t("清空", "Clear") }

    func sidebarVersionLabel(_ version: String) -> String {
        t("版本 \(version)", "Version \(version)")
    }
    var infoHostName: String { t("本机蓝牙名称", "Host Name") }
    var infoHIDService: String { t("HID 服务状态", "HID Service") }
    func infoHIDActive(psm: UInt16) -> String {
        let hex = String(format: "0x%04X", psm)
        return t("已发布 (PSM \(hex))", "Active (PSM \(hex))")
    }
    var infoHIDInactive: String { t("未发布", "Inactive") }
    var infoPairedPeers: String { t("已配对设备", "Paired Devices") }
    var infoAppVersion: String { t("应用版本", "Version") }

    // MARK: - Floating HUD

    var hudConnecting: String { t("正在连接…", "Connecting…") }
    var hudDisconnectedTitle: String { t("未连接设备", "No Device Connected") }
    var hudDisconnectedSubtitle: String { t("请在 Tasto 中选择并连接设备", "Connect a device in Tasto") }
}
