import SwiftUI
import XCTest
@testable import Tasto

final class SettingsSidebarTests: XCTestCase {
    func testSettingsSurfacesRespectReduceTransparency() {
        for scheme in [ColorScheme.light, .dark] {
            let palette = TastoPalette(colorScheme: scheme)
            let reduced = TastoPalette(colorScheme: scheme, reduceTransparency: true)
            let environment = EnvironmentValues()
            for surface in [palette.settingsSidebarFill, palette.settingsCardFill] {
                let opacity = surface.resolve(in: environment).opacity
                XCTAssertGreaterThan(opacity, 0)
                XCTAssertLessThan(opacity, palette.sectionFill.resolve(in: environment).opacity)
            }
            XCTAssertEqual(reduced.settingsSidebarFill, reduced.sectionFill)
            XCTAssertEqual(reduced.settingsCardFill, reduced.sectionFill)
            XCTAssertEqual(reduced.settingsSecondary, reduced.textSecondary)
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

    @MainActor
    func testPageHeaderAndContentPositionsAcrossTabsAndLicenses() throws {
        func rows(supporterFooter: Bool) throws -> (header: Int, card: Int) {
            let page = SettingsContentColumn(showsSupporterFooter: supporterFooter) {
                Color.black.frame(height: 36)
            } content: {
                Color.black.frame(height: 1)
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

        let standard = try rows(supporterFooter: false)
        let supporter = try rows(supporterFooter: true)
        XCTAssertEqual(standard.header, 42 * 2)
        XCTAssertEqual(standard.card, (42 + 36 + 16 + 1) * 2 - 1)
        XCTAssertEqual(supporter.header, standard.header)
        // Supporter rows have two additional points of padding above their text.
        XCTAssertEqual(supporter.card + 4, standard.card)
    }
}
