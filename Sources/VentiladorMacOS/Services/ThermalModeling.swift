// ThermalModeling.swift
// Consolidated thermal modeling, forecasting, baseline calibration, and regression models.

import Foundation
import Combine
import Accelerate

// MARK: - Thermal Headroom

struct ThermalHeadroom {
    // Conservative app reference, not a published universal chip throttle limit.
    static let protectionReferenceTemperature: Double = 96.0
    static let warningTemp:      Double = 82.0
    static let stressTemp:       Double = 75.0

    /// Estimated margin to the app's protection reference; not a hardware diagnosis.
    static func fraction(for temp: Double) -> Double {
        // Missing or corrupt sensor data must never be interpreted as a cool
        // system by safety-related callers.
        guard temp.isFinite else { return 0 }
        let usableRange = protectionReferenceTemperature - 40.0
        return max(0, min(1, (protectionReferenceTemperature - temp) / usableRange))
    }

    /// Cooling urgency (0.0 = none, 1.0 = maximum urgency)
    /// Combines current temperature with heating rate trend.
    static func urgency(temp: Double, slopePerSecond: Double) -> Double {
        let headroom     = fraction(for: temp)
        // Positive trend penalises future headroom
        let validSlope = slopePerSecond.isFinite ? slopePerSecond : 0
        let trendPenalty = max(validSlope * 8.0, 0)  // °C/s → penalty
        return min((1.0 - headroom) + trendPenalty * 0.35, 1.0)
    }

    /// Guaranteed minimum RPM based on current headroom (safety layer).
    static func guaranteedMinRPM(
        temp: Double,
        minRPM: Double,
        maxRPM: Double
    ) -> Double {
        let safeMinimum = minRPM.isFinite ? max(minRPM, 0) : 0
        let safeMaximum = maxRPM.isFinite ? max(maxRPM, safeMinimum) : safeMinimum
        let u       = urgency(temp: temp, slopePerSecond: 0)
        let range   = safeMaximum - safeMinimum
        switch u {
        case 0..<0.30:    return safeMinimum                         // Cool: minimum only
        case 0.30..<0.55: return safeMinimum + range * 0.20        // Warm: 20% range
        case 0.55..<0.75: return safeMinimum + range * 0.45        // Hot: 45% range
        case 0.75..<0.90: return safeMinimum + range * 0.70        // Very Hot: 70% range
        default:          return safeMinimum + range * 0.90        // Critical: 90% range
        }
    }

    /// Alert message if temperature is concerning.
    static func alertMessage(for temp: Double) -> String? {
        guard temp.isFinite else { return nil }
        switch temp {
        case 85..<90:  return "Temperatura alta (\(Int(temp))°C) — throttling posible pronto"
        case 90..<94:  return "⚠️ Temperatura muy alta (\(Int(temp))°C) — considera cerrar apps"
        case 94...:    return "Temperatura crítica según el umbral de la app (\(Int(temp))°C) — comprueba el estado térmico de macOS"
        default:       return nil
        }
    }
}

// MARK: - Thermal Budget

struct ThermalBudget: Sendable {
    let comfortTempOffset: Double    // Added to base threshold (positive = more tolerant)
    let maxRPMFraction: Double       // Fraction of max RPM allowed (0..1)
    let preRampFraction: Double      // Scales learningEngine pre-ramp (0..1)
    let description: String
    let icon: String
}

