import Foundation

/// Prospective evaluation never feeds the optimizer. These constants describe
/// sampled coverage, not continuous physical temperature or sensor accuracy.
enum ThermalEvaluationPolicy {
    static let horizon: TimeInterval = 300
    static let maximumGap: TimeInterval = 60
    static let minimumCoverage = 0.90
    static let retention: TimeInterval = 7 * 24 * 60 * 60 + 60 * 60
    static let maximumRecords = 4_096
    static let maximumPayloadBytes = 32 * 1024

    static func validDate(_ date: Date) -> Bool { date.timeIntervalSince1970.isFinite }
    static func validTemperature(_ value: Double) -> Bool {
        value.isFinite && (5...115).contains(value)
    }

    static func captureReason(
        temperature: Double, slopePerSecond: Double, hasActiveWorkload: Bool
    ) -> ThermalEvaluationCaptureReason? {
        guard validTemperature(temperature) else { return nil }
        if temperature >= 85 { return .highTemperature }
        if temperature >= 70, slopePerSecond.isFinite, slopePerSecond >= 0.05 { return .rapidWarming }
        return hasActiveWorkload ? .activeWorkload : nil
    }
}

enum ThermalEvaluationCaptureReason: String, Codable, Sendable {
    case activeWorkload
    case highTemperature
    case rapidWarming
}

struct ThermalEvaluationForecast: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let issuedAt: Date
    let horizon: TimeInterval
    let initialTemperature: Double
    let isOnBattery: Bool
    let workloadCategory: String
    let neuralFeatures: [Double]
    let regressionFeatures: [Double]?
    let neuralPredictedPeak: Double
    let displayedNeuralPeak: Double
    let combinedPredictedPeak: Double?
    let combinedProfileID: String?
    let neuralModelIdentity: String
    let neuralTrainingSampleCount: Int
    let regressionTrainingSampleCount: Int
    let appVersion: String
    /// Older forecasts predate the capture policy and retain their original estimate.
    var captureReason: ThermalEvaluationCaptureReason? = nil

    var targetAt: Date { issuedAt.addingTimeInterval(horizon) }

    var isValid: Bool {
        ThermalEvaluationPolicy.validDate(issuedAt) && horizon == ThermalEvaluationPolicy.horizon
            && ThermalEvaluationPolicy.validTemperature(initialTemperature) && neuralFeatures.count == 10
            && neuralFeatures.allSatisfy { $0.isFinite && abs($0) <= 1.2 }
            && (regressionFeatures == nil
                || (regressionFeatures?.count == 9
                    && regressionFeatures?.allSatisfy { $0.isFinite && abs($0) <= 1.2 } == true))
            && ThermalEvaluationPolicy.validTemperature(neuralPredictedPeak)
            && ThermalEvaluationPolicy.validTemperature(displayedNeuralPeak)
            && (combinedPredictedPeak == nil
                || combinedPredictedPeak.map(ThermalEvaluationPolicy.validTemperature) == true)
            && (combinedPredictedPeak == nil || regressionFeatures != nil)
            && (combinedProfileID?.utf8.count ?? 0) <= 255 && neuralModelIdentity.utf8.count == 64
            && neuralModelIdentity.allSatisfy { $0.isHexDigit } && neuralTrainingSampleCount >= 0
            && regressionTrainingSampleCount >= 0 && workloadCategory.utf8.count <= 100 && !appVersion.isEmpty
            && appVersion.utf8.count <= 100
            && (captureReason == nil
                || (neuralPredictedPeak >= initialTemperature
                    && displayedNeuralPeak >= initialTemperature
                    && (combinedPredictedPeak ?? initialTemperature) >= initialTemperature))
    }
}

/// Exact cached neural inputs/output and model identity at emission time.
/// Capture this before an optimizer update to preserve forecast provenance.
struct ThermalEvaluationNeuralEvidence: Sendable {
    let features: [Double]
    let predictedPeak: Double
    let displayedPeak: Double
    let modelIdentity: String
    let trainingSampleCount: Int
    let workloadCategory: String
}

