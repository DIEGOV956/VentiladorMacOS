import XCTest
@testable import VentiladorMacOS

final class SensorBrowserTests: XCTestCase {
    private func sensor(id: String = "TB0T", name: String = "Batería", category: SensorCategory = .battery) -> TemperatureSensor {
        TemperatureSensor(id: id, name: name, category: category, temperature: 42, icon: "thermometer")
    }

    func testSearchIgnoresCaseAccentsAndPastedWhitespace() {
        XCTAssertTrue(SensorBrowserQuery("  BATERIA \n tb0t  ").matches(sensor()))
    }

    func testAllSearchTermsMustMatchTheSameChannel() {
        XCTAssertTrue(SensorBrowserQuery("battery smc").matches(sensor()))
        XCTAssertFalse(SensorBrowserQuery("battery iohid").matches(sensor()))
    }

    func testSearchRecognizesCalculatedAndHIDProvenance() {
        XCTAssertTrue(SensorBrowserQuery("calculated").matches(sensor(id: "COMPOSITE_BATTERY")))
        XCTAssertTrue(SensorBrowserQuery("iohid").matches(sensor(id: "HID_Battery")))
        XCTAssertFalse(SensorBrowserQuery("smc").matches(sensor(id: "HID_Battery")))
    }

    func testEmptySearchPreservesEveryChannelIncludingUnknownOrigins() {
        let query = SensorBrowserQuery(" \n\t ")
        XCTAssertTrue(query.isEmpty)
        XCTAssertTrue(query.matches(sensor(id: "unverified")))
    }
}