struct ThermalBudgetManager {
    /// Computes the optimal thermal budget based on battery level.
    static func calculate(
        batteryLevel: Double,         // 0.0 .. 1.0
        isOnExternalPower: Bool,
        currentTemp: Double
    ) -> ThermalBudget {
        let safeBatteryLevel = batteryLevel.isFinite
            ? min(max(batteryLevel, 0), 1)
            : 0

        // Rule 1: thermal emergency has absolute priority
        if !currentTemp.isFinite || currentTemp >= 88.0 {
            return ThermalBudget(
                comfortTempOffset: -5.0,   // React faster
                maxRPMFraction:    1.00,
                preRampFraction:   1.00,
                description:       "Emergencia térmica — sin restricciones",
                icon:              "flame.fill"
            )
        }

        // External power is independent of whether the battery is charging.
        if isOnExternalPower {
            return ThermalBudget(
                comfortTempOffset: 0.0,
                maxRPMFraction:    1.00,
                preRampFraction:   1.00,
                description:       "Alimentación externa — presupuesto completo",
                icon:              "bolt.fill"
            )
        }

        // Rule 3: battery budget
        switch safeBatteryLevel {
        case 0.75...:
            return ThermalBudget(
                comfortTempOffset: 0.0,
                maxRPMFraction:    0.92,
                preRampFraction:   0.90,
                description:       "Batería buena (\(Int(safeBatteryLevel*100))%)",
                icon:              "battery.100"
            )
        case 0.50..<0.75:
            return ThermalBudget(
                comfortTempOffset: 3.0,    // Tolerate 3°C more
                maxRPMFraction:    0.80,
                preRampFraction:   0.75,
                description:       "Batería media (\(Int(safeBatteryLevel*100))%) — equilibrado",
                icon:              "battery.50"
            )
        case 0.25..<0.50:
            return ThermalBudget(
                comfortTempOffset: 7.0,    // Tolerate 7°C more
                maxRPMFraction:    0.65,
                preRampFraction:   0.55,
                description:       "Batería baja (\(Int(safeBatteryLevel*100))%) — ahorro",
                icon:              "battery.25"
            )
        default:
            return ThermalBudget(
                comfortTempOffset: 11.0,   // Tolerate 11°C more
                maxRPMFraction:    0.50,
                preRampFraction:   0.30,
                description:       "Batería crítica (\(Int(safeBatteryLevel*100))%) — mínimo",
                icon:              "battery.0"
            )
        }
    }
}

// MARK: - Ambient Baseline Calibrator

@MainActor
final class AmbientBaselineCalibrator: ObservableObject {
    @Published private(set) var ambientOffset: Double = 0.0
    @Published private(set) var calibratedIdleTemp: Double = 38.0
    @Published private(set) var isHotEnvironment: Bool = false

    private var idleSamples: [Double] = []
    private let maxSamples = 90   // 3 minutes at 2s interval

    private var historicalBaseline: Double {
        get {
            let v = UserDefaults.standard.double(forKey: "thermalIdleBaseline")
            return v > 20 ? v : 38.0
        }
        set { UserDefaults.standard.set(newValue, forKey: "thermalIdleBaseline") }
    }

    func update(
        currentTemp: Double,
        isHeavyAppActive: Bool,
        isAnyFanAboveMinimum: Bool
    ) {
        let wasHotEnvironment = isHotEnvironment

        // Collect samples only when idle
        guard !isHeavyAppActive,
              !isAnyFanAboveMinimum,
              currentTemp.isFinite,
              (5...115).contains(currentTemp) else { return }

        idleSamples.append(currentTemp)
        if idleSamples.count > maxSamples { idleSamples.removeFirst() }
        guard idleSamples.count >= 25 else { return }

        // 10% trimmed mean to reject outliers
        let sorted  = idleSamples.sorted()
        let trim    = max(1, idleSamples.count / 10)
        let trimmed = Array(sorted.dropFirst(trim).dropLast(trim))
        let current = trimmed.reduce(0, +) / Double(trimmed.count)
        calibratedIdleTemp = current

        if current < historicalBaseline {
            let clamped = max(current, 20.0)
            if clamped < historicalBaseline {
                historicalBaseline = clamped
                AppLogger.monitor.info(
                    "Ambient historical baseline lowered to \(clamped, format: .fixed(precision: 1)) °C"
                )
            }
        } else if current > historicalBaseline {
            let drift = (current - historicalBaseline) * 0.00005
            let newBaseline = min(historicalBaseline + drift, 44.0)
            if newBaseline != historicalBaseline {
                historicalBaseline = newBaseline
            }
        }

        ambientOffset    = max(current - historicalBaseline, 0.0)
        isHotEnvironment = ambientOffset > 5.0

        if isHotEnvironment && !wasHotEnvironment {
            AppLogger.monitor.notice(
                "Warm ambient detected: +\(self.ambientOffset, format: .fixed(precision: 1)) °C over baseline \(self.historicalBaseline, format: .fixed(precision: 1)) °C"
            )
        }
    }