enum ThermalEvaluationStatus: String, Codable, Sendable {
    case pending
    case completed
    case discarded
}

enum ThermalEvaluationDiscardReason: String, Codable, Sendable {
    case observationGap
    case invalidTelemetry
    case clockReversal
    case powerSourceChanged
    case insufficientCoverage
    case lifecycle
    case disabled
    case reset
    case restarted
}

struct ThermalEvaluationRecord: Codable, Sendable, Equatable, Identifiable {
    static let schemaVersion = 1

    let schemaVersion: Int
    let forecast: ThermalEvaluationForecast
    let status: ThermalEvaluationStatus
    let closedAt: Date?
    let observedThrough: Date
    let observedPeak: Double?
    let observedSampleCount: Int
    let coverage: Double
    let discardReason: ThermalEvaluationDiscardReason?

    var id: UUID { forecast.id }

    var isValid: Bool {
        guard schemaVersion == Self.schemaVersion, forecast.isValid,
            ThermalEvaluationPolicy.validDate(observedThrough),
            observedThrough >= forecast.issuedAt, observedThrough <= forecast.targetAt,
            observedSampleCount > 0, observedSampleCount <= 100_000,
            coverage.isFinite, (0...1).contains(coverage),
            abs(coverage - observedThrough.timeIntervalSince(forecast.issuedAt) / forecast.horizon) < 1e-8,
            closedAt == nil
                || (closedAt.map(ThermalEvaluationPolicy.validDate) == true && closedAt! >= forecast.issuedAt)
        else { return false }
        switch status {
        case .pending:
            return closedAt == nil && observedPeak == nil && discardReason == nil
        case .completed:
            return closedAt != nil && closedAt! >= forecast.targetAt
                && closedAt!.timeIntervalSince(forecast.targetAt) <= ThermalEvaluationPolicy.maximumGap
                && coverage >= ThermalEvaluationPolicy.minimumCoverage
                && observedPeak.map(ThermalEvaluationPolicy.validTemperature) == true
                && observedPeak! >= forecast.initialTemperature && discardReason == nil
        case .discarded:
            return closedAt != nil && observedPeak == nil && discardReason != nil
        }
    }

    func discarded(reason: ThermalEvaluationDiscardReason, at date: Date) -> Self {
        Self(
            schemaVersion: schemaVersion, forecast: forecast, status: .discarded,
            closedAt: max(ThermalEvaluationPolicy.validDate(date) ? date : observedThrough, observedThrough),
            observedThrough: observedThrough, observedPeak: nil,
            observedSampleCount: observedSampleCount, coverage: coverage, discardReason: reason)
    }
}

/// One non-overlapping forecast at a time. Observations after the forecast's
/// deadline can close the window but can never supply its peak or features.
struct ThermalEvaluationTracker: Sendable {
    private struct Pending: Sendable {
        let forecast: ThermalEvaluationForecast
        var lastObservation: Date
        var peak: Double
        var sampleCount: Int

        var coverage: Double { lastObservation.timeIntervalSince(forecast.issuedAt) / forecast.horizon }
        var record: ThermalEvaluationRecord {
            ThermalEvaluationRecord(
                schemaVersion: 1, forecast: forecast, status: .pending,
                closedAt: nil, observedThrough: lastObservation, observedPeak: nil,
                observedSampleCount: sampleCount, coverage: coverage, discardReason: nil)
        }
    }

    private var pending: Pending?
    var isAwaitingOutcome: Bool { pending != nil }

    mutating func issue(_ forecast: ThermalEvaluationForecast) -> ThermalEvaluationRecord? {
        guard pending == nil, forecast.isValid else { return nil }
        let next = Pending(
            forecast: forecast, lastObservation: forecast.issuedAt,
            peak: forecast.initialTemperature, sampleCount: 1)
        pending = next
        return next.record
    }

