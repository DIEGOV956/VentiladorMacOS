import Foundation

/// A rolling summary of observed temperatures, separate from chart reduction
/// and neural training. The CSV does not contain the neural model's inputs.
struct HistoricalThermalContextBuffer: Sendable {
    static let retentionInterval: TimeInterval = 30 * 24 * 60 * 60
    static let maximumSampleCount = 100_000
    static let maximumObservationGap: TimeInterval = 90
    static let fullConfidenceDuration: TimeInterval = 30 * 60

    private struct Sample: Sendable {
        let timestamp: Date
        let maximum: Double
    }

    private var samples: [Sample] = []
    private var firstRetainedIndex = 0

    mutating func ingest(timestamp: Date, maximum: Double, now: Date = Date()) {
        guard Self.isValid(timestamp: timestamp, maximum: maximum, now: now) else { return }
        discardExpiredSamples(now: now)
        let sample = Sample(timestamp: timestamp, maximum: maximum)

        if let last = samples.last, timestamp <= last.timestamp {
            let index = insertionIndex(for: timestamp)
            if index < samples.count, samples[index].timestamp == timestamp {
                // A repeated or rounded CSV row must not add evidence. Keep
                // the hotter observation if live and saved values disagree.
                if maximum > samples[index].maximum { samples[index] = sample }
            } else {
                samples.insert(sample, at: index)
            }
        } else {
            samples.append(sample)
        }
        discardExpiredSamples(now: now)
    }

    /// Merge rather than replace: a disk read may finish after live sampling
    /// has already recorded the beginning of the current session.
    mutating func merge(records: [PersistentThermalRecord], now: Date) {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return }
        discardExpiredSamples(now: now)
        if firstRetainedIndex > 0 {
            samples.removeFirst(firstRetainedIndex)
            firstRetainedIndex = 0
        }
        for record in records where Self.isValid(timestamp: record.timestamp, maximum: record.maximum, now: now) {
            samples.append(Sample(timestamp: record.timestamp, maximum: record.maximum))
        }
        samples.sort { $0.timestamp < $1.timestamp }
        var writeIndex = 0
        for readIndex in samples.indices {
            let sample = samples[readIndex]
            if writeIndex > 0, samples[writeIndex - 1].timestamp == sample.timestamp {
                if sample.maximum > samples[writeIndex - 1].maximum {
                    samples[writeIndex - 1] = sample
                }
            } else {
                samples[writeIndex] = sample
                writeIndex += 1
            }
        }
        samples.removeSubrange(writeIndex..<samples.count)
        discardExpiredSamples(now: now)
    }

    mutating func context(now: Date) -> HistoricalThermalContext {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return .empty }
        discardExpiredSamples(now: now)
        // A wall-clock correction can temporarily move previously observed
        // samples into the future. They provide no evidence for this instant.
        let endIndex = upperBound(for: now)
        guard firstRetainedIndex < endIndex else { return .empty }

        var peak = 0.0
        var observations: [(temperature: Double, duration: TimeInterval)] = []
        observations.reserveCapacity(endIndex - firstRetainedIndex - 1)
        var observedDuration: TimeInterval = 0
        for index in firstRetainedIndex..<endIndex {
            let sample = samples[index]
            peak = max(peak, sample.maximum)
            guard index + 1 < endIndex else { continue }
            let duration = samples[index + 1].timestamp.timeIntervalSince(sample.timestamp)
            // Do not interpret time asleep, stopped, or disconnected as hours
            // at the temperature of the last available observation.
            guard duration > 0, duration <= Self.maximumObservationGap else { continue }
            observedDuration += duration
            observations.append((sample.maximum, duration))
        }

        var percentile95 = 0.0
        if observedDuration > 0 {
            observations.sort { $0.temperature < $1.temperature }
            let targetDuration = observedDuration * 0.95
            var cumulativeDuration: TimeInterval = 0
            for observation in observations {
                cumulativeDuration += observation.duration
                percentile95 = observation.temperature
                if cumulativeDuration >= targetDuration { break }
            }
        }
        let confidence = min(observedDuration / Self.fullConfidenceDuration, 1)
        let sustainedRisk = min(max((percentile95 - 72) / 28, 0), 1) * confidence
        // Retain the existing bounded response to a rare measured peak; sparse
        // data cannot claim the confidence of sustained, observed exposure.
        let peakRisk = min(max((peak - 88) / 16, 0), 1) * 0.65
        return HistoricalThermalContext(
            peakTemperature: peak,
            percentile95: percentile95,
            riskScore: max(sustainedRisk, peakRisk),
            sampleCount: endIndex - firstRetainedIndex,
            observedDuration: observedDuration,
            confidence: confidence
        )
    }

    mutating func reset() {
        samples.removeAll()
        firstRetainedIndex = 0
    }

    private static func isValid(timestamp: Date, maximum: Double, now: Date) -> Bool {
        now.timeIntervalSinceReferenceDate.isFinite && timestamp.timeIntervalSinceReferenceDate.isFinite
            && timestamp <= now && timestamp >= now.addingTimeInterval(-retentionInterval) && maximum.isFinite
            && ThermalSignalPolicy.validTemperatureRange.contains(maximum)
    }

    private mutating func discardExpiredSamples(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        while firstRetainedIndex < samples.count, samples[firstRetainedIndex].timestamp < cutoff {
            firstRetainedIndex += 1
        }
        let excess = samples.count - firstRetainedIndex - Self.maximumSampleCount
        if excess > 0 { firstRetainedIndex += excess }
        // Evict by moving a logical head. Compact occasionally so a long-lived
        // session does not shift 100,000 observations on every new append.
        if firstRetainedIndex == samples.count {
            samples.removeAll(keepingCapacity: true)
            firstRetainedIndex = 0
        } else if firstRetainedIndex >= 4_096, firstRetainedIndex >= samples.count / 2 {
            samples.removeFirst(firstRetainedIndex)
            firstRetainedIndex = 0
        }
    }

    private func insertionIndex(for timestamp: Date) -> Int {
        var lower = firstRetainedIndex
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].timestamp < timestamp {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    private func upperBound(for timestamp: Date) -> Int {
        var lower = firstRetainedIndex
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].timestamp <= timestamp {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}
