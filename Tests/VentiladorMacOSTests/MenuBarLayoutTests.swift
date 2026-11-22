import AppKit
import SwiftUI
import XCTest
@testable import VentiladorMacOS

final class MenuBarLayoutTests: XCTestCase {
    func testViewportFitsShortDisplaysAndHandlesUnavailableScreen() {
        XCTAssertLessThan(MenuBarPanelLayoutPolicy.height(availableScreenHeight: 600), 600)
        XCTAssertGreaterThan(MenuBarPanelLayoutPolicy.height(availableScreenHeight: 600), 300)
        XCTAssertEqual(MenuBarPanelLayoutPolicy.height(availableScreenHeight: nil), 720)
        XCTAssertEqual(MenuBarPanelLayoutPolicy.height(availableScreenHeight: .nan), 720)
    }

    func testFittedHeightAdaptsToContentWithinAllowedBounds() {
        // Content within normal range hugs content
        XCTAssertEqual(MenuBarPanelLayoutPolicy.fittedHeight(contentHeight: 460, availableScreenHeight: 900), 460)
        // Content larger than screen maximum clamps to maximum available
        XCTAssertEqual(MenuBarPanelLayoutPolicy.fittedHeight(contentHeight: 800, availableScreenHeight: 600), 576)
        // Content smaller than minimum clamps to minimum
        XCTAssertEqual(MenuBarPanelLayoutPolicy.fittedHeight(contentHeight: 200, availableScreenHeight: 900), 320)
        // Content on unavailable screen clamps up to default maximum
        XCTAssertEqual(MenuBarPanelLayoutPolicy.fittedHeight(contentHeight: 500, availableScreenHeight: nil), 500)
        XCTAssertEqual(MenuBarPanelLayoutPolicy.fittedHeight(contentHeight: 850, availableScreenHeight: nil), 720)
    }

    @MainActor
    func testPopoverHostingSizeCannotCollapseToScrollViewMinimum() {
        let monitor = FanMonitorService(previewMode: true)
        let controller = NSHostingController(rootView: MenuBarView(monitor: monitor))
        for proposedHeight in [0.0, 1.0, 720.0] {
            let size = controller.sizeThatFits(in: CGSize(width: 344, height: proposedHeight))
            XCTAssertEqual(size.width, 344, accuracy: 1)
            XCTAssertGreaterThan(size.height, 300, "The actual popover measures the hosted view, not the preview window's default size.")
            XCTAssertLessThanOrEqual(size.height, 720)
        }
    }

