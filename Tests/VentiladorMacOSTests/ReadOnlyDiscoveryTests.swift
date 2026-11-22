import XCTest
@testable import VentiladorSMCCore
@testable import VentiladorMacOS

final class ReadOnlyDiscoveryTests: XCTestCase {
    private func sensor(_ key: String = "HID_soc", temperature: Double = 52) -> SensorData {
        SensorData(key: key, name: "Measured SoC", category: "cpu", icon: "cpu", value: temperature)
    }

    func testIOHIDDiscoveryRunsWhenAppleSMCCannotOpenWithoutReadingFanKeys() {
        var sensorReads = 0
        let discovery = SMCDiscoveryPolicy.discover(
            connect: { false },
            readFanCount: { XCTFail("FNum requires an open SMC connection"); return 2 },
            readFans: { _ in XCTFail("No fan capability may be fabricated"); return [] },
            readSensors: { sensorReads += 1; return [self.sensor()] }
        )
        XCTAssertEqual(sensorReads, 1)
        XCTAssertFalse(discovery.isConnected)
        XCTAssertNil(discovery.reportedFanCount)
        XCTAssertTrue(discovery.fans.isEmpty)
        XCTAssertEqual(discovery.sensors.map(\.key), ["HID_soc"])
        XCTAssertEqual(discovery.sensors.first?.value, 52)
    }

    func testUnreadableFanCountIsDistinctFromReportedZeroAndKeepsTemperatures() {
        for count in [nil, 0, -1, 11] as [Int?] {
            let discovery = SMCDiscoveryPolicy.discover(
                connect: { true }, readFanCount: { count },
                readFans: { _ in XCTFail("Unreadable or zero count must not trigger fan reads"); return [] },
                readSensors: { [self.sensor("Tp0T")] }
            )
            XCTAssertEqual(discovery.reportedFanCount, count == 0 ? 0 : nil)
            XCTAssertTrue(discovery.isConnected)
            XCTAssertTrue(discovery.fans.isEmpty)
            XCTAssertEqual(discovery.sensors.count, 1)
        }
    }

    func testRecoveryUsesActualFanCountAndPreservesUnavailableRanges() {
        var requestedCount: Int?
        let discovery = SMCDiscoveryPolicy.discover(
            connect: { true }, readFanCount: { 1 },
            readFans: { count in
                requestedCount = count
                return [FanData(id: 0, name: "Fan", actualRPM: 1800, minimumRPM: 0, maximumRPM: 0)]
            }, readSensors: { [self.sensor("Tp0T")] }
        )
        XCTAssertEqual(requestedCount, 1)
        XCTAssertEqual(discovery.reportedFanCount, 1)
        XCTAssertEqual(discovery.fans.first?.minimumRPM, 0)
        XCTAssertEqual(discovery.fans.first?.maximumRPM, 0)
    }

    func testDisconnectedFallbackFiltersInvalidDuplicateAndSMCOnlyChannels() {
        let discovery = SMCDiscoveryPolicy.discover(
            connect: { false }, readFanCount: { nil }, readFans: { _ in [] },
            readSensors: { [self.sensor(), self.sensor(), self.sensor("Tp0T"),
                           self.sensor("HID_invalid", temperature: .nan),
                           self.sensor("HID_limit", temperature: 115)] }
        )
        XCTAssertEqual(discovery.sensors.map(\.key), ["HID_soc"])
    }

    func testReadOnlyPollingDoesNotReopenAppleSMCForIOHIDAndCompositeIDs() {
        XCTAssertFalse(SMCReadSourcePolicy.requiresSMCConnection(fanIndices: [],
            sensorIDs: ["HID_soc", "COMPOSITE_PEAK", "COMPOSITE_CPU_AVG"]))
        XCTAssertFalse(SMCReadSourcePolicy.requiresSMCConnection(fanIndices: [], sensorIDs: []))
        XCTAssertTrue(SMCReadSourcePolicy.requiresSMCConnection(fanIndices: [0], sensorIDs: ["HID_soc"]))
        XCTAssertTrue(SMCReadSourcePolicy.requiresSMCConnection(fanIndices: [], sensorIDs: ["Tp0T"]))
    }

    @MainActor
    func testIOHIDTransportCanDisplayReadingsWithoutAuthorizingControl() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.canControlFans)
        let fallback = SMCDiscoveryPolicy.discover(
            connect: { false }, readFanCount: { nil }, readFans: { _ in [] },
            readSensors: { [self.sensor()] }
        )
        monitor.updateConnectionState(from: fallback)
        XCTAssertFalse(monitor.isConnected)
        XCTAssertTrue(monitor.hasThermalConnection)
        XCTAssertTrue(monitor.isReadOnlyTelemetryConnected)
        XCTAssertNil(monitor.reportedFanCount)
        XCTAssertFalse(monitor.canControlFans)
        monitor.startFanTest()
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertTrue(monitor.thermalConnectionDescription.contains("IOHID"))

        let unavailable = SMCDiscoveryPolicy.discover(
            connect: { false }, readFanCount: { nil }, readFans: { _ in [] }, readSensors: { [] }
        )
        monitor.updateConnectionState(from: unavailable)
        XCTAssertFalse(monitor.hasThermalConnection)
        XCTAssertFalse(monitor.isReadOnlyTelemetryConnected)
        XCTAssertFalse(monitor.canControlFans)
    }
}
