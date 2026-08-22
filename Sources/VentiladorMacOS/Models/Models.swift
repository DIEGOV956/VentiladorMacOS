// Models.swift
// Data models for Ventilador macOS

import Foundation
import SwiftUI

// MARK: - Fan Model

struct Fan: Identifiable, Sendable {
    let id: Int
    let name: String
    var actualRPM: Double
    var minimumRPM: Double
    var maximumRPM: Double
    var targetRPM: Double?
    var mode: FanMode

    /// Percentage of maximum speed (0.0 - 1.0)
    var speedPercentage: Double {
        guard actualRPM.isFinite,
              minimumRPM.isFinite,
              maximumRPM.isFinite,
              maximumRPM > minimumRPM else { return 0 }
        let percentage = (actualRPM - minimumRPM) / (maximumRPM - minimumRPM)
        return min(max(percentage, 0), 1)
    }

    var isStopped: Bool {
        actualRPM.isFinite && actualRPM < 100
    }

    var controlBaselineRPM: Double {
        let safeMinimum = minimumRPM.isFinite ? max(minimumRPM, 0) : 0
        guard actualRPM.isFinite else { return safeMinimum }
        return max(actualRPM, safeMinimum)
    }

    /// Human-readable status
    var statusText: String {
        switch mode {
        case .auto: return "Automático".localized
        case .smart: return "Inteligente local".localized
        case .gamer: return "Gamer".localized
        case .manual: return "Manual".localized
        }
    }
}

enum FanMode: String, Codable, Sendable {
    case auto = "auto"
    case smart = "smart"
    case gamer = "gamer"
    case manual = "manual"
}

struct MenuBarTemperatureMetric: Identifiable, Equatable, Sendable {
    let category: SensorCategory
    let temperature: Double

    var id: SensorCategory { category }
}

enum MenuBarPresentationPolicy {
    private static let preferredCategoryOrder: [SensorCategory] = [
        .cpu, .gpu, .ssd, .battery, .memory, .ambient, .other
    ]

    static func unifiedMode(in fans: [Fan]) -> FanMode? {
        guard let firstMode = fans.first?.mode,
              fans.allSatisfy({ $0.mode == firstMode }) else {
            return nil
        }
        return firstMode
    }

    static func manualTargetFraction(in fans: [Fan]) -> Double? {
        guard !fans.isEmpty, fans.allSatisfy({ $0.mode == .manual }) else {
            return nil
        }

        let fractions = fans.compactMap { fan -> Double? in
            guard fan.minimumRPM.isFinite,
                  fan.maximumRPM.isFinite,
                  fan.maximumRPM > fan.minimumRPM else {
                return nil
            }
            let target = (fan.targetRPM ?? fan.actualRPM)
            guard target.isFinite else { return nil }
            return min(max(
                (target - fan.minimumRPM) / (fan.maximumRPM - fan.minimumRPM),
                0
            ), 1)
        }

        guard fractions.count == fans.count else { return nil }
        return fractions.reduce(0, +) / Double(fractions.count)
    }

    static func temperatureMetrics(
        from sensors: [TemperatureSensor],
        limit: Int = 4
    ) -> [MenuBarTemperatureMetric] {
        guard limit > 0 else { return [] }

        return preferredCategoryOrder.compactMap { category in
            let values = sensors
                .filter {
                    $0.category == category &&
                    $0.temperature.isFinite &&
                    $0.temperature >= 5
                }
                .map(\.temperature)
            guard !values.isEmpty else { return nil }
            return MenuBarTemperatureMetric(
                category: category,
                temperature: ThermalSignalPolicy.representativeTemperature(
                    category: category,
                    values: values
                ) ?? values[0]
            )
        }
        .prefix(limit)
        .map { $0 }
    }
}

// MARK: - Temperature Sensor Model

struct TemperatureSensor: Identifiable, Sendable {
    let id: String        // SMC key
    let name: String
    let category: SensorCategory
    var temperature: Double
    let icon: String      // SF Symbol name

