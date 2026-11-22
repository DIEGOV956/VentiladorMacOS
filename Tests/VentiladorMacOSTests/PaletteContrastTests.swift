import AppKit
import SwiftUI
import XCTest
@testable import VentiladorMacOS

@MainActor
final class PaletteContrastTests: XCTestCase {
    private let appearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]

    private func resolve(_ color: Color, in appearance: NSAppearance) -> NSColor {
        var resolved = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? .clear
        }
        return resolved
    }

    func testEveryThemeKeepsControlLabelsReadableOnAllSharedSurfaces() throws {
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for theme in AppThemeColor.allCases {
                let accent = resolve(theme.accent, in: appearance)
                for surface in [AppPalette.canvas, AppPalette.surface, AppPalette.insetSurface, theme.subtleFill] {
                    let background = resolve(surface, in: appearance)
                    XCTAssertGreaterThanOrEqual(AppPalette.contrastRatio(accent, background), 4.5,
                                                "\(theme.rawValue), \(name.rawValue)")
                }
                XCTAssertGreaterThanOrEqual(AppPalette.contrastRatio(resolve(theme.accentFill, in: appearance), .white), 4.5,
                                            "White labels on \(theme.rawValue), \(name.rawValue)")
            }
        }
    }

    func testSecondaryLabelsAndSemanticTextRemainReadable() throws {
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for color in [AppPalette.secondaryText, AppPalette.coolText, AppPalette.successText,
                          AppPalette.amberText, AppPalette.warningText, AppPalette.dangerText, AppPalette.criticalText] {
                for surface in [AppPalette.surface, AppPalette.insetSurface] {
                    XCTAssertGreaterThanOrEqual(AppPalette.contrastRatio(resolve(color, in: appearance),
                                                                        resolve(surface, in: appearance)), 4.5,
                                                name.rawValue)
                }
            }
        }
    }

    func testComparisonChartStrokesKeepNonTextContrast() throws {
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            XCTAssertGreaterThanOrEqual(AppPalette.contrastRatio(resolve(AppPalette.chartSecondary, in: appearance),
                                                                resolve(AppPalette.surface, in: appearance)), 3)
        }
    }
}