    mutating func observe(temperature: Double, isOnBattery: Bool, at date: Date) -> ThermalEvaluationRecord? {
        guard var current = pending else { return nil }
        guard ThermalEvaluationPolicy.validDate(date), ThermalEvaluationPolicy.validTemperature(temperature) else {
            return discard(reason: .invalidTelemetry, at: date)
        }
        let gap = date.timeIntervalSince(current.lastObservation)
        guard gap >= 0 else { return discard(reason: .clockReversal, at: date) }
        guard gap <= ThermalEvaluationPolicy.maximumGap else { return discard(reason: .observationGap, at: date) }
        guard isOnBattery == current.forecast.isOnBattery else {
            return discard(reason: .powerSourceChanged, at: date)
        }
        if date <= current.forecast.targetAt, gap > 0 {
            current.lastObservation = date
            current.peak = max(current.peak, temperature)
            current.sampleCount += 1
        }
        pending = current
        guard date >= current.forecast.targetAt else { return nil }
        pending = nil
        guard current.coverage >= ThermalEvaluationPolicy.minimumCoverage else {
            return current.record.discarded(reason: .insufficientCoverage, at: date)
        }
        return ThermalEvaluationRecord(
            schemaVersion: 1, forecast: current.forecast, status: .completed,
            closedAt: date, observedThrough: current.lastObservation, observedPeak: current.peak,
            observedSampleCount: current.sampleCount, coverage: current.coverage, discardReason: nil)
    }

    mutating func discard(reason: ThermalEvaluationDiscardReason, at date: Date) -> ThermalEvaluationRecord? {
        guard let current = pending else { return nil }
        pending = nil
        return current.record.discarded(reason: reason, at: date)
    }
}

struct ThermalEvaluationErrorMetrics: Codable, Sendable, Equatable {
    let sampleCount: Int
    let meanAbsoluteErrorCelsius: Double?
    let rootMeanSquaredErrorCelsius: Double?
    /// Positive means the forecast exceeded the observed peak.
    let signedBiasCelsius: Double?
    let meanCoverage: Double?

    static let empty = Self(
        sampleCount: 0, meanAbsoluteErrorCelsius: nil,
        rootMeanSquaredErrorCelsius: nil, signedBiasCelsius: nil, meanCoverage: nil)

    fileprivate init(records: [ThermalEvaluationRecord], prediction: (ThermalEvaluationForecast) -> Double?) {
        let samples = records.compactMap { record -> (Double, Double)? in
            guard record.status == .completed, let observed = record.observedPeak,
                let predicted = prediction(record.forecast)
            else { return nil }
            return (predicted - observed, record.coverage)
        }
        guard !samples.isEmpty else { self = .empty; return }
        let count = Double(samples.count)
        sampleCount = samples.count
        meanAbsoluteErrorCelsius = samples.reduce(0) { $0 + abs($1.0) } / count
        rootMeanSquaredErrorCelsius = sqrt(samples.reduce(0) { $0 + $1.0 * $1.0 } / count)
        signedBiasCelsius = samples.reduce(0) { $0 + $1.0 } / count
        meanCoverage = samples.reduce(0) { $0 + $1.1 } / count
    }

    private init(
        sampleCount: Int, meanAbsoluteErrorCelsius: Double?, rootMeanSquaredErrorCelsius: Double?,
        signedBiasCelsius: Double?, meanCoverage: Double?
    ) {
        self.sampleCount = sampleCount
        self.meanAbsoluteErrorCelsius = meanAbsoluteErrorCelsius
        self.rootMeanSquaredErrorCelsius = rootMeanSquaredErrorCelsius
        self.signedBiasCelsius = signedBiasCelsius
        self.meanCoverage = meanCoverage
    }
}

