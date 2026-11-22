import Foundation

// MARK: - Critical sensor freshness

struct CriticalSensorFreshnessAssessment: Equatable, Sendable {
    let freshSensorIDs: Set<String>
    let staleSensorIDs: Set<String>
    let requiredCategories: Set<SensorCategory>
    let staleRequiredCategories: Set<SensorCategory>

    var hasFreshControlSignal: Bool {
        !requiredCategories.isEmpty && staleRequiredCategories.isEmpty
    }
}

/// A valid ambient or battery reading must never conceal the loss of the CPU
/// or GPU telemetry used to make a fan-control decision. The policy requires a
/// fresh signal for every CPU/GPU category actually exposed by this Mac. Models
/// without those channels fall back to other heat-producing components, never
/// to ambient or battery temperature alone.
enum CriticalSensorFreshnessPolicy {
    static let maximumConsecutiveFailures = 3
    static let controlledMaximumAge: TimeInterval = 18
    static let monitoringMaximumAge: TimeInterval = 36

    private static func isPhysicalSignal(_ sensor: TemperatureSensor) -> Bool {
        sensor.isHardwareChannel
    }

    static func requiredCategories(in sensors: [TemperatureSensor]) -> Set<SensorCategory> {
        let available = Set(sensors.filter(isPhysicalSignal).map(\.category))
        let primary = available.intersection([.cpu, .gpu])
        if !primary.isEmpty { return primary }
        return available.intersection([.memory, .ssd, .other])
    }

    static func assess(
        sensors: [TemperatureSensor],
        lastSuccessfulReadByID: [String: Date],
        consecutiveFailuresByID: [String: Int],
        now: Date,
        hasControlledFans: Bool
    ) -> CriticalSensorFreshnessAssessment {
        let maximumAge = hasControlledFans ? controlledMaximumAge : monitoringMaximumAge
        var fresh = Set<String>()
        var stale = Set<String>()

        for sensor in sensors {
            let age = lastSuccessfulReadByID[sensor.id].map { now.timeIntervalSince($0) } ?? .infinity
            let failureCount = consecutiveFailuresByID[sensor.id] ?? 0
            if age.isFinite,
               age >= 0,
               age < maximumAge,
               failureCount < maximumConsecutiveFailures {
                fresh.insert(sensor.id)
            } else {
                stale.insert(sensor.id)
            }
        }

        let required = requiredCategories(in: sensors)
        let staleRequired = Set(required.filter { category in
            !sensors.contains { isPhysicalSignal($0) && $0.category == category && fresh.contains($0.id) }
        })
        return CriticalSensorFreshnessAssessment(
            freshSensorIDs: fresh,
            staleSensorIDs: stale,
            requiredCategories: required,
            staleRequiredCategories: staleRequired
        )
    }
}

// MARK: - SMC fault simulation

enum SMCFaultScenario: String, CaseIterable, Sendable {
    case missingCritical = "missing-critical"
    case intermittentDropout = "intermittent-dropout"
    case invalidValues = "invalid-values"
    case frozenValues = "frozen-values"
}

/// Test-only fault injector. It is inert unless the process is launched with
/// both `--simulate-smc-faults` and a `VENTILADOR_SMC_FAULT_SCENARIO` value.
/// Release users can therefore never enable it accidentally through defaults.
struct SMCFaultSimulator: Sendable {
    private(set) var scenario: SMCFaultScenario
    private(set) var cycle = 0
    private var frozenValues: [String: Double] = [:]

    init(scenario: SMCFaultScenario) {
        self.scenario = scenario
    }