    func adjustedComfortTemp(_ base: Double) -> Double {
        base + ambientOffset * 0.60
    }

    func adjustedSilentTemp(_ base: Double) -> Double {
        base + ambientOffset * 0.50
    }

    func resetBaseline() {
        historicalBaseline = 38.0
        idleSamples = []
        ambientOffset = 0.0
        calibratedIdleTemp = 38.0
        isHotEnvironment = false
    }
}

// MARK: - Linear Regression Forecaster

struct LinearRegressionForecaster {
    /// Fits y = mx + b. Returns (slope m, intercept b, R²).
    static func fit(
        _ points: [(t: Double, temp: Double)]
    ) -> (m: Double, b: Double, r2: Double) {
        guard points.count >= 3 else {
            let lastValid = points.last(where: { $0.t.isFinite && $0.temp.isFinite })?.temp
            return (0, lastValid ?? 40, 0)
        }

        var tValues = [Double]()
        tValues.reserveCapacity(points.count)
        var yValues = [Double]()
        yValues.reserveCapacity(points.count)
        var lastTemp: Double = 40

        for point in points {
            if point.t.isFinite && point.temp.isFinite {
                tValues.append(point.t)
                yValues.append(point.temp)
                lastTemp = point.temp
            }
        }
        let count = tValues.count
        guard count >= 3 else { return (0, count > 0 ? lastTemp : 40, 0) }

        let n = vDSP_Length(count)
        var xMean = 0.0
        var yMean = 0.0
        vDSP_meanvD(tValues, 1, &xMean, n)
        vDSP_meanvD(yValues, 1, &yMean, n)
        guard xMean.isFinite, yMean.isFinite else { return (0, 40, 0) }

        var xDiff = [Double](repeating: 0, count: count)
        var yDiff = [Double](repeating: 0, count: count)
        var xMeanVar = xMean
        var yMeanVar = yMean
        vDSP_vsubD(&xMeanVar, 0, tValues, 1, &xDiff, 1, n)
        vDSP_vsubD(&yMeanVar, 0, yValues, 1, &yDiff, 1, n)

        var xVariance = 0.0
        var covariance = 0.0
        vDSP_svesqD(xDiff, 1, &xVariance, n)
        vDSP_dotprD(xDiff, 1, yDiff, 1, &covariance, n)

        guard xVariance.isFinite,
              covariance.isFinite,
              xVariance > 0.001 else { return (0, yMean, 0) }

        let m = covariance / xVariance
        let b = yMean - m * xMean
        guard m.isFinite, b.isFinite else { return (0, yMean, 0) }

        var ssTot = 0.0
        vDSP_svesqD(yDiff, 1, &ssTot, n)

        // Reuse xDiff buffer for yHat (m * t + b)
        var mVar = m
        var bVar = b
        vDSP_vsmsaD(tValues, 1, &mVar, &bVar, &xDiff, 1, n)

        // Reuse yDiff buffer for residuals (y - yHat)
        vDSP_vsubD(xDiff, 1, yValues, 1, &yDiff, 1, n)

        var ssRes = 0.0
        vDSP_svesqD(yDiff, 1, &ssRes, n)

        let rawR2 = ssTot > 0 ? 1 - ssRes / ssTot : 0
        let r2 = rawR2.isFinite ? min(max(rawR2, 0), 1) : 0

        return (m, b, r2)
    }

    /// Immutable fit shared by all horizons and thresholds of one update.
    struct PreparedForecast {
        let slopePerSecond: Double
        let r2: Double
        let latestTemperature: Double
        let sampleAge: TimeInterval

        func predict(
            secondsAhead: Double,
            minR2: Double = 0.60
        ) -> (predictedTemp: Double, slopePerSecond: Double, r2: Double)? {
            guard secondsAhead.isFinite,
                  secondsAhead >= 0,
                  minR2.isFinite,
                  (0...1).contains(minR2),
                  slopePerSecond.isFinite,
                  r2 >= minR2 else { return nil }

            // Anchor to the latest real sample, including its elapsed age.
            let predicted = latestTemperature + slopePerSecond * (sampleAge + secondsAhead)
            guard predicted.isFinite else { return nil }
            return (min(max(predicted, 5), 115), slopePerSecond, r2)
        }

