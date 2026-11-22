import Foundation

/// One snapshot of fresh hardware readings. Display averages deliberately retain
/// their existing validity rules; control representatives keep the stricter range.
struct DerivedThermalMetrics: Equatable {
    let cpuTemperature: Double
    let maximumTemperature: Double
    let compositeTemperature: Double
    let hasCompositeComponents: Bool
    let categoryAverages: [SensorCategory: Double]
    let categoryRepresentatives: [SensorCategory: Double]

    static func calculate(sensors: [TemperatureSensor], staleSensorIDs: Set<String>) -> Self {
        var buckets = [CategoryAccumulator](repeating: CategoryAccumulator(), count: SensorCategory.allCases.count)
        var maximum = 0.0
        for sensor in sensors {
            guard !staleSensorIDs.contains(sensor.id) else { continue }
            // Infer transport once; IOHID channels otherwise repeat the string
            // classification through the two computed property comparisons.
            let origin = sensor.origin
            guard origin == .smc || origin == .iohid else { continue }
            let value = sensor.temperature
            buckets[index(for: sensor.category)].ingest(value)
            if ThermalSignalPolicy.validTemperatureRange.contains(value) {
                maximum = max(maximum, value)
            }
        }

        var averages: [SensorCategory: Double] = [:]
        var representatives: [SensorCategory: Double] = [:]
        for category in SensorCategory.allCases {
            let bucket = buckets[index(for: category)]
            if bucket.averageCount > 0 {
                averages[category] = bucket.averageSum / Double(bucket.averageCount)
            }
            if bucket.validCount > 0 {
                switch category {
                case .battery, .ambient:
                    representatives[category] = bucket.validSum / Double(bucket.validCount)
                case .cpu, .gpu, .ssd, .memory, .other:
                    representatives[category] = bucket.validMaximum
                }
            }
        }

        var components: [(average: Double, weight: Double)] = []
        for (category, weight) in [(SensorCategory.cpu, 0.40), (.gpu, 0.35), (.ssd, 0.15), (.battery, 0.10)] {
            let bucket = buckets[index(for: category)]
            let average = bucket.positiveCount > 0 ? bucket.positiveSum / Double(bucket.positiveCount) : 0
            if average > 0 { components.append((average, weight)) }
        }
        let composite: Double
        if components.isEmpty {
            composite = maximum
        } else {
            let hottest = components.map(\.average).max() ?? 0
            var totalWeight = 0.0
            var weightedSum = 0.0
            for component in components {
                let weight = component.weight + (component.average == hottest ? 0.15 : 0)
                weightedSum += component.average * weight
                totalWeight += weight
            }
            composite = totalWeight > 0 ? weightedSum / totalWeight : maximum
        }
        return Self(
            cpuTemperature: representatives[.cpu] ?? 0,
            maximumTemperature: maximum,
            compositeTemperature: composite,
            hasCompositeComponents: !components.isEmpty,
            categoryAverages: averages,
            categoryRepresentatives: representatives
        )
    }

    private static func index(for category: SensorCategory) -> Int {
        switch category {
        case .cpu: 0
        case .gpu: 1
        case .ssd: 2
        case .battery: 3
        case .memory: 4
        case .ambient: 5
        case .other: 6
        }
    }

    private struct CategoryAccumulator {
        var positiveSum = 0.0
        var positiveCount = 0
        var averageSum = 0.0
        var averageCount = 0
        var validSum = 0.0
        var validCount = 0
        var validMaximum = 0.0

        mutating func ingest(_ value: Double) {
            if value > 0 {
                positiveSum += value
                positiveCount += 1
            }
            if value.isFinite && value >= 5 {
                averageSum += value
                averageCount += 1
            }
            if value.isFinite && ThermalSignalPolicy.validTemperatureRange.contains(value) {
                validSum += value
                validCount += 1
                validMaximum = max(validMaximum, value)
            }
        }
    }
}