    /// Color based on temperature range
    var temperatureColor: Color {
        switch temperature {
        case ..<40:    return .blue
        case 40..<55:  return .green
        case 55..<70:  return .yellow
        case 70..<85:  return .orange
        case 85..<95:  return .red
        default:       return .purple
        }
    }

    /// Formatted temperature string
    var formattedTemperature: String {
        String(format: "%.1f°C", temperature)
    }
}

enum SensorCategory: String, Codable, Sendable, CaseIterable {
    case cpu = "cpu"
    case gpu = "gpu"
    case ssd = "ssd"
    case battery = "battery"
    case memory = "memory"
    case ambient = "ambient"
    case other = "other"

    var displayName: String {
        switch self {
        case .cpu:     return "CPU".localized
        case .gpu:     return "GPU".localized
        case .ssd:     return "SSD".localized
        case .battery: return "Batería".localized
        case .memory:  return "Memoria".localized
        case .ambient: return "Ambiente".localized
        case .other:   return "Otro".localized
        }
    }

    var systemImage: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "personalhotspot"
        case .ssd: "internaldrive"
        case .battery: "battery.100"
        case .memory: "memorychip"
        case .ambient: "thermometer.medium"
        case .other: "sensor"
        }
    }

    var accentColor: Color {
        switch self {
        case .cpu: .blue
        case .gpu: .orange
        case .ssd: .teal
        case .battery: .green
        case .memory: .purple
        case .ambient: .cyan
        case .other: .secondary
        }
    }

}

// MARK: - Temperature History Point

struct TemperatureDataPoint: Identifiable, Sendable {
    let timestamp: Date
    let sensorId: String
    let temperature: Double

    var id: Int {
        var hasher = Hasher()
        hasher.combine(sensorId)
        hasher.combine(timestamp.timeIntervalSinceReferenceDate)
        return hasher.finalize()
    }
}

struct FanRPMDataPoint: Identifiable, Sendable {
    let timestamp: Date
    let seriesID: String
    let rpm: Double

    var id: Int {
        var hasher = Hasher()
        hasher.combine(seriesID)
        hasher.combine(timestamp.timeIntervalSinceReferenceDate)
        return hasher.finalize()
    }
}

enum ThermalHistorySeriesID {
    static let maximum = "thermal.maximum"
    static let composite = "thermal.composite"
}

/// Centralizes which temperature represents real thermal risk. An average is
/// useful for the dashboard, but it must never hide a single 100 °C hotspot.
enum ThermalSignalPolicy {
    static let validTemperatureRange = 5.0..<115.0

    static func controlTemperature(composite: Double, maximum: Double) -> Double {
        let valid = [composite, maximum].filter {
            $0.isFinite && validTemperatureRange.contains($0)
        }
        return valid.max() ?? 40.0
    }

    static func representativeTemperature(
        category: SensorCategory,
        values: [Double]
    ) -> Double? {
        let valid = values.filter { $0.isFinite && validTemperatureRange.contains($0) }
        guard !valid.isEmpty else { return nil }
        switch category {
        case .cpu, .gpu, .ssd, .memory, .other:
            return valid.max()
        case .battery, .ambient:
            return valid.reduce(0, +) / Double(valid.count)
        }
    }
}

/// Reduces chart work while retaining the minimum and maximum of every time
/// bucket, so short thermal peaks remain visible instead of being averaged out.
enum ThermalHistoryDownsampler {
    static func preservingExtrema(
        _ points: [TemperatureDataPoint],
        maximumPointsPerSeries: Int = 360
    ) -> [TemperatureDataPoint] {
        guard maximumPointsPerSeries >= 4 else { return [] }
        let grouped = Dictionary(grouping: points) { $0.sensorId }
        return grouped.values.flatMap { series in
            downsampleSeries(series, limit: maximumPointsPerSeries)
        }
        .sorted {
            if $0.timestamp == $1.timestamp { return $0.sensorId < $1.sensorId }
            return $0.timestamp < $1.timestamp
        }
    }