    static func explicitlyEnabled(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SMCFaultSimulator? {
        guard arguments.contains("--simulate-smc-faults"),
              let raw = environment["VENTILADOR_SMC_FAULT_SCENARIO"],
              let scenario = SMCFaultScenario(rawValue: raw) else { return nil }
        return SMCFaultSimulator(scenario: scenario)
    }

    mutating func transform(
        sensorIDs: [String],
        categoriesByID: [String: SensorCategory],
        values: [Double?]
    ) -> [Double?] {
        cycle += 1
        return sensorIDs.enumerated().map { index, id in
            let value = index < values.count ? values[index] : nil
            switch scenario {
            case .missingCritical:
                return [.cpu, .gpu].contains(categoriesByID[id]) ? nil : value
            case .intermittentDropout:
                return cycle.isMultiple(of: 3) ? nil : value
            case .invalidValues:
                return index.isMultiple(of: 2) ? .nan : 180
            case .frozenValues:
                if let frozen = frozenValues[id] { return frozen }
                if let value, value.isFinite { frozenValues[id] = value }
                return value
            }
        }
    }
}

// MARK: - Per-model calibration

enum MacThermalFamily: String, Codable, Sendable {
    case macBookPro = "MacBook Pro"
    case macMini = "Mac mini"
    case macStudio = "Mac Studio"
    case iMac = "iMac"
    case generic = "Apple Silicon"
}

struct MacThermalCalibration: Equatable, Codable, Sendable {
    let modelIdentifier: String
    let family: MacThermalFamily
    let aggressiveness: Double
    let minimumProtectionFraction: Double
    let coordinationStrength: Double
    let explanation: String
}

enum MacModelThermalCalibrationPolicy {
    static func profile(
        modelIdentifier: String,
        fanCount: Int,
        historicalRiskScore: Double,
        ambientOffset: Double
    ) -> MacThermalCalibration {
        let lower = modelIdentifier.lowercased()
        let family: MacThermalFamily
        let baseAggressiveness: Double
        let minimumProtection: Double

        if lower.contains("macbookpro") || lower.contains("macbook pro") {
            family = .macBookPro
            baseAggressiveness = 1.08
            minimumProtection = 0.05
        } else if lower.contains("macmini") || lower.contains("mac mini") {
            family = .macMini
            baseAggressiveness = 1.04
            minimumProtection = 0.03
        } else if lower.contains("macstudio") || lower.contains("mac studio") {
            family = .macStudio
            baseAggressiveness = 1.03
            minimumProtection = 0.02
        } else if lower.contains("imac") {
            family = .iMac
            baseAggressiveness = 1.04
            minimumProtection = 0.03
        } else {
            family = .generic
            baseAggressiveness = 1.05
            minimumProtection = 0.03
        }

        let risk = historicalRiskScore.isFinite ? min(max(historicalRiskScore, 0), 1) : 0
        let ambient = ambientOffset.isFinite ? min(max(ambientOffset, 0), 8) : 0
        let learnedBoost = risk * 0.08 + ambient / 160
        let aggressiveness = min(max(baseAggressiveness + learnedBoost, 1), 1.20)
        let coordination = fanCount > 1 ? min(1, 0.65 + Double(fanCount) * 0.10) : 0
        let explanation = "\(family.rawValue) · respuesta \(Int((aggressiveness - 1) * 100)) % más preventiva"

        return MacThermalCalibration(
            modelIdentifier: modelIdentifier,
            family: family,
            aggressiveness: aggressiveness,
            minimumProtectionFraction: minimumProtection,
            coordinationStrength: coordination,
            explanation: explanation
        )
    }

    static func adjustedTargetRPM(
        _ requestedRPM: Double,
        fan: Fan,
        calibration: MacThermalCalibration,
        controlTemperature: Double
    ) -> Double {
        guard requestedRPM.isFinite,
              fan.minimumRPM.isFinite,
              fan.maximumRPM.isFinite,
              fan.maximumRPM > fan.minimumRPM else { return fan.maximumRPM }
        let range = fan.maximumRPM - fan.minimumRPM
        let requestedFraction = min(max((requestedRPM - fan.minimumRPM) / range, 0), 1)
        let calibratedFraction = min(
            max(
                requestedFraction * calibration.aggressiveness,
                calibration.minimumProtectionFraction
            ),
            1
        )
        let calibrated = fan.minimumRPM + range * calibratedFraction
        return FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: calibrated,
            controlTemperature: controlTemperature,
            minimumRPM: fan.minimumRPM,
            maximumRPM: fan.maximumRPM
        )
    }
}

