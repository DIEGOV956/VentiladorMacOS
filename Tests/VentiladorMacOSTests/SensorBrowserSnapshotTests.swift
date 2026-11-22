import XCTest
@testable import VentiladorMacOS

final class SensorBrowserSnapshotTests: XCTestCase {
    private func sensor(_ id: String, _ category: SensorCategory = .cpu) -> TemperatureSensor {
        .init(id: id, name: id, category: category, temperature: 50, icon: "thermometer")
    }

    func testCountAndSectionsKeepCalculatedAndUnknownChannelsOutOfHardwareGroups() {
        let snapshot = SensorBrowserSnapshot(sensors: [sensor("Tp0T"), sensor("HID_GPU", .gpu),
            sensor("COMPOSITE_CPU"), sensor("unverified")], query: SensorBrowserQuery(""), category: nil)
        XCTAssertEqual(snapshot.count, 4)
        XCTAssertEqual(snapshot.hardwareChannels.map(\.id), ["Tp0T", "HID_GPU"])
        XCTAssertEqual(snapshot.hardwareByCategory[.cpu]?.map(\.id), ["Tp0T"])
        XCTAssertEqual(snapshot.calculatedReadings.map(\.id), ["COMPOSITE_CPU"])
        XCTAssertEqual(snapshot.unverifiedReadings.map(\.id), ["unverified"])
    }

    func testCategoryAndSearchApplyConsistentlyToEverySection() {
        let snapshot = SensorBrowserSnapshot(sensors: [sensor("Tp0T"), sensor("COMPOSITE_CPU"),
            sensor("COMPOSITE_GPU", .gpu), sensor("unknown_cpu")], query: SensorBrowserQuery("cpu"), category: .cpu)
        XCTAssertEqual(snapshot.count, 3)
        XCTAssertEqual(snapshot.calculatedReadings.map(\.id), ["COMPOSITE_CPU"])
        XCTAssertTrue(snapshot.hardwareByCategory[.gpu] == nil)
    }

    func testNoMatchesProducesAnEmptySnapshotWithoutRetainingOldGroups() {
        let snapshot = SensorBrowserSnapshot(sensors: [sensor("Tp0T")], query: SensorBrowserQuery("missing"), category: nil)
        XCTAssertTrue(snapshot.isEmpty)
        XCTAssertTrue(snapshot.hardwareByCategory.isEmpty)
    }
}
