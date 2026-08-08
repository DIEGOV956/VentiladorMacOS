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
        case .manual: return "Manual".localized
        }
    }
}

enum FanMode: String, Codable, Sendable {
    case auto = "auto"
    case smart = "smart"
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
                temperature: values.reduce(0, +) / Double(values.count)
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
    let id = UUID()
    let timestamp: Date
    let sensorId: String
    let temperature: Double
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