// MARK: - Coordinated multi-fan control

enum MultiFanCoordinationPolicy {
    static func coordinatedTargets(
        fans: [Fan],
        requestedTargets: [Int: Double],
        strength: Double
    ) -> [Int: Double] {
        guard fans.count > 1 else { return requestedTargets }
        let safeStrength = strength.isFinite ? min(max(strength, 0), 1) : 0
        let requestedFractions = fans.compactMap { fan -> Double? in
            guard let target = requestedTargets[fan.id],
                  target.isFinite,
                  fan.maximumRPM > fan.minimumRPM else { return nil }
            return min(max((target - fan.minimumRPM) / (fan.maximumRPM - fan.minimumRPM), 0), 1)
        }
        guard requestedFractions.count == fans.count,
              let commonFraction = requestedFractions.max() else { return requestedTargets }

        let actualFractions = fans.map { $0.speedPercentage }
        let meanActual = actualFractions.reduce(0, +) / Double(actualFractions.count)
        return Dictionary(uniqueKeysWithValues: fans.map { fan in
            let actualFraction = fan.speedPercentage
            let lag = max(0, meanActual - actualFraction - 0.05)
            let lagCompensation = min(lag * 0.5 * safeStrength, 0.05)
            let targetFraction = min(commonFraction + lagCompensation, 1)
            let target = fan.minimumRPM +
                (fan.maximumRPM - fan.minimumRPM) * targetFraction
            return (fan.id, target)
        })
    }
}

// MARK: - Shadow evaluation and model rollback

struct ThermalControlEvaluationSummary: Codable, Equatable, Sendable {
    var sampleCount = 0
    var matchedForecastCount = 0
    var forecastMAECelsius: Double?
    var timeAbove75Fraction = 0.0
    var timeAbove85Fraction = 0.0
    var timeAbove95Fraction = 0.0
    var targetOscillationRate = 0.0
    var averageShadowDeltaRPM = 0.0
    var safetyInterventions = 0
    var recommendsConservativeFallback = false

    static let empty = ThermalControlEvaluationSummary()
}

struct ThermalControlEvaluator: Sendable {
    private struct Sample: Sendable {
        let timestamp: Date
        let temperature: Double
        let activeTargetRPM: Double
        let shadowTargetRPM: Double
    }

    private struct PendingForecast: Sendable {
        let timestamp: Date
        let predictedTemperature: Double
    }

    private var samples: [Sample] = []
    private var pendingForecasts: [PendingForecast] = []
    private var forecastErrors: [Double] = []
    private var safetyInterventionDates: [Date] = []
    private(set) var summary = ThermalControlEvaluationSummary.empty

    mutating func record(
        timestamp: Date,
        temperature: Double,
        activeTargetRPM: Double,
        shadowTargetRPM: Double,
        predictedTemperature30s: Double?
    ) {
        guard temperature.isFinite,
              activeTargetRPM.isFinite,
              shadowTargetRPM.isFinite else { return }

        if let prediction = predictedTemperature30s,
           prediction.isFinite,
           (5..<115).contains(prediction) {
            pendingForecasts.append(PendingForecast(
                timestamp: timestamp,
                predictedTemperature: prediction
            ))
        }

        var matchedOne = false
        pendingForecasts.removeAll { forecast in
            let age = timestamp.timeIntervalSince(forecast.timestamp)
            if !matchedOne && age >= 27 && age <= 38 {
                forecastErrors.append(abs(forecast.predictedTemperature - temperature))
                matchedOne = true
                return true
            }
            return age > 38
        }
        if forecastErrors.count > 120 {
            forecastErrors.removeFirst(forecastErrors.count - 120)
        }

        samples.append(Sample(
            timestamp: timestamp,
            temperature: temperature,
            activeTargetRPM: max(0, activeTargetRPM),
            shadowTargetRPM: max(0, shadowTargetRPM)
        ))
        let cutoff = timestamp.addingTimeInterval(-60 * 60)
        samples.removeAll { $0.timestamp < cutoff }
        if samples.count > 900 { samples.removeFirst(samples.count - 900) }
        safetyInterventionDates.removeAll { $0 < cutoff }
        recomputeSummary()
    }