        func secondsToThreshold(_ threshold: Double) -> Double? {
            guard threshold.isFinite, threshold >= 20.0,
                  let current = predict(secondsAhead: 0),
                  current.slopePerSecond > 0.02 else { return nil }
            guard threshold > current.predictedTemp else { return 0 }

            let seconds = (threshold - current.predictedTemp) / current.slopePerSecond
            guard seconds.isFinite, seconds >= 0, seconds <= 7200 else { return nil }
            return seconds
        }

        func trend() -> TrendStatus {
            guard let current = predict(secondsAhead: 0, minR2: 0.50) else { return .stable }
            let slopePerMin = current.slopePerSecond * 60
            switch slopePerMin {
            case ...(-1.0):       return .cooling
            case (-1.0)..<(0.5):  return .stable
            case (0.5)..<(2.5):   return .rising
            default:              return .rapidRising
            }
        }
    }

    static func prepare(
        history: [(date: Date, temperature: Double)],
        now: Date = Date()
    ) -> PreparedForecast? {
        let cutoff = now.addingTimeInterval(-90)
        let latestAllowedDate = now.addingTimeInterval(1)
        let recent = history
            .filter {
                $0.temperature.isFinite &&
                    $0.date > cutoff &&
                    $0.date <= latestAllowedDate
            }
            .sorted { $0.date < $1.date }
        guard recent.count >= 4,
              let first = recent.first,
              let last = recent.last else { return nil }

        let t0 = first.date
        let points = recent.map { (
            t: $0.date.timeIntervalSince(t0),
            temp: $0.temperature
        ) }

        let (m, _, r2) = fit(points)
        guard m.isFinite else { return nil }

        let sampleAge = max(now.timeIntervalSince(last.date), 0)
        return PreparedForecast(
            slopePerSecond: m,
            r2: r2,
            latestTemperature: last.temperature,
            sampleAge: sampleAge
        )
    }

    /// Predicts temperature secondsAhead from now.
    static func predict(
        history: [(date: Date, temperature: Double)],
        secondsAhead: Double,
        minR2: Double = 0.60,
        now: Date = Date()
    ) -> (predictedTemp: Double, slopePerSecond: Double, r2: Double)? {
        guard secondsAhead.isFinite,
              secondsAhead >= 0,
              minR2.isFinite,
              (0...1).contains(minR2) else { return nil }
        return prepare(history: history, now: now)?.predict(secondsAhead: secondsAhead, minR2: minR2)
    }

    static func secondsToThreshold(
        history: [(date: Date, temperature: Double)],
        threshold: Double,
        now: Date = Date()
    ) -> Double? {
        guard threshold.isFinite, threshold >= 20.0 else { return nil }
        return prepare(history: history, now: now)?.secondsToThreshold(threshold)
    }

    enum TrendStatus: String {
        case rising      = "Subiendo"
        case stable      = "Estable"
        case cooling     = "Enfriando"
        case rapidRising = "Subida rápida ⚠️"
    }

    static func trend(
        history: [(date: Date, temperature: Double)],
        now: Date = Date()
    ) -> TrendStatus {
        prepare(history: history, now: now)?.trend() ?? .stable
    }
}

// MARK: - Short-horizon control intelligence

struct ThermalTrajectoryAssessment: Equatable, Sendable {
    let predictedTemperature30s: Double?
    let slopePerMinute: Double
    let confidence: Double
    let anticipatoryFloorFraction: Double

    var isActivelyAnticipating: Bool {
        anticipatoryFloorFraction >= 0.05
    }
}

