import Foundation
import XCTest
@testable import Tasto

final class LocalizationTests: XCTestCase {
    func testPreferredLanguageAndExplicitLocale() {
        for code in ["ko", "ko-KR", "ko_KR", "ko-Kore-KR"] {
            XCTAssertEqual(AppLanguage.preferred(in: [code]), .korean)
            XCTAssertEqual(L10n(locale: Locale(identifier: code)).tabGeneral, "일반")
        }
        for code in ["zh", "zh-Hans", "zh-Hant-TW"] {
            XCTAssertEqual(AppLanguage.preferred(in: [code, "ko"]), .chinese)
            XCTAssertEqual(L10n(locale: Locale(identifier: code)).tabGeneral, "通用")
        }
        for code in ["ja", "en-GB", "fr", "kok-IN"] {
            XCTAssertEqual(AppLanguage.preferred(in: [code, "ko"]), .english)
            XCTAssertEqual(L10n(locale: Locale(identifier: code)).tabGeneral, "General")
        }
    }

    func testPerAppPreferenceTakesPriorityOverFormattingRegion() {
        // macOS prepends the per-app language to Locale.preferredLanguages.
        let preferred = AppLanguage.preferred(in: ["ko-KR", "en", "zh-Hans"])
        XCTAssertEqual(AppLanguage.resolve(locale: .current, preferred: preferred), .korean)
        XCTAssertEqual(AppLanguage.resolve(locale: .autoupdatingCurrent, preferred: preferred), .korean)
        XCTAssertEqual(AppLanguage.resolve(locale: Locale(identifier: "ja"), preferred: preferred), .english)
        XCTAssertEqual(L10n().language, AppLanguage.preferred(in: Locale.preferredLanguages))
    }

    func testKoreanTrialActivationAndUpdates() {
        let l = L10n(language: .korean)
        XCTAssertEqual(l.trialBadge(remaining: 1, lastDay: true), "체험 마지막 날")
        XCTAssertTrue(l.licenseState(.trial(remaining: 1, lastDay: true)).contains("자정"))
        XCTAssertTrue(l.licenseError(.invalidKey).contains("라이선스 키"))
        XCTAssertTrue(l.licenseError(.offline).contains("네트워크"))
        XCTAssertTrue(l.licenseError(.service).contains("다시 시도"))
        XCTAssertEqual(l.updatesCheckAction, "업데이트 확인…")
        XCTAssertEqual(l.updateBannerTitle(version: "v1.2.0"), "Tasto v1.2.0 업데이트 사용 가능")
        XCTAssertEqual(l.installUpdateHelp(version: "1.2.0"), "Tasto v1.2.0 버전으로 업데이트")
        XCTAssertEqual(l.dismissUpdate, "이 버전 건너뛰기")
    }

