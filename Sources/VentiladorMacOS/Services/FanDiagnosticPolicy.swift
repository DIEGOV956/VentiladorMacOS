import Foundation
import VentiladorXPCProtocol

/// A bounded observation of tachometer response, not a mechanical diagnosis.
/// These thresholds are application heuristics, not manufacturer tolerances.
enum FanDiagnosticPolicy {
    static let observationDuration: TimeInterval = 12
    static let sampleInterval: TimeInterval = 0.5
    static let minimumSamples = 3
    static let maximumRecentSampleGap: TimeInterval = 2

    enum Interruption: Error {
        case controlUnavailable
        case telemetryUnavailable
        case thermalDemand
        case automaticRecoveryUnconfirmed
    }

    struct AutomaticRecoveryStatus: Decodable {
        let automaticRecoveryPending: Bool
        let lastAutomaticRecoverySucceeded: Bool
        let manualFanIndices: [Int]
        let pendingFanIndices: [Int]
        let powerTransitionSafetyActive: Bool

        var isConfirmed: Bool {
            !automaticRecoveryPending && lastAutomaticRecoverySucceeded && manualFanIndices.isEmpty
                && pendingFanIndices.isEmpty && !powerTransitionSafetyActive
        }
    }

    struct Sample: Equatable, Sendable {
        let elapsed: TimeInterval
        let rpm: Double
    }

    struct Assessment: Equatable, Sendable {
        let outcome: FanTestOutcome
        let peakRPM: Double
        let sampleCount: Int
        let duration: TimeInterval
        let observedRiseRPMPerSecond: Double?
    }

    static func validatedRPM(_ rpm: Double?, maximumRPM: Double) -> Double? {
        guard let rpm, rpm.isFinite, maximumRPM.isFinite, maximumRPM > 0,
            rpm >= 0, rpm <= maximumRPM * 1.15
        else { return nil }
        return rpm
    }

    static func targetRPM(baseline: Double, minimumRPM: Double, maximumRPM: Double) -> Double? {
        guard FanRPMRangePolicy.isValid(minimumRPM: minimumRPM, maximumRPM: maximumRPM),
            validatedRPM(baseline, maximumRPM: maximumRPM) != nil
        else { return nil }
        // Never deliberately slow a running fan to create an artificial response.
        let increase = max(600, (maximumRPM - minimumRPM) * 0.20)
        return min(maximumRPM, max(minimumRPM, baseline + increase))
    }

    /// Diagnostic sampling pauses the normal target ramp. If fresh thermal
    /// demand outgrows the fixed observation target, return control to macOS
    /// instead of holding the lower target or treating a changed test as valid.
    static func shouldAbortForThermalDemand(
        targetRPM: Double,
        controlTemperature: Double,
        minimumRPM: Double,
        maximumRPM: Double
    ) -> Bool {
        guard FanRPMRangePolicy.isValid(minimumRPM: minimumRPM, maximumRPM: maximumRPM),
            targetRPM.isFinite, (minimumRPM...maximumRPM).contains(targetRPM),
            controlTemperature.isFinite,
            ThermalSignalPolicy.validTemperatureRange.contains(controlTemperature)
        else { return true }
        return FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: targetRPM, controlTemperature: controlTemperature,
            minimumRPM: minimumRPM, maximumRPM: maximumRPM
        ) > targetRPM
    }

    static func assess(baseline: Double, target: Double, maximumRPM: Double, samples: [Sample]) -> Assessment {
        var previousElapsed: TimeInterval = 0
        let valid = samples.filter { sample in
            guard sample.elapsed.isFinite, sample.elapsed > previousElapsed,
                validatedRPM(sample.rpm, maximumRPM: maximumRPM) != nil
            else { return false }
            previousElapsed = sample.elapsed
            return true
        }
        let peak = valid.max(by: { $0.rpm < $1.rpm })
        let lastElapsed = samples.last?.elapsed ?? 0
        let duration = lastElapsed.isFinite && lastElapsed > 0 ? lastElapsed : 0
        let tolerance = max(150, target * 0.05)
        let recent = valid.suffix(minimumSamples)
        // Missing reads at the end must not reuse earlier successful samples.
        let hasRecentReadings = Array(recent) == Array(samples.suffix(minimumSamples))
        let recentReadingsAreContinuous = zip(recent, recent.dropFirst()).allSatisfy { pair in
            pair.1.elapsed - pair.0.elapsed <= maximumRecentSampleGap
        }
        let sufficientData =
            valid.count >= minimumSamples && duration >= 1 && hasRecentReadings && recentReadingsAreContinuous
            && duration <= observationDuration + maximumRecentSampleGap
        let hasExcitation = target - baseline >= max(180, maximumRPM * 0.03)
        let outcome: FanTestOutcome
        if !sufficientData || validatedRPM(baseline, maximumRPM: maximumRPM) == nil || !target.isFinite || target <= 0
            || target > maximumRPM
        {
            outcome = .inconclusive
        } else if !hasExcitation {
            // A fan already near its ceiling cannot demonstrate acceleration.
            outcome =
                recent.allSatisfy { $0.rpm > 0 && $0.rpm >= target - tolerance }
                ? .rotationObserved : .inconclusive
        } else {
            outcome =
                recent.allSatisfy { $0.rpm >= target - tolerance && $0.rpm >= baseline + 180 }
                ? .responseObserved : .inconclusive
        }
        let rise: Double?
        if outcome == .responseObserved, let peak, peak.elapsed > 0 {
            rise = max(0, peak.rpm - baseline) / peak.elapsed
        } else {
            rise = nil
        }
        return Assessment(
            outcome: outcome, peakRPM: peak?.rpm ?? (baseline.isFinite ? max(0, baseline) : 0),
            sampleCount: valid.count, duration: duration,
            observedRiseRPMPerSecond: rise)
    }
}