    mutating func recordSafetyIntervention(at timestamp: Date) {
        safetyInterventionDates.append(timestamp)
        recomputeSummary()
    }

    private mutating func recomputeSummary() {
        guard !samples.isEmpty else {
            summary = .empty
            return
        }

        var observedDuration = 0.0
        var above75 = 0.0
        var above85 = 0.0
        var above95 = 0.0
        for (previous, current) in zip(samples, samples.dropFirst()) {
            let duration = min(max(current.timestamp.timeIntervalSince(previous.timestamp), 0), 30)
            observedDuration += duration
            if previous.temperature >= 75 { above75 += duration }
            if previous.temperature >= 85 { above85 += duration }
            if previous.temperature >= 95 { above95 += duration }
        }

        struct TargetChange {
            let timestamp: Date
            let delta: Double
        }
        let significantChanges = zip(samples, samples.dropFirst()).compactMap { previous, current -> TargetChange? in
            let delta = current.activeTargetRPM - previous.activeTargetRPM
            return abs(delta) >= 75 ? TargetChange(timestamp: current.timestamp, delta: delta) : nil
        }
        var rapidReversals = 0
        if significantChanges.count >= 2 {
            for index in 1..<significantChanges.count {
                let previous = significantChanges[index - 1]
                let current = significantChanges[index]
                let interval = current.timestamp.timeIntervalSince(previous.timestamp)
                if (previous.delta > 0 && current.delta < 0) || (previous.delta < 0 && current.delta > 0) {
                    if interval <= 90.0 {
                        rapidReversals += 1
                    }
                }
            }
        }
        let oscillationOpportunities = max(significantChanges.count - 1, 0)
        let oscillationRate = oscillationOpportunities > 0
            ? Double(rapidReversals) / Double(oscillationOpportunities)
            : 0
        let averageShadowDelta = samples.reduce(0.0) {
            $0 + ($1.shadowTargetRPM - $1.activeTargetRPM)
        } / Double(samples.count)
        let forecastMAE = forecastErrors.isEmpty
            ? nil
            : forecastErrors.reduce(0, +) / Double(forecastErrors.count)

        let highForecastError = forecastErrors.count >= 6 && (forecastMAE ?? 0) >= 7.5
        let unstableControl = samples.count >= 20 && oscillationRate >= 0.45 && rapidReversals >= 3
        let repeatedSafetyRecovery = safetyInterventionDates.count >= 2
        let sustainedCriticalHeat = observedDuration >= 120 && above85 / observedDuration >= 0.15

        summary = ThermalControlEvaluationSummary(
            sampleCount: samples.count,
            matchedForecastCount: forecastErrors.count,
            forecastMAECelsius: forecastMAE,
            timeAbove75Fraction: observedDuration > 0 ? above75 / observedDuration : 0,
            timeAbove85Fraction: observedDuration > 0 ? above85 / observedDuration : 0,
            timeAbove95Fraction: observedDuration > 0 ? above95 / observedDuration : 0,
            targetOscillationRate: oscillationRate,
            averageShadowDeltaRPM: averageShadowDelta,
            safetyInterventions: safetyInterventionDates.count,
            recommendsConservativeFallback: highForecastError || unstableControl ||
                repeatedSafetyRecovery || sustainedCriticalHeat
        )
    }
}

struct ModelSafetyFallbackLatch: Sendable {
    private(set) var activatedAt: Date?
    static let minimumFallbackDuration: TimeInterval = 10 * 60