/// Converts a statistically credible 30-second forecast into a bounded RPM
/// floor. It never lowers the reactive PID or physical safety floor.
enum ThermalTrajectoryPolicy {
    static func assess(
        currentTemperature: Double,
        predictedTemperature30s: Double?,
        slopePerMinute: Double,
        confidence: Double
    ) -> ThermalTrajectoryAssessment {
        let safeSlope = slopePerMinute.isFinite ? slopePerMinute : 0
        let safeConfidence = confidence.isFinite ? min(max(confidence, 0), 1) : 0
        guard currentTemperature.isFinite,
              ThermalSignalPolicy.validTemperatureRange.contains(currentTemperature),
              let predictedTemperature30s,
              predictedTemperature30s.isFinite,
              ThermalSignalPolicy.validTemperatureRange.contains(predictedTemperature30s),
              safeConfidence >= 0.50,
              safeSlope >= 0.35,
              predictedTemperature30s >= currentTemperature + 0.20,
              predictedTemperature30s >= 58 || safeSlope >= 1.5 else {
            return ThermalTrajectoryAssessment(
                predictedTemperature30s: predictedTemperature30s,
                slopePerMinute: safeSlope,
                confidence: safeConfidence,
                anticipatoryFloorFraction: 0
            )
        }

        let temperaturePressure = min(max((predictedTemperature30s - 55) / 35, 0), 1)
        let slopePressure = min(max((safeSlope - 0.35) / 4.0, 0), 1)
        let reliability = 0.45 + 0.55 * safeConfidence
        let rawFloor = (0.12 + 0.48 * temperaturePressure + 0.20 * slopePressure) * reliability

        return ThermalTrajectoryAssessment(
            predictedTemperature30s: predictedTemperature30s,
            slopePerMinute: safeSlope,
            confidence: safeConfidence,
            anticipatoryFloorFraction: min(max(rawFloor, 0), 0.80)
        )
    }
}

// MARK: - Thermal Forecast Service

@MainActor
final class ThermalForecastService: ObservableObject {
    private(set) var temp30s: Double? = nil
    private(set) var temp60s: Double? = nil
    private(set) var secondsToWarning: Double? = nil
    private(set) var secondsToThrottle: Double? = nil
    private(set) var slopePerMinute: Double = 0
    private(set) var trend: LinearRegressionForecaster.TrendStatus = .stable
    private(set) var r2: Double = 0

    func update(history: [(date: Date, temperature: Double)], now: Date = Date()) {
        let prepared = LinearRegressionForecaster.prepare(history: history, now: now)
        let nextTrend = prepared?.trend() ?? .stable
        let next30 = prepared?.predict(secondsAhead: 30)
        let next60 = prepared?.predict(secondsAhead: 60)?.predictedTemp
        let nextWarning = prepared?.secondsToThreshold(75.0)
        let nextThrottle = prepared?.secondsToThreshold(92.0)

        let nextSlope = (next30?.slopePerSecond ?? 0) * 60
        let nextR2 = next30?.r2 ?? 0
        guard nextTrend != trend ||
                differs(temp30s, next30?.predictedTemp, tolerance: 0.2) ||
                differs(temp60s, next60, tolerance: 0.2) ||
                differs(secondsToWarning, nextWarning, tolerance: 1) ||
                differs(secondsToThrottle, nextThrottle, tolerance: 1) ||
                abs(slopePerMinute - nextSlope) >= 0.1 ||
                abs(r2 - nextR2) >= 0.02 else { return }

        // One UI invalidation per meaningful forecast change instead of seven.
        objectWillChange.send()
        trend = nextTrend
        temp30s = next30?.predictedTemp
        temp60s = next60
        slopePerMinute = nextSlope
        r2 = nextR2
        secondsToWarning = nextWarning
        secondsToThrottle = nextThrottle
    }

    private func differs(_ lhs: Double?, _ rhs: Double?, tolerance: Double) -> Bool {
        switch (lhs, rhs) {
        case let (left?, right?): abs(left - right) >= tolerance
        case (nil, nil): false
        default: true
        }
    }

    var isThermalAlertImminent: Bool {
        guard let s = secondsToWarning else { return false }
        return s < 60
    }
}

// MARK: - Online Thermal Regressor

struct OnlineThermalRegressor: Codable, Sendable {
    private(set) var weights: [Double] = [0.15, 0.50, 0.15, 0.05, 0.0, 0.0, 0.05, 0.05, 0.05]
    private(set) var historicalGradients: [Double] = [Double](repeating: 0.1, count: 9)
    private(set) var sampleCount = 0
    private(set) var meanSquaredError = 0.0
    private(set) var meanAbsoluteError = 0.0
    private(set) var meanSignedError = 0.0
    private(set) var lastAbsoluteError = 0.0

    init() {}