    private static func downsampleSeries(
        _ input: [TemperatureDataPoint],
        limit: Int
    ) -> [TemperatureDataPoint] {
        let sorted = input
            .filter { $0.temperature.isFinite }
            .sorted { $0.timestamp < $1.timestamp }
        guard sorted.count > limit else { return sorted }

        let interior = Array(sorted.dropFirst().dropLast())
        let bucketCount = max(1, (limit - 2) / 2)
        let bucketSize = Double(interior.count) / Double(bucketCount)
        var result = [sorted[0]]
        result.reserveCapacity(limit)

        for bucket in 0..<bucketCount {
            let start = min(Int((Double(bucket) * bucketSize).rounded(.down)), interior.count)
            let end = min(Int((Double(bucket + 1) * bucketSize).rounded(.down)), interior.count)
            guard start < end else { continue }
            let slice = interior[start..<end]
            guard let minimum = slice.min(by: { $0.temperature < $1.temperature }),
                  let maximum = slice.max(by: { $0.temperature < $1.temperature }) else { continue }
            if minimum.timestamp <= maximum.timestamp {
                result.append(minimum)
                if maximum.id != minimum.id { result.append(maximum) }
            } else {
                result.append(maximum)
                if maximum.id != minimum.id { result.append(minimum) }
            }
        }
        result.append(sorted[sorted.count - 1])
        return Array(result.prefix(limit))
    }
}

enum FanRPMHistoryDownsampler {
    static func preservingExtrema(
        _ points: [FanRPMDataPoint],
        maximumPointsPerSeries: Int = 360
    ) -> [FanRPMDataPoint] {
        guard maximumPointsPerSeries >= 4 else { return [] }
        let grouped = Dictionary(grouping: points) { $0.seriesID }
        return grouped.values.flatMap { series in
            let sorted = series.filter { $0.rpm.isFinite && $0.rpm >= 0 }.sorted { $0.timestamp < $1.timestamp }
            guard sorted.count > maximumPointsPerSeries else { return sorted }
            let interior = Array(sorted.dropFirst().dropLast())
            let bucketCount = max(1, (maximumPointsPerSeries - 2) / 2)
            let bucketSize = Double(interior.count) / Double(bucketCount)
            var result = [sorted[0]]
            for bucket in 0..<bucketCount {
                let start = min(Int(Double(bucket) * bucketSize), interior.count)
                let end = min(Int(Double(bucket + 1) * bucketSize), interior.count)
                guard start < end else { continue }
                let slice = interior[start..<end]
                guard let minimum = slice.min(by: { $0.rpm < $1.rpm }),
                      let maximum = slice.max(by: { $0.rpm < $1.rpm }) else { continue }
                if minimum.timestamp <= maximum.timestamp {
                    result.append(minimum)
                    if maximum.id != minimum.id { result.append(maximum) }
                } else {
                    result.append(maximum)
                    if maximum.id != minimum.id { result.append(minimum) }
                }
            }
            result.append(sorted[sorted.count - 1])
            return Array(result.prefix(maximumPointsPerSeries))
        }
        .sorted {
            if $0.timestamp == $1.timestamp { return $0.seriesID < $1.seriesID }
            return $0.timestamp < $1.timestamp
        }
    }
}

struct HistoricalThermalContext: Equatable, Sendable {
    let peakTemperature: Double
    let percentile95: Double
    let riskScore: Double

    static let empty = HistoricalThermalContext(
        peakTemperature: 0,
        percentile95: 0,
        riskScore: 0
    )
}

enum ThermalHistoryIntelligencePolicy {
    static func analyze(maximumTemperatures: [Double]) -> HistoricalThermalContext {
        let sorted = maximumTemperatures
            .filter { $0.isFinite && ThermalSignalPolicy.validTemperatureRange.contains($0) }
            .sorted()
        guard let peak = sorted.last else { return .empty }
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * 0.95).rounded()))
        let p95 = sorted[index]
        let sustainedRisk = min(max((p95 - 72.0) / 28.0, 0), 1)
        // Rare 100+ °C events still matter even when most samples are cool.
        // Their influence is intentionally bounded below sustained p95 heat.
        let peakRisk = min(max((peak - 88.0) / 16.0, 0), 1) * 0.65
        let risk = max(sustainedRisk, peakRisk)
        return HistoricalThermalContext(
            peakTemperature: peak,
            percentile95: p95,
            riskScore: risk
        )
    }
}

