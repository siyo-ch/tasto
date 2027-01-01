import SwiftUI
import XCTest
@testable import Tasto

final class SettingsSidebarTests: XCTestCase {
    func testSharedAccentAndCommandColors() {
        func srgb(_ color: Color) -> [Int] {
            let value = color.resolve(in: EnvironmentValues())
            return [value.red, value.green, value.blue, value.opacity].map { Int(($0 * 255).rounded()) }
        }

        for reduced in [false, true] {
            let light = TastoPalette(colorScheme: .light, reduceTransparency: reduced)
            let dark = TastoPalette(colorScheme: .dark, reduceTransparency: reduced)
            XCTAssertEqual(srgb(light.accent), [0x2F, 0x7A, 0x42, 255])
            XCTAssertEqual(srgb(dark.accent), [0x4E, 0xC9, 0x6B, 255])
            XCTAssertEqual(srgb(light.accentTint), [0x48, 0xA2, 0x59, 255])
            XCTAssertEqual(srgb(dark.accentTint), [0x48, 0xA9, 0x5D, 255])
            XCTAssertEqual(srgb(light.volumeDown), [0xAA, 0x50, 0x16, 255])
            XCTAssertEqual(srgb(dark.volumeDown), [0xF4, 0xA3, 0x5A, 255])
            XCTAssertEqual(srgb(light.destructive), [0xB6, 0x3D, 0x49, 255])
            XCTAssertEqual(srgb(dark.destructive), [0xF4, 0x77, 0x7B, 255])
            for palette in [light, dark] {
                XCTAssertEqual(palette.accentSoftFill, palette.accentTint.opacity(palette.isDark ? 0.20 : 0.14))
            }
        }
    }