    func testKoreanBluetoothPermission() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: resources.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let info = try plist("Info.plist")
        let languages = try XCTUnwrap(info["CFBundleLocalizations"] as? [String])
        XCTAssertEqual(Bundle.preferredLocalizations(from: languages, forPreferences: ["ko-KR"]).first, "ko")
        let strings = try plist("ko.lproj/InfoPlist.strings")
        let description = try XCTUnwrap(strings["NSBluetoothAlwaysUsageDescription"] as? String)
        XCTAssertTrue(description.contains("Bluetooth HID"))
        XCTAssertTrue(description.contains("음량"))
        XCTAssertTrue(description.contains("미디어 재생"))
        XCTAssertTrue(description.hasSuffix("."))
    }

    func testModifierNamesAndKeycapsOnlyLocalizeForKorean() {
        for language in [AppLanguage.chinese, .english, .korean] {
            let l = L10n(language: language)
            let korean = language == .korean
            XCTAssertEqual(l.close, korean ? "닫기" : "Close")
            XCTAssertEqual(l.modifierName(.option), korean ? "Option(⌥)" : "Option (⌥)")
            XCTAssertEqual(l.modifierName(.control), korean ? "Control(⌃)" : "Control (⌃)")
            XCTAssertEqual(l.modifierName(.controlOption), korean ? "Control + Option(⌃⌥)" : "Control + Option (⌃⌥)")
            let table = ShortcutTable(preset: .option)
            XCTAssertEqual(table[.volumeUp]?.compactLabel(using: l), korean ? "⌥음량+" : "⌥Vol+")
            XCTAssertEqual(table[.volumeDown]?.compactLabel(using: l), korean ? "⌥음량−" : "⌥Vol−")
            XCTAssertEqual(table[.mute]?.compactLabel(using: l), korean ? "⌥음소거" : "⌥Mute")
        }
    }

    func testKoreanCopyAndSubstitutions() {
        let en = samples(L10n(language: .english))
        let ko = samples(L10n(language: .korean))
        XCTAssertEqual(en.count, ko.count)
        // Include numbers and distinctive fixture values to catch dropped or repeated arguments.
        let values = #/0xABCD|[0-9]+|DEVICE_NAME|MASKED_KEY|RELEASE/#
        for (original, translation) in zip(en, ko) {
            XCTAssertFalse(translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, original)
            // macOS uses the English key names in Korean. Their exact labels are tested above.
            if !HotkeyModifier.allCases.contains(where: { $0.rawValue == original }) {
                XCTAssertNotNil(translation.firstMatch(of: #/[가-힣]/#), original)
            }
            XCTAssertFalse(translation.hasSuffix("."), original)
            XCTAssertEqual(original.matches(of: values).map(\.output),
                           translation.matches(of: values).map(\.output), original)
        }
    }

    private func samples(_ l: L10n) -> [String] {
        func header(_ count: Int, sync: Bool = false, connecting: Bool = false,
                    checked: Bool = true, powered: Bool = true) -> String {
            l.stageHeaderTitle(connectedCount: count, isBroadcastActive: sync, isAnyConnecting: connecting,
                               hasCheckedBluetooth: checked, bluetoothPoweredOn: powered)
        }
        var result = [
            l.close, l.openMainWindow, l.showInspectorHelp, l.addDeviceHelp, l.syncAllLabel, l.syncAllHelp,
            l.menuOtherPairedSection, l.menuPairNewDevice, l.menuConnectAll, l.menuDisconnectAll,
            l.menuRefreshDevices, l.menuOpenBluetoothSettings, l.badgeSync, l.badgeActive,
            l.actionConnect, l.actionConnecting, l.actionConnected, l.actionDisconnect, l.actionPair,
            l.emptyNoDevicesTitle, l.emptyWaitingBluetoothTitle, l.emptyPairHint,
            l.emptyBluetoothOffHint, l.emptyRequestingPermission, l.pairingGuideTitle,
            l.pairingGuideStep1, l.pairingGuideAndroidNote, l.pairingGuideStep3,
            l.pairingGuideOpenSettings, l.pairingGuideRefresh, l.restartRequiredHint,
            l.restartRequiredAction, l.pairingFailedHint, l.pairingFailedAction,
            l.pairingDefaultHostName, l.remoteStandby, l.hotkeyTitle, l.volumeUpKey, l.volumeDownKey,
            l.muteKey, l.hotkeyModifierHelp, l.accessibilityRequired, l.accessibilityMacOS27Hint,
            l.accessibilityGrant, l.shortcutRetryHint, l.shortcutAccessMissing, l.shortcutAccessRecovery,
            l.revealTasto, l.cancel, l.tabGeneral, l.tabBluetooth, l.tabLogs, l.generalSubtitle,
            l.shortcutsSubtitle, l.bluetoothSubtitle, l.mediaShortcuts, l.deviceShortcuts,
            l.tabShortcuts, l.customizeShortcuts, l.enableShortcuts, l.record, l.recordShortcut, l.clearShortcut,
            l.pressKeys, l.shortcutHint, l.shortcutInstructions, l.resetShortcuts, l.tabSettings,
            l.settingsWindowTitle, l.hudSettingTitle, l.hudSettingSubtitle, l.hudPreview,
            l.launchAtLoginTitle, l.launchAtLoginSubtitle, l.launchAtLoginNeedsApproval,
            l.launchAtLoginOpenSettings, l.launchAtLoginMoveToAppsHint, l.showInMenuBarTitle,
            l.showInMenuBarSubtitle, l.licenseTitle, l.unlock, l.trialEnded, l.shortcutsPaused,
            l.enterKey, l.buyKey, l.activate, l.activating, l.deactivate, l.deactivating,
            l.keyPlaceholder, l.pasteKey, l.licenseTerms, l.activationHint, l.trialHint, l.sourceUpdates,
            l.trialUpdates, l.buildLabel, l.updatesTitle, l.updatesAutoSubtitle, l.updatesCheckAction,
            l.dismissUpdate, l.hidProfileTitle, l.hidProfileRemote, l.hidProfileKeyboard,
            l.hidProfileHint, l.chipSoftKeyboard, l.chipSoftKeyboardSent, l.chipSoftKeyboardHelp,
            l.chipSoftKeyboardDisabledHelp, l.chipRefresh, l.chipRefreshed, l.chipRefreshHelp,
            l.chipBluetooth, l.chipBluetoothHelp, l.logsHeader, l.logsCopy, l.logsCopied, l.logsClear,
            l.noHCIController, l.unknownMac, l.infoHostName, l.infoHIDService, l.infoHIDInactive,
            l.infoPairedPeers, l.infoAppVersion, l.hudConnecting, l.hudDisconnectedTitle,
            l.hudDisconnectedSubtitle,
            header(12, sync: true), header(12), header(1), header(0, connecting: true),
            header(0, checked: false), header(0, powered: false), header(0),
            l.pairingGuideStep2(hostName: "DEVICE_NAME"), l.pairingGuideRepairNote(hostName: "DEVICE_NAME"),
            l.allConnectedTargetLabel(count: 12), l.licenseState(.activated(maskedKey: "MASKED_KEY")),
            l.licenseState(.legacyComplimentary), l.licenseState(.openSourceBuild), l.licenseState(.trialExpired),
            l.sidebarVersionLabel("RELEASE"), l.updateBannerTitle(version: "RELEASE_42"),
            l.installUpdateHelp(version: "vRELEASE_42"), l.infoHIDActive(psm: 0xABCD)
        ]
        result += MediaCommand.allCases.map(l.commandLabel)
        result += MediaCommand.allCases.map(l.commandHUDTitle)
        result += HotkeyAction.allCases.map(l.shortcutTitle)
        result += HotkeyModifier.allCases.map(l.modifierName)
        result += [.permissionRequired, .off, .starting, .unavailable, .active].map(l.hotkeyStatus)
        result += [.configuration, .offline, .invalidKey, .deviceLimit, .wrongProduct, .service].map(l.licenseError)
        for (days, last) in [(1, true), (1, false), (4, false)] {
            result.append(l.trialBadge(remaining: days, lastDay: last))
            result.append(l.licenseState(.trial(remaining: days, lastDay: last)))
        }
        for state in [DeviceConnectionState.connected, .connecting, .failed(""), .failed("", requiresAppRestart: true),
                      .disconnected] {
            for targeted in [true, false] {
                result.append(l.deviceSubtitle(state: state, latencyMs: 37, isTargeted: targeted))
                result.append(l.deviceSubtitle(state: state, latencyMs: nil, isTargeted: targeted))
            }
        }
        return result
    }
}