enum FanRampPolicy {
    static let immediateCoolingTemperature = 95.0
    static let acceleratedCoolingTemperature = 88.0

    static func nextRPM(
        current: Double,
        target: Double,
        controlTemperature: Double,
        normalStepUp: Double,
        normalStepDown: Double,
        interval: TimeInterval
    ) -> Double {
        guard current.isFinite, target.isFinite else { return current }
        if target > current && controlTemperature >= immediateCoolingTemperature {
            return target
        }
        let intervalScale = min(max(interval, 0.25), 10)
        let heatMultiplier = controlTemperature >= acceleratedCoolingTemperature ? 2.5 : 1.0
        let step = target > current
            ? normalStepUp * intervalScale * heatMultiplier
            : normalStepDown * intervalScale
        return current + min(max(target - current, -step), step)
    }
}

enum FanTargetSafetyPolicy {
    static func protectedManualTarget(
        requestedRPM: Double,
        controlTemperature: Double,
        minimumRPM: Double,
        maximumRPM: Double
    ) -> Double {
        guard requestedRPM.isFinite,
              minimumRPM.isFinite,
              maximumRPM.isFinite,
              maximumRPM >= minimumRPM else { return minimumRPM }
        if controlTemperature >= FanRampPolicy.immediateCoolingTemperature {
            return maximumRPM
        }
        let thermalFloor = ThermalHeadroom.guaranteedMinRPM(
            temp: controlTemperature,
            minRPM: minimumRPM,
            maxRPM: maximumRPM
        )
        return min(max(requestedRPM, thermalFloor, minimumRPM), maximumRPM)
    }
}

struct ThermalDecision: Sendable {
    let timestamp: Date
    let summary: String
    let factors: [String]
    let targetRPM: Double
    let confidence: Double
    let profileName: String
}

extension Double {
    var safeInt: Int {
        if self.isNaN || self.isInfinite {
            return 0
        }
        if self > Double(Int.max) { return Int.max }
        if self < Double(Int.min) { return Int.min }
        return Int(self)
    }

    var safeDouble: Double {
        if self.isNaN || self.isInfinite {
            return 0.0
        }
        return self
    }
}

// MARK: - Dynamic Polling Policy

/// Dynamic polling interval policy that optimizes SMC read frequency based on
/// UI visibility, system thermal pressure, hardware control requirements, and battery/power states.
public struct PollingPolicy: Sendable {
    public static let defaultInterval: TimeInterval = 2.0
    public static let controlledBackgroundInterval: TimeInterval = 4.0
    public static let monitoringBackgroundInterval: TimeInterval = 6.0
    public static let batteryBackgroundInterval: TimeInterval = 8.0
    public static let lowPowerBackgroundInterval: TimeInterval = 10.0
    public static let heavyProcessBackgroundInterval: TimeInterval = 8.0
    public static let thermalPressureInterval: TimeInterval = 2.0
    public static let sleepingInterval: TimeInterval = 15.0
    public static let lowPowerSleepingInterval: TimeInterval = 20.0
    public static let allowedForegroundInterval: ClosedRange<TimeInterval> = 2.0...10.0
    public static let historyRetention: TimeInterval = 15 * 60.0
    public static let reconnectionInterval: TimeInterval = 30.0