    mutating func update(summary: ThermalControlEvaluationSummary, now: Date) -> Bool {
        if summary.recommendsConservativeFallback {
            if activatedAt == nil { activatedAt = now }
            return true
        }
        guard let activatedAt else { return false }
        let healthyForecast = summary.forecastMAECelsius.map { $0 <= 4.5 } ?? false
        let healthyControl = summary.targetOscillationRate < 0.25 &&
            summary.timeAbove85Fraction < 0.05 &&
            summary.safetyInterventions == 0
        if now.timeIntervalSince(activatedAt) >= Self.minimumFallbackDuration,
           healthyForecast,
           healthyControl {
            self.activatedAt = nil
            return false
        }
        return true
    }
}

enum ShadowControlPolicy {
    static func targetRPM(
        temperature: Double,
        slopePerMinute: Double,
        forecastConfidence: Double,
        isHeavyWorkload: Bool,
        fan: Fan,
        calibration: MacThermalCalibration
    ) -> Double {
        let safeTemperature = temperature.isFinite ? min(max(temperature, 5), 115) : 115
        let baseFraction = FanCurveInterpolator.fraction(
            at: safeTemperature,
            points: [
                .init(temperature: 35, fanFraction: 0.03),
                .init(temperature: 50, fanFraction: 0.20),
                .init(temperature: 65, fanFraction: 0.50),
                .init(temperature: 78, fanFraction: 0.78),
                .init(temperature: 90, fanFraction: 1.00)
            ]
        ) ?? 1
        let confidence = forecastConfidence.isFinite ? min(max(forecastConfidence, 0), 1) : 0
        let rise = slopePerMinute.isFinite ? max(0, slopePerMinute) : 0
        let anticipation = min(rise / 8, 0.15) * confidence
        let workloadFloor = isHeavyWorkload ? 0.38 : 0
        let fraction = min(
            max(
                (baseFraction + anticipation) * calibration.aggressiveness,
                workloadFloor,
                calibration.minimumProtectionFraction
            ),
            1
        )
        return fan.minimumRPM + (fan.maximumRPM - fan.minimumRPM) * fraction
    }
}

// MARK: - Permanent performance budget

enum RuntimePerformanceRegressionPolicy {
    static let hiddenPreviewMeanCPUPercentLimit = 1.0
    static let hiddenPreviewPeakCPUPercentLimit = 3.0

    static func passesHiddenPreviewBudget(_ cpuPercentSamples: [Double]) -> Bool {
        let valid = cpuPercentSamples.filter { $0.isFinite && $0 >= 0 }
        guard valid.count >= 5 else { return false }
        let mean = valid.reduce(0, +) / Double(valid.count)
        return mean <= hiddenPreviewMeanCPUPercentLimit &&
            (valid.max() ?? .infinity) <= hiddenPreviewPeakCPUPercentLimit
    }
}

// MARK: - Thermal inertia and target stabilization

/// Damps transient single-core silicon spikes that last only 1-2 seconds,
/// reflecting the physical thermal inertia of the copper heatsink and chassis.
public struct ThermalInertiaFilter: Sendable {
    public private(set) var smoothedTemperature: Double?

    public init(initialTemperature: Double? = nil) {
        self.smoothedTemperature = initialTemperature
    }

    public mutating func update(rawTemperature: Double) -> Double {
        guard rawTemperature.isFinite else { return smoothedTemperature ?? 45.0 }
        guard let prev = smoothedTemperature else {
            smoothedTemperature = rawTemperature
            return rawTemperature
        }

        let alpha: Double
        if rawTemperature >= 90.0 {
            alpha = 1.0
        } else if rawTemperature > prev {
            alpha = 0.25
        } else {
            alpha = 0.06
        }

        let smoothed = alpha * rawTemperature + (1.0 - alpha) * prev
        smoothedTemperature = smoothed
        return smoothed
    }

    public mutating func reset() {
        smoothedTemperature = nil
    }
}

