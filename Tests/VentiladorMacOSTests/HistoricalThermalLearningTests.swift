import XCTest
@testable import VentiladorMacOS

final class HistoricalThermalLearningTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ offset: TimeInterval, _ maximum: Double) -> PersistentThermalRecord {
        PersistentThermalRecord(
            timestamp: now.addingTimeInterval(offset), composite: maximum,
            maximum: maximum, categoryTemperatures: [:], averageActualRPM: nil,
            averageTargetRPM: nil, fanModes: []
        )
    }

    func testDifferentSamplingCadencesRepresentTheSameThermalExposure() {
        // One hour cool and one minute hot. Counting rows would exaggerate
        // the hot minute when its recording cadence increases to ten seconds.
        let sparse = (0...61).map { index in
            record(Double(index * 60 - 3_660), index >= 60 ? 90 : 60)
        }
        let dense = (0...366).map { index in
            record(Double(index * 10 - 3_660), index >= 360 ? 90 : 60)
        }
        var sparseBuffer = HistoricalThermalContextBuffer()
        var denseBuffer = HistoricalThermalContextBuffer()
        sparseBuffer.merge(records: sparse, now: now)
        denseBuffer.merge(records: dense, now: now)
        let sparseContext = sparseBuffer.context(now: now)
        let denseContext = denseBuffer.context(now: now)
        XCTAssertEqual(sparseContext.percentile95, 60)
        XCTAssertEqual(denseContext.percentile95, sparseContext.percentile95)
        XCTAssertEqual(denseContext.riskScore, sparseContext.riskScore, accuracy: 1e-12)
        XCTAssertEqual(denseContext.peakTemperature, sparseContext.peakTemperature)
        XCTAssertEqual(denseContext.observedDuration, 3_660)
        XCTAssertEqual(denseContext.observedDuration, sparseContext.observedDuration)
        XCTAssertEqual(denseContext.confidence, 1)
    }

    func testPersistedReplayAndLiveIngestionProduceIdenticalContexts() {
        let records: [PersistentThermalRecord] = (0...180).map { index in
            let offset = Double(index * 10 - 1_800)
            let temperature = 60 + Double((index * 7) % 40)
            return record(offset, temperature)
        }
        var persisted = HistoricalThermalContextBuffer()
        persisted.merge(records: Array(records.reversed()), now: now)
        var live = HistoricalThermalContextBuffer()
        for record in records {
            live.ingest(timestamp: record.timestamp, maximum: record.maximum, now: now)
        }
        XCTAssertEqual(live.context(now: now), persisted.context(now: now))
    }

    func testLatePreloadMergesWithLiveSessionAndDoesNotDuplicateEvidence() {
        let earlier = [record(-120, 60), record(-60, 70)]
        var buffer = HistoricalThermalContextBuffer()
        buffer.ingest(timestamp: now, maximum: 99, now: now)
        buffer.merge(records: earlier + [record(0, 98)], now: now)
        buffer.merge(records: earlier + [record(0, 98)], now: now)
        let context = buffer.context(now: now)
        XCTAssertEqual(context.sampleCount, 3)
        XCTAssertEqual(context.peakTemperature, 99)
        XCTAssertEqual(context.observedDuration, 120)

        var reference = HistoricalThermalContextBuffer()
        reference.merge(records: earlier + [record(0, 99)], now: now)
        XCTAssertEqual(context, reference.context(now: now))
    }

    func testLongGapsAndLastObservationDoNotInventHoursOfExposure() {
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: [record(-10_800, 104), record(-60, 60), record(0, 60)], now: now)
        let context = buffer.context(now: now.addingTimeInterval(3_600))
        XCTAssertEqual(context.observedDuration, 60)
        XCTAssertEqual(context.percentile95, 60)
        XCTAssertEqual(context.confidence, 60 / 1_800.0, accuracy: 1e-12)
        XCTAssertEqual(context.peakTemperature, 104)
        XCTAssertEqual(context.riskScore, 0.65, accuracy: 1e-12)
    }

    func testExpiredHeatStopsInfluencingContextWithoutNewSamplesOrRestart() {
        let retention = HistoricalThermalContextBuffer.retentionInterval
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: [record(-retention + 1, 100), record(-retention + 61, 100),
                               record(-60, 60), record(0, 60)], now: now)
        XCTAssertGreaterThan(buffer.context(now: now).riskScore, 0)
        let context = buffer.context(now: now.addingTimeInterval(62))
        XCTAssertEqual(context.sampleCount, 2)
        XCTAssertEqual(context.peakTemperature, 60)
        XCTAssertEqual(context.percentile95, 60)
        XCTAssertEqual(context.riskScore, 0)
        XCTAssertEqual(buffer.context(now: now.addingTimeInterval(retention + 1)), .empty)
    }

    func testInvalidFutureExpiredAndDuplicateRowsCannotIncreaseCoverage() {
        var buffer = HistoricalThermalContextBuffer()
        let baseline = [record(-60, 60), record(0, 60)]
        buffer.merge(records: baseline, now: now)
        let expected = buffer.context(now: now)
        let invalid = [record(1, 110), record(-30, .nan), record(-20, .infinity),
                       record(-10, 115), record(-5, 4.99), record(-.infinity, 100), record(.nan, 100),
                       record(-HistoricalThermalContextBuffer.retentionInterval - 1, 110)]
        buffer.merge(records: baseline + invalid, now: now)
        for row in baseline + invalid {
            buffer.ingest(timestamp: row.timestamp, maximum: row.maximum, now: now)
        }
        XCTAssertEqual(buffer.context(now: now), expected)
    }

    func testSinglePeakKeepsBoundedRiskWithoutClaimingSustainedConfidence() {
        var buffer = HistoricalThermalContextBuffer()
        buffer.ingest(timestamp: now, maximum: 104, now: now)
        let isolated = buffer.context(now: now)
        XCTAssertEqual(isolated.sampleCount, 1)
        XCTAssertEqual(isolated.observedDuration, 0)
        XCTAssertEqual(isolated.confidence, 0)
        XCTAssertEqual(isolated.percentile95, 0)
        XCTAssertEqual(isolated.riskScore, 0.65, accuracy: 1e-12)

        buffer.merge(records: (0...30).map { record(Double($0 * 60 - 1_800), 104) }, now: now)
        let sustained = buffer.context(now: now)
        XCTAssertEqual(sustained.observedDuration, 1_800)
        XCTAssertEqual(sustained.confidence, 1)
        XCTAssertEqual(sustained.percentile95, 104)
        XCTAssertEqual(sustained.riskScore, 1)
    }

    func testObservationGapBoundaryIsInclusiveAndRejectsLargerUnknownIntervals() {
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: [record(-180, 80), record(-90, 80), record(0, 80)], now: now)
        XCTAssertEqual(buffer.context(now: now).observedDuration, 180)
        buffer.reset()
        buffer.merge(records: [record(-180.001, 80), record(-90, 80), record(0, 80)], now: now)
        XCTAssertEqual(buffer.context(now: now).observedDuration, 90)
    }

    func testClockCorrectionExcludesPreviouslyObservedFutureSamples() {
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: [record(-60, 60), record(0, 104)], now: now)
        let context = buffer.context(now: now.addingTimeInterval(-30))
        XCTAssertEqual(context.sampleCount, 1)
        XCTAssertEqual(context.peakTemperature, 60)
        XCTAssertEqual(context.observedDuration, 0)
        XCTAssertEqual(context.riskScore, 0)
    }

    func testOutOfOrderLiveObservationsAreInsertedChronologically() {
        var buffer = HistoricalThermalContextBuffer()
        for row in [record(0, 70), record(-120, 60), record(-60, 80)] {
            buffer.ingest(timestamp: row.timestamp, maximum: row.maximum, now: now)
        }
        var reference = HistoricalThermalContextBuffer()
        reference.merge(records: [record(-120, 60), record(-60, 80), record(0, 70)], now: now)
        XCTAssertEqual(buffer.context(now: now), reference.context(now: now))
    }

    func testHardLimitRetainsNewestEvidenceAndEvictsOldPeakDuringIngestion() {
        let limit = HistoricalThermalContextBuffer.maximumSampleCount
        let records = (0..<(limit + 5)).map { index in
            record(-Double(index), index == limit + 4 ? 104 : 60)
        }
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: records, now: now)
        XCTAssertEqual(buffer.context(now: now).sampleCount, limit)
        XCTAssertEqual(buffer.context(now: now).peakTemperature, 60)
        buffer.ingest(timestamp: now.addingTimeInterval(1), maximum: 61, now: now.addingTimeInterval(1))
        let context = buffer.context(now: now.addingTimeInterval(1))
        XCTAssertEqual(context.sampleCount, limit)
        XCTAssertEqual(context.peakTemperature, 61)
        XCTAssertEqual(context.observedDuration, Double(limit - 1))
        buffer.reset()
        XCTAssertEqual(buffer.context(now: now), .empty)
    }
}