struct ThermalEvaluationModelMetrics: Codable, Sendable, Equatable {
    let combined: ThermalEvaluationErrorMetrics
    let neural: ThermalEvaluationErrorMetrics
    /// Baseline across all completed forecasts, matching the neural cohort.
    let currentTemperatureBaseline: ThermalEvaluationErrorMetrics
    /// Baseline only where a combined forecast exists. Comparing the combined
    /// model against all outcomes would mix different evaluation cohorts.
    let combinedCurrentTemperatureBaseline: ThermalEvaluationErrorMetrics

    fileprivate init(records: [ThermalEvaluationRecord]) {
        combined = ThermalEvaluationErrorMetrics(records: records, prediction: \.combinedPredictedPeak)
        neural = ThermalEvaluationErrorMetrics(records: records, prediction: \.neuralPredictedPeak)
        currentTemperatureBaseline = ThermalEvaluationErrorMetrics(records: records, prediction: \.initialTemperature)
        combinedCurrentTemperatureBaseline = ThermalEvaluationErrorMetrics(records: records) { forecast in
            forecast.combinedPredictedPeak == nil ? nil : forecast.initialTemperature
        }
    }

    private enum CodingKeys: String, CodingKey {
        case combined, neural, currentTemperatureBaseline, combinedCurrentTemperatureBaseline
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        combined = try values.decode(ThermalEvaluationErrorMetrics.self, forKey: .combined)
        neural = try values.decode(ThermalEvaluationErrorMetrics.self, forKey: .neural)
        currentTemperatureBaseline = try values.decode(
            ThermalEvaluationErrorMetrics.self, forKey: .currentTemperatureBaseline)
        // Old exports lack the paired denominator. Keep it unavailable rather
        // than incorrectly treating their global baseline as a paired result.
        combinedCurrentTemperatureBaseline =
            try values.decodeIfPresent(
                ThermalEvaluationErrorMetrics.self, forKey: .combinedCurrentTemperatureBaseline) ?? .empty
    }
}

struct ThermalEvaluationWindowMetrics: Codable, Sendable, Equatable {
    let overall: ThermalEvaluationModelMetrics
    let onBattery: ThermalEvaluationModelMetrics
    let onExternalPower: ThermalEvaluationModelMetrics
    let emittedCount: Int
    let pendingCount: Int
    let discardedCount: Int

    fileprivate init(records: [ThermalEvaluationRecord]) {
        overall = ThermalEvaluationModelMetrics(records: records)
        onBattery = ThermalEvaluationModelMetrics(records: records.filter { $0.forecast.isOnBattery })
        onExternalPower = ThermalEvaluationModelMetrics(records: records.filter { !$0.forecast.isOnBattery })
        emittedCount = records.count
        pendingCount = records.filter { $0.status == .pending }.count
        discardedCount = records.filter { $0.status == .discarded }.count
    }
}

struct ThermalEvaluationSnapshot: Codable, Sendable, Equatable {
    let generatedAt: Date
    let last24Hours: ThermalEvaluationWindowMetrics
    let last7Days: ThermalEvaluationWindowMetrics
    let storageIssue: String?

    static let empty = Self(records: [], now: .distantPast)

    init(records: [ThermalEvaluationRecord], now: Date, storageIssue: String? = nil) {
        generatedAt = now
        self.storageIssue = storageIssue
        let eligible = records.filter {
            $0.isValid && $0.forecast.issuedAt <= now && ($0.closedAt == nil || $0.closedAt! <= now)
        }
        last24Hours = ThermalEvaluationWindowMetrics(
            records: eligible.filter {
                $0.forecast.issuedAt >= now.addingTimeInterval(-24 * 60 * 60)
            })
        last7Days = ThermalEvaluationWindowMetrics(
            records: eligible.filter {
                $0.forecast.issuedAt >= now.addingTimeInterval(-7 * 24 * 60 * 60)
            })
    }
}

struct ThermalEvaluationExport: Codable, Sendable {
    let schemaVersion: Int
    let timestampEncoding: String
    let exportedAt: Date
    let snapshot: ThermalEvaluationSnapshot
    let records: [ThermalEvaluationRecord]
}