    @MainActor
    func testReadOnlyAndAuthorizedViewsBothRenderValidSizes() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.canControlFans)
        let authorizedController = NSHostingController(rootView: MenuBarView(monitor: monitor))
        let authorizedSize = authorizedController.sizeThatFits(in: CGSize(width: 344, height: 720))
        XCTAssertEqual(authorizedSize.width, 344, accuracy: 1)
        XCTAssertGreaterThan(authorizedSize.height, 300)

        monitor.fans = [
            Fan(id: 0, name: "Left", actualRPM: 2000, minimumRPM: 0, maximumRPM: 0, mode: .auto)
        ]
        XCTAssertFalse(monitor.canControlFans)
        let readOnlyController = NSHostingController(rootView: MenuBarView(monitor: monitor))
        let readOnlySize = readOnlyController.sizeThatFits(in: CGSize(width: 344, height: 720))
        XCTAssertEqual(readOnlySize.width, 344, accuracy: 1)
        XCTAssertGreaterThan(readOnlySize.height, 250)
    }

    @MainActor
    func testMenuBarPreferencesOptions() {
        let defaults = UserDefaults.standard
        let originalShowIcon = defaults.object(forKey: "showMenuBarIcon")
        let originalDual = defaults.object(forKey: "menuBarDualDisplay")
        defer {
            defaults.setValue(originalShowIcon, forKey: "showMenuBarIcon")
            defaults.setValue(originalDual, forKey: "menuBarDualDisplay")
        }

        // Test toggling showMenuBarIcon
        defaults.set(true, forKey: "showMenuBarIcon")
        XCTAssertTrue(defaults.bool(forKey: "showMenuBarIcon"))

        defaults.set(false, forKey: "showMenuBarIcon")
        XCTAssertFalse(defaults.bool(forKey: "showMenuBarIcon"))

        // Test dual display preference
        defaults.set(true, forKey: "menuBarDualDisplay")
        XCTAssertTrue(defaults.bool(forKey: "menuBarDualDisplay"))
    }

    @MainActor
    func testAppThemeColorsAndPaletteResolution() {
        let originalTheme = UserDefaults.standard.string(forKey: "appThemeColor")
        defer {
            UserDefaults.standard.setValue(originalTheme, forKey: "appThemeColor")
        }

        UserDefaults.standard.removeObject(forKey: "appThemeColor")
        XCTAssertEqual(AppPalette.selectedTheme, .blue)

        for theme in AppThemeColor.allCases {
            UserDefaults.standard.set(theme.rawValue, forKey: "appThemeColor")
            XCTAssertEqual(AppPalette.selectedTheme, theme)
            XCTAssertFalse(theme.displayName.isEmpty)
            _ = theme.swatchColor
            _ = AppPalette.accent
            _ = AppPalette.accentFill
            _ = AppPalette.currentThemeGlow
        }
    }

    func testConditionalCategoryAvailability() {
        XCTAssertNil(ThermalSignalPolicy.representativeTemperature(category: .memory, values: []))
        XCTAssertNil(ThermalSignalPolicy.representativeTemperature(category: .ssd, values: []))
        XCTAssertEqual(ThermalSignalPolicy.representativeTemperature(category: .memory, values: [48.0]), 48.0)
        XCTAssertEqual(ThermalSignalPolicy.representativeTemperature(category: .ssd, values: [42.0]), 42.0)
    }

    func testFanSpeedSummaryDistinguishesStoppedFansFromUnavailableReadings() {
        var fan = Fan(id: 0, name: "Left", actualRPM: .nan, minimumRPM: 1800, maximumRPM: 5500, mode: .auto)
        XCTAssertNil(MenuBarPresentationPolicy.maximumFanRPM(in: []))
        XCTAssertNil(MenuBarPresentationPolicy.maximumFanRPM(in: [fan]))
        fan.actualRPM = -1
        XCTAssertNil(MenuBarPresentationPolicy.maximumFanRPM(in: [fan]))
        fan.actualRPM = 0
        XCTAssertEqual(MenuBarPresentationPolicy.maximumFanRPM(in: [fan]), 0)
        let faster = Fan(id: 1, name: "Right", actualRPM: 3200, minimumRPM: 1800, maximumRPM: 5500, mode: .auto)
        XCTAssertEqual(MenuBarPresentationPolicy.maximumFanRPM(in: [fan, faster]), 3200)
    }

    func testHalfSpeedPresetRequiresEachManualTargetToMatch() {
        let range = 0.45...0.55
        var left = Fan(id: 0, name: "Left", actualRPM: 3200, minimumRPM: 2000, maximumRPM: 6000,
                       targetRPM: 2800, mode: .manual)
        var right = Fan(id: 1, name: "Right", actualRPM: 3200, minimumRPM: 2000, maximumRPM: 6000,
                        targetRPM: 5200, mode: .manual)
        XCTAssertFalse(MenuBarPresentationPolicy.matchesManualTarget(in: [left, right], range: range))
        left.targetRPM = 4000
        right.targetRPM = 3900
        XCTAssertTrue(MenuBarPresentationPolicy.matchesManualTarget(in: [left, right], range: range))
        right.mode = .auto
        XCTAssertFalse(MenuBarPresentationPolicy.matchesManualTarget(in: [left, right], range: range))
    }
}