    public static func dynamicInterval(
        isScreenAsleep: Bool,
        isUnderSystemThermalPressure: Bool,
        isDashboardVisible: Bool,
        isMenuBarVisible: Bool,
        hasControlledFans: Bool,
        isLowPowerModeEnabled: Bool,
        isBatteryPowered: Bool,
        isCharging: Bool,
        heavyProcessDetected: Bool,
        configuredForegroundInterval: Double?
    ) -> TimeInterval {
        if isScreenAsleep {
            if isLowPowerModeEnabled && !hasControlledFans {
                return lowPowerSleepingInterval
            }
            return sleepingInterval
        }

        if isUnderSystemThermalPressure {
            return thermalPressureInterval
        }

        if isDashboardVisible || isMenuBarVisible {
            let configured = configuredForegroundInterval ?? defaultInterval
            guard configured.isFinite, configured > 0 else {
                return defaultInterval
            }
            return min(
                max(configured, allowedForegroundInterval.lowerBound),
                allowedForegroundInterval.upperBound
            )
        }

        // Background mode (no windows/menus open)
        if hasControlledFans {
            // Actively adjusting fans: Maintain responsive watchdog/lease renewal
            return controlledBackgroundInterval
        } else if isLowPowerModeEnabled {
            // Low Power Mode active: throttle to maximum energy savings
            return lowPowerBackgroundInterval
        } else if isBatteryPowered && !isCharging {
            // On battery and idle: throttle to 8.0s to preserve battery life
            return batteryBackgroundInterval
        } else if heavyProcessDetected {
            // Heavy process or game detected: relax background polling to avoid competing with GPU/CPU rendering
            return heavyProcessBackgroundInterval
        } else {
            // Pure monitoring mode on AC, all fans are in Auto. Save energy.
            return monitoringBackgroundInterval
        }
    }
}

/// Keeps the safety signal fresh without re-reading every secondary SMC key on
/// every background cycle. A complete refresh is still forced frequently and
/// immediately whenever the dashboard, menu, or macOS thermal pressure is active.
public struct SensorPollingPolicy: Sendable {
    public static let controlledFullRefreshInterval: TimeInterval = 12
    public static let monitoringFullRefreshInterval: TimeInterval = 24
    public static let controlledBackgroundBudget = 10
    public static let monitoringBackgroundBudget = 6

    public static func shouldReadAllSensors(
        isDashboardVisible: Bool,
        isMenuBarVisible: Bool,
        isUnderSystemThermalPressure: Bool,
        hasControlledFans: Bool,
        secondsSinceFullRefresh: TimeInterval
    ) -> Bool {
        if isDashboardVisible || isMenuBarVisible || isUnderSystemThermalPressure {
            return true
        }
        let interval = hasControlledFans
            ? controlledFullRefreshInterval
            : monitoringFullRefreshInterval
        return !secondsSinceFullRefresh.isFinite || secondsSinceFullRefresh >= interval
    }

    public static func backgroundBudget(hasControlledFans: Bool) -> Int {
        hasControlledFans ? controlledBackgroundBudget : monitoringBackgroundBudget
    }
}

public struct ProcessMonitoringPolicy: Sendable {
    public static func interval(isPresentationActive: Bool, isBatteryPowered: Bool) -> TimeInterval {
        if isPresentationActive { return 8 }
        if isBatteryPowered { return 45 }
        return 20
    }
}

// MARK: - Persistent History Sampling Policy

/// Keeps the long-term history inexpensive while retaining enough resolution
/// around a power-source hand-off to diagnose short SMC recovery sequences.
enum PersistentHistorySamplingPolicy {
    static let normalInterval: TimeInterval = 60
    static let controlledInterval: TimeInterval = 12
    static let elevatedThermalInterval: TimeInterval = 10
    static let powerTransitionInterval: TimeInterval = 8
    static let powerTransitionObservationWindow: TimeInterval = 90

    static func interval(
        hasControlledFans: Bool,
        isUnderSystemThermalPressure: Bool,
        secondsSincePowerTransition: TimeInterval,
        compositeTemperature: Double,
        maximumTemperature: Double
    ) -> TimeInterval {
        if secondsSincePowerTransition.isFinite,
           secondsSincePowerTransition >= 0,
           secondsSincePowerTransition < powerTransitionObservationWindow {
            return powerTransitionInterval
        }

        let isThermallyElevated = isUnderSystemThermalPressure ||
            (compositeTemperature.isFinite && compositeTemperature >= 75) ||
            (maximumTemperature.isFinite && maximumTemperature >= 85)
        if isThermallyElevated {
            return elevatedThermalInterval
        }
        if hasControlledFans {
            return controlledInterval
        }
        return normalInterval
    }
}
