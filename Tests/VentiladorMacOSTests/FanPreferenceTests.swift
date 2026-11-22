import XCTest
@testable import VentiladorMacOS

final class FanPreferenceTests: XCTestCase {
    @MainActor
    func testCoolingPreferenceUpdatesNormalizeWithoutRecursivePublication() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertEqual(monitor.coolingPreference, 0.5)

        for (value, expected) in [
            (-1.0, 0.0), (2, 1), (.nan, 0.5), (.infinity, 0.5), (-.infinity, 0.5),
            (0.75, 0.75), (0.75, 0.75), (0, 0), (1, 1)
        ] {
            monitor.coolingPreference = value
            XCTAssertEqual(monitor.coolingPreference, expected)
        }
    }
}