    /// Deterministic metrics used only by `--ui-preview`. Keeping this state
    /// separate prevents screenshots and visual tests from exposing a user's
    /// persisted learning history.
    static func previewModel() -> Self {
        var model = Self()
        model.sampleCount = 18
        model.meanSquaredError = 0.0036
        model.meanAbsoluteError = 0.041
        model.meanSignedError = 0.008
        model.lastAbsoluteError = 0.032
        return model
    }

    private enum CodingKeys: String, CodingKey {
        case weights, sampleCount, meanSquaredError
        case meanAbsoluteError, meanSignedError, lastAbsoluteError
        case historicalGradients
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedWeights = try container.decodeIfPresent([Double].self, forKey: .weights) ?? []
        guard decodedWeights.count == 9, decodedWeights.allSatisfy({ $0.isFinite && (-2...2).contains($0) }) else {
            self = Self()
            return
        }
        if decodedWeights.count == 9, decodedWeights.allSatisfy(\.isFinite) {
            weights = decodedWeights.map { Self.clamp($0, to: -2...2) }
        }
        let decodedHist = try container.decodeIfPresent([Double].self, forKey: .historicalGradients) ?? []
        if decodedHist.count == 9, decodedHist.allSatisfy(\.isFinite) {
            historicalGradients = decodedHist.map { max($0, 0.001) }
        }
        sampleCount = min(max(try container.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 0, 0), 1_000_000)
        let decodedError = try container.decodeIfPresent(Double.self, forKey: .meanSquaredError) ?? 0
        meanSquaredError = decodedError.isFinite ? Self.clamp(decodedError, to: 0...1) : 0
        let absolute = try container.decodeIfPresent(Double.self, forKey: .meanAbsoluteError) ?? sqrt(meanSquaredError)
        meanAbsoluteError = absolute.isFinite ? Self.clamp(absolute, to: 0...1) : 0
        let signed = try container.decodeIfPresent(Double.self, forKey: .meanSignedError) ?? 0
        meanSignedError = signed.isFinite ? Self.clamp(signed, to: -1...1) : 0
        let last = try container.decodeIfPresent(Double.self, forKey: .lastAbsoluteError) ?? 0
        lastAbsoluteError = last.isFinite ? Self.clamp(last, to: 0...1) : 0
        // Repairing invalid parameters must also remove their confidence and
        // metrics. A reset model cannot inherit a million trusted observations.
        let rawCount = try container.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 0
        guard (0...1_000_000).contains(rawCount),
              decodedHist.isEmpty || (decodedHist.count == 9 && decodedHist.allSatisfy({ $0.isFinite && (0.001...1_000_000).contains($0) })),
              decodedError.isFinite && (0...400).contains(decodedError),
              absolute.isFinite && (0...20).contains(absolute),
              signed.isFinite && (-20...20).contains(signed),
              last.isFinite && (0...20).contains(last) else {
            self = Self()
            return
        }
        meanSquaredError = decodedError
        meanAbsoluteError = absolute
        meanSignedError = signed
        lastAbsoluteError = last
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(validatedWeights, forKey: .weights)
        try container.encode(validatedHistoricalGradients, forKey: .historicalGradients)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(meanSquaredError, forKey: .meanSquaredError)
        try container.encode(meanAbsoluteError, forKey: .meanAbsoluteError)
        try container.encode(meanSignedError, forKey: .meanSignedError)
        try container.encode(lastAbsoluteError, forKey: .lastAbsoluteError)
    }

    var confidence: Double {
        min(Double(sampleCount) / 24.0, 1.0)
    }

    var rootMeanSquaredErrorCelsius: Double? {
        guard sampleCount > 0 else { return nil }
        return sqrt(max(meanSquaredError, 0)) * 100.0
    }

    var meanAbsoluteErrorCelsius: Double? {
        guard sampleCount > 0 else { return nil }
        return meanAbsoluteError * 100
    }

    var signedBiasCelsius: Double? {
        guard sampleCount > 0 else { return nil }
        return meanSignedError * 100
    }

    var lastAbsoluteErrorCelsius: Double? {
        guard sampleCount > 0 else { return nil }
        return lastAbsoluteError * 100
    }

    var validatedConfidence: Double {
        guard let rmse = rootMeanSquaredErrorCelsius else { return 0 }
        let accuracy = min(max(1 - rmse / 30, 0), 1)
        return confidence * accuracy
    }

