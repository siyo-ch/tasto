import Foundation

/// Resolves app copy strictly according to macOS system / per-app preferred language.
enum AppLanguage: Equatable, Sendable {
    case chinese
    case english
    case korean

    static var current: AppLanguage {
        preferred(in: Locale.preferredLanguages)
    }

    // macOS puts any per-app override first. Preserve the English fallback even
    // when another supported language is further down the list.
    static func preferred(in languages: [String]) -> AppLanguage {
        let identifier = (languages.first ?? Locale.autoupdatingCurrent.identifier).lowercased()
        if identifier.hasPrefix("zh") { return .chinese }
        let code = identifier.prefix { $0 != "-" && $0 != "_" }
        return code == "ko" ? .korean : .english
    }

    static func resolve(locale: Locale, preferred: AppLanguage = .current) -> AppLanguage {
        // A formatting region is not a UI language. Only an explicit SwiftUI
        // locale overrides the language selected by the system for this app.
        let isExplicitOverride = locale.identifier != Locale.current.identifier
            && locale.identifier != Locale.autoupdatingCurrent.identifier
        if isExplicitOverride, let code = locale.language.languageCode?.identifier.lowercased() {
            switch code {
            case "zh": return .chinese
            case "ko": return .korean
            default: return .english
            }
        }
        return preferred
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

    private func t(_ zh: String, _ en: String, _ ko: String) -> String {
        switch language {
        case .chinese: zh
        case .english: en
        case .korean: ko
        }
    }

    // MARK: - Header & Toolbar

    var close: String { t("Close", "Close", "닫기") }
    var openMainWindow: String { t("打开 Tasto 主窗口", "Open Tasto Window", "Tasto 창 열기") }
    var showInspectorHelp: String { t("打开设置", "Open Settings", "설정 열기") }
    var addDeviceHelp: String { t("管理设备与蓝牙设置", "Manage Devices & Bluetooth", "기기 및 Bluetooth 설정 관리") }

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
                ? t("已连接 \(connectedCount) 台\u{2003}同步控制", "\(connectedCount) Connected\u{2003}Syncing All", "\(connectedCount)대 연결됨\u{2003}동시 제어 중")
                : t("已连接 \(connectedCount) 台\u{2003}点击切换目标", "\(connectedCount) Connected\u{2003}Click to Switch", "\(connectedCount)대 연결됨\u{2003}클릭하여 전환")
        }
        if connectedCount == 1 {
            return t("我的设备\u{2003}已连接 1 台", "My Devices\u{2003}1 Connected", "나의 기기\u{2003}1대 연결됨")
        }
        if isAnyConnecting { return t("正在连接…", "Connecting…", "연결 중…") }
        if !hasCheckedBluetooth { return t("正在初始化蓝牙…", "Initializing Bluetooth…", "Bluetooth 준비 중…") }
        if !bluetoothPoweredOn { return t("蓝牙未开启", "Bluetooth Off", "Bluetooth 꺼짐") }
        return t("我的设备", "My Devices", "나의 기기")
    }

    var syncAllLabel: String { t("全部同步", "Sync All", "동시 제어") }
    var syncAllHelp: String {
        t("开启后，按钮与全局快捷键同时控制所有已连接设备", "Control all connected devices simultaneously", "연결된 모든 기기를 동시에 제어합니다")
    }
    var menuOtherPairedSection: String { t("其他已配对设备", "Other Paired Devices", "페어링된 다른 기기") }
    var menuPairNewDevice: String { t("配对新设备指引…", "Pair New Device…", "새 기기 페어링…") }
    var menuConnectAll: String { t("连接列表内全部设备", "Connect All Listed Devices", "목록의 모든 기기 연결") }
    var menuDisconnectAll: String { t("断开全部设备", "Disconnect All Devices", "모든 기기 연결 해제") }
    var menuRefreshDevices: String { t("刷新已配对设备", "Refresh Paired Devices", "페어링된 기기 새로 고침") }
    var menuOpenBluetoothSettings: String { t("打开蓝牙设置…", "Open Bluetooth Settings…", "Bluetooth 설정 열기…") }

    // MARK: - Device Rows & States

    var badgeSync: String { t("同步", "Sync", "동시 제어") }
    var badgeActive: String { t("当前", "Active", "선택됨") }

    func deviceSubtitle(state: DeviceConnectionState, latencyMs: Double?, isTargeted: Bool) -> String {
        switch state {
        case .connected:
            if let ms = latencyMs {
                let lat = latencyBadge(ms)
                return isTargeted
                    ? t("已连接\u{2002}\(lat)", "Connected\u{2002}\(lat)", "연결됨\u{2002}\(lat)")
                    : t("在线\u{2002}\(lat)\u{2002}点击切换", "Online\u{2002}\(lat)\u{2002}Click to switch", "온라인\u{2002}\(lat)\u{2002}클릭하여 전환")
            }
            return isTargeted
                ? t("Bluetooth HID\u{2002}已就绪", "Bluetooth HID\u{2002}Ready", "Bluetooth HID\u{2002}준비됨")
                : t("在线\u{2002}点击设为目标", "Online\u{2002}Click to control", "온라인\u{2002}클릭하여 제어")
        case .connecting:
            return t("正在建立连接…", "Connecting…", "연결 중…")
        case .failed(_, requiresAppRestart: true):
            return t("蓝牙状态异常，请重启 Tasto", "Bluetooth stuck, restart Tasto", "Bluetooth 오류, 재시작 필요")
        case .failed:
            return t("连接失败，请检查蓝牙后重试", "Failed, check Bluetooth & retry", "연결 실패, Bluetooth 확인")
        case .disconnected:
            return t("已配对", "Paired", "페어링됨")
        }
    }

    var actionConnect: String { t("连接", "Connect", "연결") }
    var actionConnecting: String { t("连接中…", "Connecting…", "연결 중…") }
    var actionConnected: String { t("已连接", "Connected", "연결됨") }
    var actionDisconnect: String { t("断开", "Disconnect", "연결 해제") }
    var actionPair: String { t("去配对", "Pair", "페어링") }

    // MARK: - Empty State

    var emptyNoDevicesTitle: String { t("未发现已配对设备", "No Paired Devices", "페어링된 기기 없음") }
    var emptyWaitingBluetoothTitle: String { t("等待蓝牙就绪…", "Waiting for Bluetooth…", "Bluetooth 준비 중…") }
    var emptyPairHint: String { t("按下方步骤配对你的 iPhone / iPad / Android", "Follow the steps below to pair your phone or tablet", "아래 단계에 따라 휴대폰이나 태블릿을 페어링하세요") }
    var emptyBluetoothOffHint: String { t("Mac 蓝牙未开启", "Mac Bluetooth is turned off", "Mac의 Bluetooth가 꺼져 있습니다") }
    var emptyRequestingPermission: String { t("正在检测蓝牙状态…", "Checking Bluetooth status…", "Bluetooth 상태 확인 중…") }

    // MARK: - First-Time Pairing Guide

    var pairingGuideTitle: String { t("首次配对指引", "Pair a New Device", "새 기기 페어링") }
    var pairingGuideStep1: String {
        t("打开 Mac「蓝牙设置」并保持页面开启（Mac 才会对外可见）。", "Open Mac Bluetooth Settings and keep it open so this Mac stays discoverable.",
          "다른 기기에서 이 Mac을 찾을 수 있도록 Bluetooth 설정을 열어 두세요")
    }
    func pairingGuideStep2(hostName: String) -> String {
        t("在手机「设置 → 蓝牙」中搜索并配对「\(hostName)」。", "On your phone, open Settings → Bluetooth and pair with “\(hostName)”.",
          "휴대폰의 설정 → Bluetooth에서 ‘\(hostName)’ 항목을 선택해 페어링하세요")
    }
    var pairingGuideAndroidNote: String {
        t("Android（如 vivo / 小米）：配对后在蓝牙详情确认已开启「输入设备」。", "Android: enable “Input device” in this Mac’s Bluetooth details if shown.",
          "Android: 이 Mac의 Bluetooth 세부 정보에 ‘입력 장치’가 보이면 켜세요")
    }
    var pairingGuideStep3: String {
        t("回到 Tasto，新设备会自动出现，点击「连接」即可控制。", "Return to Tasto — the device appears automatically, then click Connect.",
          "Tasto로 돌아와 새 기기가 표시되면 ‘연결’을 클릭하세요")
    }
    func pairingGuideRepairNote(hostName: String) -> String {
        t("此前未开 Tasto 配对过导致连不上？先在手机蓝牙「忽略\(hostName)」，保持 Tasto 运行后重配。", "Paired before installing Tasto and can’t connect? Forget “\(hostName)” on your phone, then re-pair while Tasto is running.",
          "연결되지 않으면 휴대폰의 Bluetooth 설정에서 ‘\(hostName)’ 항목을 지우고 Tasto를 실행한 상태로 다시 페어링하세요")
    }
    var pairingGuideOpenSettings: String { t("打开 Mac 蓝牙设置", "Open Bluetooth Settings", "Bluetooth 설정 열기") }
    var pairingGuideRefresh: String { t("刷新列表", "Refresh", "새로 고침") }
    var restartRequiredHint: String { t("蓝牙连接状态异常，请重启 Tasto 恢复", "Bluetooth session stuck, restart Tasto", "Bluetooth 오류로 Tasto 재시작 필요") }
    var restartRequiredAction: String { t("立即重启", "Restart", "재시작") }
    var pairingFailedHint: String { t("连不上？可能需要重新配对", "Can’t connect? May need re-pairing", "연결되지 않으면 다시 페어링하세요") }
    var pairingFailedAction: String { t("查看指引", "Guide", "안내 보기") }
    var pairingDefaultHostName: String { t("这台 Mac", "this Mac", "이 Mac") }

    // MARK: - Remote Deck

    var remoteStandby: String { t("待机中", "STANDBY", "대기 중") }

    func allConnectedTargetLabel(count: Int) -> String {
        t("全部设备 (\(count))", "All Devices (\(count))", "모든 기기(\(count)대)")
    }

    func commandLabel(_ command: MediaCommand) -> String {
        switch command {
        case .volumeUp: return t("音量 +", "Vol +", "음량 +")
        case .volumeDown: return t("音量 −", "Vol −", "음량 −")
        case .mute: return t("静音", "Mute", "음소거")
        case .playPause: return t("播放 / 暂停", "Play / Pause", "재생 / 일시 정지")
        case .nextTrack: return t("下一曲", "Next", "다음 곡")
        case .previousTrack: return t("上一曲", "Previous", "이전 곡")
        case .stop: return t("停止", "Stop", "정지")
        case .ejectKeyboardToggle: return t("软键盘切换", "Keyboard Toggle", "화면 키보드 표시/숨기기")
        }
    }

    func commandHUDTitle(_ command: MediaCommand) -> String {
        switch command {
        case .volumeUp: return t("音量增加", "Volume Up", "음량 높이기")
        case .volumeDown: return t("音量减小", "Volume Down", "음량 낮추기")
        case .mute: return t("静音", "Mute", "음소거")
        case .playPause: return t("播放 / 暂停", "Play / Pause", "재생 / 일시 정지")
        case .nextTrack: return t("下一曲", "Next Track", "다음 곡")
        case .previousTrack: return t("上一曲", "Previous Track", "이전 곡")
        case .stop: return t("停止", "Stop", "정지")
        case .ejectKeyboardToggle: return t("切换软键盘", "Toggle Keyboard", "화면 키보드 표시/숨기기")
        }
    }

    // MARK: - Hotkey Dock

    var hotkeyTitle: String { t("全局音量快捷键", "Global Volume Shortcut", "전역 음량 단축키") }
    func hotkeyStatus(_ status: GlobalShortcutStatus) -> String {
        switch status {
        case .permissionRequired: t("需要辅助功能权限", "Accessibility required", "손쉬운 사용 권한 필요")
        case .off: t("已关闭", "Off", "꺼짐")
        case .starting: t("正在启用…", "Starting…", "켜는 중…")
        case .unavailable: t("监听启动失败，请重试", "Couldn’t start shortcuts", "단축키를 켤 수 없음")
        case .active: t("已启用", "Active", "켜짐")
        }
    }

    func modifierName(_ modifier: HotkeyModifier) -> String {
        switch modifier {
        case .option: t(modifier.rawValue, modifier.rawValue, "Option(⌥)")
        case .control: t(modifier.rawValue, modifier.rawValue, "Control(⌃)")
        case .controlOption: t(modifier.rawValue, modifier.rawValue, "Control + Option(⌃⌥)")
        }
    }

    var volumeUpKey: String { t("Vol+", "Vol+", "음량+") }
    var volumeDownKey: String { t("Vol−", "Vol−", "음량−") }
    var muteKey: String { t("Mute", "Mute", "음소거") }

    var hotkeyModifierHelp: String { t("点击切换修饰键（Option / Control）", "Change modifier key (Option / Control)", "보조 키 변경(Option / Control)") }
    var accessibilityRequired: String { t("允许 Tasto 监听组合键", "Allow Tasto to detect shortcuts", "Tasto의 단축키 감지 허용") }
    var accessibilityMacOS27Hint: String {
        t("系统设置中可能显示为「设备控制与数据访问」。如果已授权，点上方开关重新检查。", "Look for “Device Control and Data Access” in System Settings. If already enabled, click the switch above to check again.",
          "시스템 설정에서 ‘기기 제어 및 데이터 접근’을 확인하세요\n이미 켜져 있으면 위의 스위치를 클릭해 다시 확인하세요")
    }
    var accessibilityGrant: String { t("去授权", "Grant", "허용") }
    var shortcutRetryHint: String { t("点上方开关重试，或取消启用。", "Click the switch above to retry or cancel activation.", "위의 스위치를 클릭해 다시 시도하거나 취소하세요") }
    var shortcutAccessMissing: String { t("Tasto 仍未获得辅助功能权限", "Tasto still needs access", "Tasto에 손쉬운 사용 권한이 필요합니다") }
    var shortcutAccessRecovery: String {
        t("请在系统设置中允许 Tasto。如果已经打开，请选中 Tasto，点 − 移除，再点 + 添加访达中显示的这份应用。", "Allow Tasto in System Settings. If it’s already on, select Tasto, click − to remove it, then click + to add the copy shown in Finder.",
          "시스템 설정에서 Tasto를 허용하세요\n이미 허용했다면 Tasto를 선택하고 −를 클릭해 제거한 다음 +를 클릭해 Finder에 표시된 앱을 추가하세요")
    }
    var revealTasto: String { t("在访达中显示 Tasto", "Show Tasto in Finder", "Finder에서 Tasto 보기") }
    var cancel: String { t("取消", "Cancel", "취소") }

    // MARK: - Inspector & Settings

    var tabGeneral: String { t("通用", "General", "일반") }
    var tabBluetooth: String { t("蓝牙与 HID", "Bluetooth & HID", "Bluetooth 및 HID") }
    var tabLogs: String { t("连接日志", "Logs", "로그") }
    var generalSubtitle: String { t("管理启动方式、快捷键浮窗、许可证和软件更新", "Manage startup, shortcut feedback, license and updates", "시작 옵션, 단축키 HUD, 라이선스 및 업데이트를 관리합니다") }
    var shortcutsSubtitle: String { t("点击快捷键进行录制", "Click a shortcut to record a new combination", "단축키를 클릭해 새 키 조합을 입력하세요") }
    var bluetoothSubtitle: String { t("设置设备模式并查看本机蓝牙状态", "Choose a device profile and check Bluetooth status", "기기 모드를 선택하고 Bluetooth 상태를 확인하세요") }
    var mediaShortcuts: String { t("媒体与音量", "Media & Volume", "미디어 및 음량") }
    var deviceShortcuts: String { t("设备与工具", "Device & Utility", "기기 및 도구") }
    var tabShortcuts: String { t("快捷键", "Shortcuts", "단축키") }
    var customizeShortcuts: String { t("自定义快捷键…", "Customize Shortcuts…", "단축키 사용자화…") }
    var enableShortcuts: String { t("启用全局快捷键", "Enable Global Shortcuts", "전역 단축키 사용") }
    var record: String { t("录制", "Record", "입력") }
    var recordShortcut: String { t("录制快捷键", "Record Shortcut", "단축키 입력") }
    var clearShortcut: String { t("清除快捷键", "Clear Shortcut", "단축키 지우기") }
    var pressKeys: String { t("请按键…", "Press keys…", "키를 누르세요…") }
    var shortcutHint: String { t("请配合 ⌥ / ⌃ / ⌘ 组合键", "Include ⌥, ⌃, or ⌘", "⌥, ⌃ 또는 ⌘ 키를 함께 누르세요") }
    var shortcutInstructions: String { t("按 Esc 取消，按 Delete 清除", "Esc to cancel, Delete to clear", "Esc로 취소, Delete로 지우기") }
    var resetShortcuts: String { t("恢复默认 (⌥ + 媒体键)", "Reset to Defaults", "기본값으로 복원") }

    func shortcutTitle(_ action: HotkeyAction) -> String {
        switch action {
        case .volumeUp: return t("音量 +", "Volume Up", "음량 높이기")
        case .volumeDown: return t("音量 −", "Volume Down", "음량 낮추기")
        case .cycleTargetDevice: return t("切换受控设备", "Switch Target Device", "제어할 기기 전환")
        default: return action.command.map(commandLabel) ?? ""
        }
    }

    var tabSettings: String { t("偏好设置", "Settings", "설정") }
    var settingsWindowTitle: String { t("Tasto 设置", "Tasto Settings", "Tasto 설정") }

    var hudSettingTitle: String { t("快捷键浮窗 HUD", "Shortcut HUD Overlay", "단축키 HUD") }
    var hudSettingSubtitle: String { t("按键时在屏幕下方轻提示", "Floating pill on key press", "키를 누르면 화면 하단에 표시됩니다") }
    var hudPreview: String { t("预览", "Preview", "미리보기") }

    var launchAtLoginTitle: String { t("登录时启动", "Launch at Login", "로그인 시 열기") }
    var launchAtLoginSubtitle: String { t("登录后自动在后台运行", "Start in the background when you log in", "로그인하면 백그라운드에서 실행됩니다") }
    var launchAtLoginNeedsApproval: String { t("需在系统「登录项」中允许", "Approve in System Settings → Login Items", "시스템 설정 → 로그인 항목에서 허용하세요") }
    var launchAtLoginOpenSettings: String { t("去允许", "Approve", "허용") }
    var launchAtLoginMoveToAppsHint: String { t("请先将 Tasto 移至「应用程序」文件夹", "Move Tasto to Applications first", "먼저 Tasto를 응용 프로그램 폴더로 옮기세요") }

    var showInMenuBarTitle: String { t("在菜单栏显示", "Show in Menu Bar", "메뉴 막대에서 보기") }
    var showInMenuBarSubtitle: String {
        t("隐藏图标后，快捷键和 HUD 仍可正常使用\n从「聚焦搜索」或「应用程序」重新打开 Tasto 即可唤回窗口",
          "Shortcuts and the HUD still work when the icon is hidden\nReopen Tasto from Spotlight or Applications to bring back the window",
          "아이콘을 숨겨도 단축키와 HUD는 계속 작동합니다\n창을 다시 보려면 Spotlight 또는 응용 프로그램에서 Tasto를 여세요")
    }

    // MARK: - License

    var licenseTitle: String { t("许可证", "License", "라이선스") }
    var unlock: String { t("解锁", "Unlock", "잠금 해제") }
    var trialEnded: String { t("5 个实际使用日免费试用已结束", "Your 5 days of free use have ended", "5일 무료 체험이 종료되었습니다") }
    var shortcutsPaused: String { t("已暂停，按键由 Mac 处理", "Keys control this Mac", "키 입력은 이 Mac에 적용됩니다") }
    var enterKey: String { t("输入激活码", "Enter License Key", "라이선스 키 입력") }
    var buyKey: String { t("购买激活码", "Buy a License", "라이선스 구입") }
    var activate: String { t("激活", "Activate", "활성화") }
    var activating: String { t("正在激活…", "Activating…", "활성화 중…") }
    var deactivate: String { t("解绑此 Mac", "Deactivate This Mac", "이 Mac에서 비활성화") }
    var deactivating: String { t("正在解绑…", "Deactivating…", "비활성화 중…") }
    var keyPlaceholder: String { t("粘贴激活码", "Paste your license key", "라이선스 키 붙여넣기") }
    var pasteKey: String { t("粘贴", "Paste", "붙여넣기") }
    var licenseTerms: String {
        t("$5.99 一次买断，可用于 3 台个人 Mac。激活后可永久离线使用，换机前在此解绑。",
          "Pay $5.99 once for up to 3 personal Macs. Use Tasto offline forever after activation. Deactivate here before switching Macs.",
          "$5.99를 한 번만 결제하면 개인용 Mac 최대 3대에서 사용할 수 있습니다\n활성화하면 오프라인에서도 계속 쓸 수 있습니다. Mac을 바꾸기 전에 여기서 비활성화하세요")
    }
    var activationHint: String {
        t("激活时会将激活码和这台 Mac 的名称发送给 Creem。激活后无需联网验证。",
          "Tasto sends your key and this Mac’s name to Creem once for activation. No further checks are required.",
          "활성화할 때 라이선스 키와 이 Mac의 이름을 Creem에 한 번 전송합니다\n이후에는 인터넷 연결이 필요하지 않습니다")
    }
    var trialHint: String {
        t("成功发送遥控指令才算使用一天，同一天不限次数。",
          "Only days when you send a command successfully count toward your trial.",
          "명령을 성공적으로 보낸 날만 체험 기간에 포함됩니다")
    }
    var sourceUpdates: String { t("源码构建不连接官方更新源", "Source builds skip the official update feed", "소스 빌드에서는 공식 업데이트를 확인하지 않습니다") }
    var trialUpdates: String { t("激活前仅支持手动检查更新", "Until activation, update checks are manual only", "활성화 전에는 업데이트를 수동으로만 확인할 수 있습니다") }

    func trialBadge(remaining: Int, lastDay: Bool) -> String {
        if lastDay { return t("最后试用日", "Last trial day", "체험 마지막 날") }
        return t("还可试用 \(remaining) 天", remaining == 1 ? "1 day left" : "\(remaining) days left", "체험 \(remaining)일 남음")
    }

    func licenseState(_ status: LicenseStatus) -> String {
        switch status {
        case .openSourceBuild: t("开源源码构建，无试用限制", "Open-source build with unlimited use", "오픈 소스 빌드로 사용 기간 제한 없음")
        case .legacyComplimentary: t("早期支持者永久授权", "Lifetime access for early supporters", "초기 사용자 평생 라이선스")
        case .activated(let masked): t("已激活，终身买断  \(masked)", "Lifetime license activated  \(masked)", "평생 라이선스 활성화됨  \(masked)")
        case .trialExpired: trialEnded
        case .trial(let remaining, let lastDay):
            lastDay ? t("今天是最后一个试用日，午夜结束", "Last day of free use until midnight", "오늘이 무료 체험 마지막 날이며 자정에 종료됩니다")
                : t("试用剩余 \(remaining) 个使用日", remaining == 1 ? "1 free day of use left" : "\(remaining) free days of use left", "무료 체험 \(remaining)일 남음")
        }
    }

    func licenseError(_ error: LicenseFailure) -> String {
        switch error {
        case .configuration:
            t("此版本缺少有效的许可证配置，请重新下载官方版。", "License configuration is invalid. Download the official app again.",
              "라이선스 설정이 올바르지 않습니다\n공식 앱을 다시 다운로드하세요")
        case .offline:
            t("无法连接激活服务，请检查网络后重试。", "Can’t connect to the license service. Check your connection and retry.",
              "라이선스 서버에 연결할 수 없습니다\n네트워크 연결을 확인한 후 다시 시도하세요")
        case .invalidKey:
            t("激活码无效，请核对后重试。", "Invalid license key. Check the key and try again.",
              "유효하지 않은 라이선스 키입니다\n키를 확인한 후 다시 시도하세요")
        case .deviceLimit:
            t("已激活 3 台 Mac。请在旧 Mac 的设置中解绑，或联系 contact@siyo.my。",
              "All 3 Macs are in use. Deactivate an old Mac in Settings or email contact@siyo.my.",
              "이미 Mac 3대에서 사용 중입니다\n기존 Mac의 Tasto에서 비활성화하거나 contact@siyo.my로 문의하세요")
        case .wrongProduct:
            t("此激活码不适用于 Tasto，请检查购买邮件。", "This key is for another product. Check your Tasto purchase email.",
              "다른 제품의 라이선스 키입니다\nTasto 구입 시 받은 이메일을 확인하세요")
        case .service:
            t("激活服务暂时不可用，请稍后重试。", "The license service is unavailable. Please try again later.",
              "현재 라이선스 서비스를 사용할 수 없습니다\n잠시 후 다시 시도하세요")
        }
    }

    var buildLabel: String { t("Build", "Build", "빌드") }
    var updatesTitle: String { t("软件更新", "Software Updates", "소프트웨어 업데이트") }
    var updatesAutoSubtitle: String { t("自动检查更新", "Automatically check for updates", "자동으로 업데이트 확인") }
    var updatesCheckAction: String { t("检查更新…", "Check for Updates…", "업데이트 확인…") }

    func updateVersionLabel(_ version: String) -> String {
        let number = version.hasPrefix("v") || version.hasPrefix("V") ? version.dropFirst() : version[...]
        return "v\(number)"
    }

    func updateBannerTitle(version: String) -> String {
        let label = updateVersionLabel(version)
        return t("发现 Tasto \(label)", "Tasto \(label) available", "Tasto \(label) 업데이트 사용 가능")
    }

    func installUpdateHelp(version: String) -> String {
        let label = updateVersionLabel(version)
        return t("更新到 Tasto \(label)", "Update to Tasto \(label)", "Tasto \(label) 버전으로 업데이트")
    }

    var dismissUpdate: String { t("忽略此版本", "Dismiss this version", "이 버전 건너뛰기") }

    var hidProfileTitle: String { t("HID 设备模式", "HID Profile", "HID 기기 모드") }
    var hidProfileRemote: String { t("遥控器（推荐）", "Remote (Default)", "리모컨(기본값)") }
    var hidProfileKeyboard: String { t("键盘 CoD", "Keyboard CoD", "키보드 CoD") }

    var hidProfileHint: String {
        t("遥控器模式保留屏幕键盘。切换模式会断开当前连接。", "Remote keeps the on-screen keyboard available. Changing profiles disconnects active devices.",
          "리모컨 모드에서는 화면 키보드를 사용할 수 있습니다\n모드를 변경하면 연결된 모든 기기의 연결이 해제됩니다")
    }
    var chipSoftKeyboard: String { t("软键盘", "Soft Keyboard", "화면 키보드") }
    var chipSoftKeyboardSent: String { t("已发送", "Sent", "전송됨") }
    var chipSoftKeyboardHelp: String {
        t("向已连接设备发送软键盘显示/隐藏指令（iOS/iPadOS）", "Toggle on-screen keyboard on the connected iOS/iPadOS device",
          "연결된 iOS 또는 iPadOS 기기의 화면 키보드를 표시하거나 숨깁니다")
    }
    var chipSoftKeyboardDisabledHelp: String {
        t("请先连接一台设备后再切换软键盘", "Connect a device first to toggle its on-screen keyboard",
          "화면 키보드를 표시하거나 숨기려면 먼저 기기를 연결하세요")
    }
    var chipRefresh: String { t("刷新设备", "Refresh", "새로 고침") }
    var chipRefreshed: String { t("已刷新", "Updated", "새로 고침 완료") }
    var chipRefreshHelp: String {
        t("重新扫描已配对的经典蓝牙设备与本机状态", "Rescan paired Classic Bluetooth devices and host status",
          "페어링된 Classic Bluetooth 기기와 이 Mac의 상태를 다시 확인합니다")
    }
    var chipBluetooth: String { t("蓝牙设置", "Bluetooth", "Bluetooth 설정") }
    var chipBluetoothHelp: String {
        t("打开 macOS 系统蓝牙设置以配对新设备", "Open macOS Bluetooth Settings to pair a new device",
          "새 기기를 페어링하려면 macOS의 Bluetooth 설정을 여세요")
    }

    var logsHeader: String { t("实时蓝牙与快捷键事件", "Bluetooth & Shortcut Events", "Bluetooth 및 단축키 이벤트") }
    var logsCopy: String { t("复制", "Copy", "복사") }
    var logsCopied: String { t("已复制", "Copied", "복사됨") }
    var logsClear: String { t("清空", "Clear", "지우기") }

    func sidebarVersionLabel(_ version: String) -> String {
        t("版本 \(version)", "Version \(version)", "버전 \(version)")
    }
    var noHCIController: String { t("(No HCI Controller)", "(No HCI Controller)", "(HCI 컨트롤러 없음)") }
    var unknownMac: String { t("Unknown Mac", "Unknown Mac", "알 수 없는 Mac") }
    var infoHostName: String { t("本机蓝牙名称", "Host Name", "이 Mac의 이름") }
    var infoHIDService: String { t("HID 服务状态", "HID Service", "HID 서비스") }
    func infoHIDActive(psm: UInt16) -> String {
        let hex = String(format: "0x%04X", psm)
        return t("已发布 (PSM \(hex))", "Active (PSM \(hex))", "활성 상태(PSM \(hex))")
    }
    var infoHIDInactive: String { t("未发布", "Inactive", "비활성 상태") }
    var infoPairedPeers: String { t("已配对设备", "Paired Devices", "페어링된 기기") }
    var infoAppVersion: String { t("应用版本", "Version", "버전") }

    // MARK: - Floating HUD

    var hudConnecting: String { t("正在连接…", "Connecting…", "연결 중…") }
    var hudDisconnectedTitle: String { t("未连接设备", "No Device Connected", "연결된 기기 없음") }
    var hudDisconnectedSubtitle: String { t("请在 Tasto 中选择并连接设备", "Connect a device in Tasto", "Tasto에서 기기를 연결하세요") }
}