/// Directional thermal hysteresis filter that prevents violent fan oscillations
/// upon transient 1-2 °C temperature fluctuations.
/// Rises are tracked promptly once exceeding the upward deadband (or in emergency cooling),
/// while reductions require sustained cooling beyond downThresholdDelta before stepping down.
public struct ThermalHysteresisFilter: Sendable {
    public let upThresholdDelta: Double
    public let downThresholdDelta: Double
    public let emergencyThreshold: Double
    public private(set) var filteredTemperature: Double?

    public init(
        upThresholdDelta: Double = 0.6,
        downThresholdDelta: Double = 1.5,
        emergencyThreshold: Double = 88.0,
        initialTemperature: Double? = nil
    ) {
        self.upThresholdDelta = upThresholdDelta
        self.downThresholdDelta = downThresholdDelta
        self.emergencyThreshold = emergencyThreshold
        self.filteredTemperature = initialTemperature
    }

    public mutating func update(rawTemperature: Double) -> Double {
        guard rawTemperature.isFinite, rawTemperature >= 0.0, rawTemperature <= 125.0 else {
            return filteredTemperature ?? 45.0
        }
        guard let current = filteredTemperature else {
            filteredTemperature = rawTemperature
            return rawTemperature
        }

        // Emergency bypass for high thermal conditions: do not delay cooling
        if rawTemperature >= emergencyThreshold {
            filteredTemperature = rawTemperature
            return rawTemperature
        }

        // Temperature rise exceeding up threshold: follow immediately to protect silicon
        if rawTemperature > current + upThresholdDelta {
            filteredTemperature = rawTemperature
            return rawTemperature
        }

        // Temperature drop exceeding hysteresis band: allow step down
        if rawTemperature < current - downThresholdDelta {
            filteredTemperature = rawTemperature
            return rawTemperature
        }

        // Within hysteresis band: hold previous stable temperature
        return current
    }

    public mutating func reset() {
        filteredTemperature = nil
    }
}

/// Anti-hunting and stability governor for fan target RPM.
/// Ensures fan speeds remain at steady plateaus for extended durations,
/// eliminating frequent RPM fluctuations and hunting.
public struct TargetRPMStabilizer: Sendable {
    public let deadbandRPM: Double
    public let minimumDwellTime: TimeInterval
    public private(set) var currentTargetRPM: Double?
    public private(set) var lastTargetIncreaseTime: Date = .distantPast

    public init(deadbandRPM: Double = 120.0, minimumDwellTime: TimeInterval = 25.0) {
        self.deadbandRPM = deadbandRPM
        self.minimumDwellTime = minimumDwellTime
    }

    public mutating func update(
        rawTarget: Double,
        emergencyOverride: Bool = false,
        now: Date = Date()
    ) -> Double {
        guard rawTarget.isFinite else { return currentTargetRPM ?? 0 }
        guard let current = currentTargetRPM else {
            currentTargetRPM = rawTarget
            lastTargetIncreaseTime = now
            return rawTarget
        }

        // Emergency condition (e.g. >= 90 °C or system thermal pressure): immediate response
        if emergencyOverride {
            currentTargetRPM = rawTarget
            lastTargetIncreaseTime = now
            return rawTarget
        }

        // If new target is higher by more than deadband: respond smoothly upward
        if rawTarget > current + deadbandRPM {
            currentTargetRPM = rawTarget
            lastTargetIncreaseTime = now
            return rawTarget
        }

        // If new target is lower by more than deadband: enforce dwell time (hold plateau) to prevent hunting
        if rawTarget < current - deadbandRPM {
            let elapsedSinceIncrease = now.timeIntervalSince(lastTargetIncreaseTime)
            if elapsedSinceIncrease < minimumDwellTime {
                // Still in hold period: maintain the steady speed plateau
                return current
            }
            // Hold period expired: allow step down
            currentTargetRPM = rawTarget
            return rawTarget
        }

        // Within deadband: keep current stable speed
        return current
    }

    public mutating func reset() {
        currentTargetRPM = nil
        lastTargetIncreaseTime = .distantPast
    }
}