    static func features(
        startTemperature: Double,
        cpuUsage: Double,
        expectedDuration: TimeInterval,
        hourOfDay: Int
    ) -> [Double] {
        let angle = Double(hourOfDay % 24) / 24.0 * 2.0 * .pi
        let normTemp = clamp(startTemperature / 100.0, to: 0.20...1.10)
        let normCpu = clamp(cpuUsage, to: 0...1)
        let normDur = clamp(expectedDuration / 300.0, to: 0...1)

        return [
            1.0,                     // 0: Bias
            normTemp,                // 1: Temp
            normCpu,                 // 2: CPU
            normDur,                 // 3: Duration
            sin(angle),              // 4: Temporal sin
            cos(angle),              // 5: Temporal cos
            normCpu * normTemp,      // 6: CPU * Temp Interaction
            normCpu * normCpu,       // 7: CPU Quadratic
            normTemp * normTemp      // 8: Temp Quadratic
        ]
    }

    func predictCelsius(features: [Double]) -> Double {
        let normalized = zip(validatedWeights, normalizedFeatures(features))
            .reduce(0.0) { $0 + $1.0 * $1.1 }
        return Self.clamp(normalized * 100.0, to: 20...110)
    }

    mutating func train(features: [Double], observedPeakCelsius: Double) {
        guard features.count == 9, features.allSatisfy({ $0.isFinite && abs($0) <= 1.1 }),
              observedPeakCelsius.isFinite, (5...115).contains(observedPeakCelsius) else { return }
        let x = normalizedFeatures(features)
        repairWeightsIfNeeded()

        let prediction = zip(weights, x).reduce(0.0) { $0 + $1.0 * $1.1 }
        let target = Self.clamp(observedPeakCelsius / 100.0, to: 0.20...1.10)
        let error = target - prediction

        // Huber Loss Gradient: quadratic for small errors, linear for large errors
        let delta = 0.15
        let gradientScale: Double
        if abs(error) <= delta {
            gradientScale = error
        } else {
            gradientScale = delta * (error > 0 ? 1.0 : -1.0)
        }

        let baseLearningRate = 0.08
        let regularization = 0.0005

        for index in weights.indices {
            let gradient = gradientScale * x[index] - regularization * weights[index]
            historicalGradients[index] += gradient * gradient
            let adaptiveLR = baseLearningRate / (sqrt(historicalGradients[index]) + 1e-8)
            weights[index] = Self.clamp(weights[index] + adaptiveLR * gradient, to: -2...2)
        }

        sampleCount = min(sampleCount + 1, 1_000_000)
        let squaredError = error * error
        meanSquaredError += (squaredError - meanSquaredError) / Double(sampleCount)
        let absoluteError = abs(error)
        meanAbsoluteError += (absoluteError - meanAbsoluteError) / Double(sampleCount)
        meanSignedError += (error - meanSignedError) / Double(sampleCount)
        lastAbsoluteError = absoluteError
    }

    private var validatedWeights: [Double] {
        guard weights.count == 9, weights.allSatisfy(\.isFinite) else {
            return [0.15, 0.50, 0.15, 0.05, 0.0, 0.0, 0.05, 0.05, 0.05]
        }
        return weights
    }

    private var validatedHistoricalGradients: [Double] {
        guard historicalGradients.count == 9, historicalGradients.allSatisfy(\.isFinite) else {
            return [Double](repeating: 0.1, count: 9)
        }
        return historicalGradients
    }

    private func normalizedFeatures(_ features: [Double]) -> [Double] {
        guard features.count == 9 else { return [1, 0.5, 0, 0, 0, 1, 0, 0, 0] }
        return features.map { $0.isFinite ? Self.clamp($0, to: -1...1) : 0 }
    }

    private mutating func repairWeightsIfNeeded() {
        if weights.count != 9 || !weights.allSatisfy(\.isFinite) {
            weights = [0.15, 0.50, 0.15, 0.05, 0.0, 0.0, 0.05, 0.05, 0.05]
            historicalGradients = [Double](repeating: 0.1, count: 9)
            sampleCount = 0
            meanSquaredError = 0
            meanAbsoluteError = 0
            meanSignedError = 0
            lastAbsoluteError = 0
        }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
