import XCTest
@testable import VentiladorMacOS

final class ProcessPublicationTests: XCTestCase {
    private func contributor(memoryMB: UInt64 = 64, cpu: Double = 0.3, gpu: Bool = false) -> ThermalContributor {
        ThermalContributor(processID: 42, bundleID: "test", name: "Test",
            cpuFraction: cpu, residentMemoryBytes: memoryMB * 1_048_576, likelyGPUWorkload: gpu)
    }

    func testMemoryGrowthUpdatesContributorEvenWhenCPUIsStable() {
        XCTAssertTrue(ProcessContributorPublicationPolicy.shouldPublish(
            previous: [contributor()], next: [contributor(memoryMB: 256)]))
        XCTAssertTrue(ProcessContributorPublicationPolicy.shouldPublish(
            previous: [contributor(memoryMB: 256)], next: [contributor()]))
    }

    func testGPUInferenceChangeUpdatesContributorEvenWhenCPUIsStable() {
        XCTAssertTrue(ProcessContributorPublicationPolicy.shouldPublish(
            previous: [contributor()], next: [contributor(gpu: true)]))
        XCTAssertTrue(ProcessContributorPublicationPolicy.shouldPublish(
            previous: [contributor(gpu: true)], next: [contributor()]))
    }

    func testSmallResourceChangesKeepPublicationBounded() {
        XCTAssertFalse(ProcessContributorPublicationPolicy.shouldPublish(
            previous: [contributor()], next: [contributor(memoryMB: 65, cpu: 0.301)]))
        XCTAssertFalse(ProcessContributorPublicationPolicy.shouldPublish(previous: [], next: []))
        XCTAssertTrue(ProcessContributorPublicationPolicy.shouldPublish(previous: [contributor()], next: []))
    }

    func testSmallMemoryContributorAppearsAndClearsWhenItExits() {
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: 0, next: 8))
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: 8, next: 0))
        XCTAssertFalse(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: 8, next: 9))
        XCTAssertFalse(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: 0, next: 0))
    }

    func testCPUUsageAlwaysReturnsToIdleDespitePublicationThreshold() {
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: 0.01, next: 0))
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: 0, next: 0.01))
        XCTAssertFalse(ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: 0.30, next: 0.301))
    }

    func testInvalidResourceSamplesCannotReplaceValidUsage() {
        for invalid in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertFalse(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: 8, next: invalid))
            XCTAssertFalse(ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: 0.3, next: invalid))
        }
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: .nan, next: 0))
        XCTAssertTrue(ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: .infinity, next: 0))
    }

    @MainActor
    func testInactiveMonitorDoesNotStartSamplingWhenItsContextChanges() {
        let monitor = ProcessMonitorService(automaticallyStarts: false, initiallyEnabled: true)
        monitor.isPresentationActive = true
        monitor.isBatteryPowered = !monitor.isBatteryPowered
        monitor.isSuspended = true
        monitor.isSuspended = false
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertTrue(monitor.thermalContributors.isEmpty)

        monitor.stopMonitoring()
        monitor.isBatteryPowered = !monitor.isBatteryPowered
        monitor.isPresentationActive = false
        monitor.isPresentationActive = true
        monitor.isSuspended = false
        XCTAssertFalse(monitor.isMonitoring)
    }
}