    func testTranslucentCardsAndIndependentSurfaceFills() {
        let light = TastoPalette(colorScheme: .light)
        let dark = TastoPalette(colorScheme: .dark)
        XCTAssertEqual(light.translucentCardFill, Color.white.opacity(0.30))
        XCTAssertEqual(dark.translucentCardFill, Color.white.opacity(0.04))
        XCTAssertEqual(light.sectionFill, Color.white.opacity(0.56))
        XCTAssertEqual(dark.sectionFill, Color.white.opacity(0.065))
        XCTAssertEqual(light.recessedTray, Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.05))
        XCTAssertEqual(dark.recessedTray, Color.black.opacity(0.24))
        XCTAssertEqual(light.hudFallbackFill, Color.white.opacity(0.94))
        XCTAssertEqual(dark.hudFallbackFill, Color(red: 0.125, green: 0.133, blue: 0.153).opacity(0.94))
    }

    func testGroupedSurfacesRespectReduceTransparency() {
        for scheme in [ColorScheme.light, .dark] {
            let palette = TastoPalette(colorScheme: scheme)
            let reduced = TastoPalette(colorScheme: scheme, reduceTransparency: true)
            let environment = EnvironmentValues()
            for surface in [palette.settingsSidebarFill, palette.translucentCardFill] {
                let opacity = surface.resolve(in: environment).opacity
                XCTAssertGreaterThan(opacity, 0)
                XCTAssertLessThan(opacity, palette.sectionFill.resolve(in: environment).opacity)
            }
            XCTAssertEqual(reduced.settingsSidebarFill, reduced.sectionFill)
            XCTAssertEqual(reduced.translucentCardFill, reduced.sectionFill)
            let opaqueFill = scheme == .dark ? Color(red: 0.125, green: 0.133, blue: 0.153) : .white
            XCTAssertEqual(reduced.sectionFill, opaqueFill)
            XCTAssertEqual(reduced.hudFallbackFill, palette.hudFallbackFill)
        }
    }

    func testTranslucentCardTextAndPanelShortcutStatus() {
        for scheme in [ColorScheme.light, .dark] {
            let palette = TastoPalette(colorScheme: scheme)
            let reduced = TastoPalette(colorScheme: scheme, reduceTransparency: true)
            XCTAssertEqual(palette.translucentSecondary, palette.textPrimary.opacity(0.70))
            XCTAssertEqual(reduced.translucentSecondary, reduced.textSecondary)
            XCTAssertEqual(palette.hotkeyStatusColor(.active), palette.accent)
            let panelInk = scheme == .light ? palette.accent.mix(with: .black, by: 0.10) : palette.accent
            XCTAssertEqual(palette.hotkeyStatusColor(.active, inPanel: true), panelInk)
            XCTAssertEqual(palette.hotkeyStatusColor(.off, inPanel: true), palette.translucentSecondary)
            XCTAssertEqual(reduced.hotkeyStatusColor(.active, inPanel: true), reduced.accent)
            XCTAssertEqual(reduced.hotkeyStatusColor(.off, inPanel: true), reduced.textSecondary)
        }
    }

    @MainActor
    func testSwitchingTabsKeepsSidebarHeaderStill() throws {
        for language in ["en", "zh-Hans", "ko"] {
            let l10n = L10n(locale: Locale(identifier: language))
            func headerRows(for tab: SettingsTab) throws -> IndexSet {
                let sidebar = SettingsSidebar(
                    tab: .constant(tab), isConnected: false, version: "1.2.0", logCount: 42,
                    l10n: l10n, palette: TastoPalette(colorScheme: .light)
                )
                let content = sidebar.frame(height: SettingsWindowController.size.height)
                    .environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                let bitmap = NSBitmapImageRep(cgImage: image)
                // Measure solid foreground rows above the first button, ignoring translucent shadows.
                let rows = 0..<Int(92 * renderer.scale)
                return IndexSet(rows.filter { y in
                    (0..<image.width).contains { x in bitmap.colorAt(x: x, y: y)?.alphaComponent == 1 }
                })
            }

            let baseline = try headerRows(for: .general)
            XCTAssertFalse(baseline.isEmpty)
            XCTAssertFalse(baseline.contains(0))
            for tab in SettingsTab.allCases where tab != .general {
                XCTAssertEqual(try headerRows(for: tab), baseline, "\(language) \(tab)")
            }
        }
    }

    func testGeneralEndsWithLicenseAfterUpdatesForEveryBuild() {
        XCTAssertEqual(GeneralSettingsSection.allCases, [.preferences, .softwareUpdates, .license])

        let states: [(LicenseStatus, Bool)] = [
            (.openSourceBuild, true), (.legacyComplimentary, true),
            (.trial(remaining: 5, lastDay: false), false), (.trial(remaining: 1, lastDay: true), false),
            (.trialExpired, false), (.activated(maskedKey: "…"), false)
        ]
        for (status, footer) in states {
            for tab in SettingsTab.allCases {
                XCTAssertEqual(tab.showsLicenseFooter(for: status), tab == .general && footer, "\(tab) \(status)")
            }
        }
    }

    @MainActor
    func testPageHeaderAndContentPositionsAcrossTabsAndLicenses() throws {
        func rows(_ tab: SettingsTab, _ status: LicenseStatus) throws -> (header: Int, text: Int) {
            let padding = tab.rowVerticalPadding(for: status)
            let page = SettingsContentColumn(rowVerticalPadding: padding) {
                Color.black.frame(height: 36)
            } content: {
                Color.black.frame(height: 1).padding(.vertical, padding)
            }
            let renderer = ImageRenderer(content: page.frame(width: 500, height: SettingsWindowController.size.height))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let occupied = (0..<image.height).filter {
                bitmap.colorAt(x: image.width / 2, y: $0)?.alphaComponent == 1
            }
            return (try XCTUnwrap(occupied.first), try XCTUnwrap(occupied.last))
        }

        for tab in SettingsTab.allCases {
            for status in [LicenseStatus.openSourceBuild, .legacyComplimentary, .trialExpired, .activated(maskedKey: "…")] {
                let positions = try rows(tab, status)
                XCTAssertEqual(positions.header, 42 * 2)
                XCTAssertEqual(positions.text, (42 + 36 + 29 + 1) * 2 - 1)
            }
        }
    }
}
