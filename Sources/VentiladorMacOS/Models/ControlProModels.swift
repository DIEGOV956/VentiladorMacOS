import Foundation

struct ThermalCurvePoint: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var temperature: Double
    var fanFraction: Double

    init(temperature: Double, fanFraction: Double) {
        self.temperature = temperature
        self.fanFraction = fanFraction.isFinite
            ? min(max(fanFraction, 0), 1)
            : 0
    }
}

enum SensorRuleSource: String, Codable, CaseIterable, Sendable {
    case composite
    case hottest
    case category
    case sensor

    var displayName: String {
        switch self {
        case .composite: return "Temperatura compuesta".localized
        case .hottest: return "Sensor más caliente".localized
        case .category: return "Categoría".localized
        case .sensor: return "Sensor específico".localized
        }
    }
}

struct SensorFanRule: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var source: SensorRuleSource
    /// SensorCategory.rawValue for category rules or the SMC key for sensor rules.
    var sourceID: String?
    var isEnabled = true
    var curve: [ThermalCurvePoint]

    func observedTemperature(
        sensors: [TemperatureSensor],
        compositeTemperature: Double
    ) -> Double? {
        switch source {
        case .composite:
            return compositeTemperature.isFinite && compositeTemperature > 0
                ? compositeTemperature
                : nil
        case .hottest:
            return sensors.map(\.temperature).filter(Self.validTemperature).max()
        case .category:
            guard let sourceID, let category = SensorCategory(rawValue: sourceID) else { return nil }
            let values = sensors
                .filter { $0.category == category }
                .map(\.temperature)
                .filter(Self.validTemperature)
            return values.max()
        case .sensor:
            guard let sourceID,
                  let value = sensors.first(where: { $0.id == sourceID })?.temperature,
                  Self.validTemperature(value) else { return nil }
            return value
        }
    }

    func targetFraction(for temperature: Double) -> Double? {
        guard isEnabled, temperature.isFinite else { return nil }
        return FanCurveInterpolator.fraction(at: temperature, points: curve)
    }

    private static func validTemperature(_ value: Double) -> Bool {
        value.isFinite && (5...115).contains(value)
    }
}

struct FanControlProfile: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var rules: [SensorFanRule]
    var minimumFraction: Double
    var maximumFraction: Double
    var isBuiltIn: Bool
    var fixedSpeedRPM: Int?

    var activationMode: FanMode {
        fixedSpeedRPM == nil ? .smart : .manual
    }

    init(
        id: UUID = UUID(),
        name: String,
        rules: [SensorFanRule] = [],
        minimumFraction: Double = 0.0,
        maximumFraction: Double = 1.0,
        isBuiltIn: Bool = false,
        fixedSpeedRPM: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.rules = rules
        self.minimumFraction = minimumFraction
        self.maximumFraction = maximumFraction
        self.isBuiltIn = isBuiltIn
        self.fixedSpeedRPM = fixedSpeedRPM
    }

    func targetFraction(
        sensors: [TemperatureSensor],
        compositeTemperature: Double
    ) -> Double? {
        let targets = rules.compactMap { rule -> Double? in
            guard let temperature = rule.observedTemperature(
                sensors: sensors,
                compositeTemperature: compositeTemperature
            ) else { return nil }
            return rule.targetFraction(for: temperature)
        }
        guard let hottestRuleTarget = targets.max() else { return nil }
        let lower = minimumFraction.isFinite
            ? min(max(minimumFraction, 0), 1)
            : 0
        let upper = maximumFraction.isFinite
            ? min(max(maximumFraction, lower), 1)
            : 1
        return min(max(hottestRuleTarget, lower), upper)
    }

    static let builtIns: [FanControlProfile] = [
        FanControlProfile(
            name: "Silencioso",
            rules: [SensorFanRule(
                name: "Compuesta",
                source: .composite,
                curve: [
                    .init(temperature: 40, fanFraction: 0),
                    .init(temperature: 55, fanFraction: 0.08),
                    .init(temperature: 68, fanFraction: 0.38),
                    .init(temperature: 78, fanFraction: 0.72),
                    .init(temperature: 88, fanFraction: 1)
                ]
            )],
            minimumFraction: 0,
            maximumFraction: 1,
            isBuiltIn: true
        ),
        FanControlProfile(
            name: "Equilibrado",
            rules: [SensorFanRule(
                name: "Compuesta",
                source: .composite,
                curve: [
                    .init(temperature: 38, fanFraction: 0),
                    .init(temperature: 50, fanFraction: 0.18),
                    .init(temperature: 64, fanFraction: 0.52),
                    .init(temperature: 74, fanFraction: 0.78),
                    .init(temperature: 84, fanFraction: 1)
                ]
            )],
            minimumFraction: 0,
            maximumFraction: 1,
            isBuiltIn: true
        ),
        FanControlProfile(
            name: "Rendimiento",
            rules: [SensorFanRule(
                name: "Sensor crítico",
                source: .hottest,
                curve: [
                    .init(temperature: 35, fanFraction: 0.12),
                    .init(temperature: 45, fanFraction: 0.30),
                    .init(temperature: 58, fanFraction: 0.62),
                    .init(temperature: 70, fanFraction: 0.86),
                    .init(temperature: 80, fanFraction: 1)
                ]
            )],
            minimumFraction: 0.10,
            maximumFraction: 1,
            isBuiltIn: true
        ),
        FanControlProfile(
            name: "Gamer",
            rules: [SensorFanRule(
                name: "Sensor crítico",
                source: .hottest,
                curve: [
                    .init(temperature: 35, fanFraction: 0.20),
                    .init(temperature: 48, fanFraction: 0.45),
                    .init(temperature: 60, fanFraction: 0.70),
                    .init(temperature: 72, fanFraction: 0.88),
                    .init(temperature: 82, fanFraction: 1.0)
                ]
            )],
            minimumFraction: 0.20,
            maximumFraction: 1,
            isBuiltIn: true
        )
    ]
}

enum FanCurveInterpolator {
    static func fraction(at temperature: Double, points: [ThermalCurvePoint]) -> Double? {
        guard temperature.isFinite else { return nil }

        let sorted = points
            .filter { $0.temperature.isFinite && $0.fanFraction.isFinite }
            .map { point in
                (
                    temperature: point.temperature,
                    fraction: min(max(point.fanFraction, 0), 1)
                )
            }
            .sorted { $0.temperature < $1.temperature }

        // Duplicate temperature points would otherwise make interpolation
        // depend on sort stability. Keep the most protective target.
        let normalized = sorted.reduce(into: [(temperature: Double, fraction: Double)]()) {
            result, point in
            if let last = result.last, last.temperature == point.temperature {
                result[result.count - 1].fraction = max(last.fraction, point.fraction)
            } else {
                result.append(point)
            }
        }

        guard let first = normalized.first, let last = normalized.last else { return nil }
        if temperature <= first.temperature { return first.fraction }
        if temperature >= last.temperature { return last.fraction }

        for (lower, upper) in zip(normalized, normalized.dropFirst()) {
            guard temperature <= upper.temperature else { continue }
            let range = upper.temperature - lower.temperature
            guard range > 0 else { continue }
            let progress = (temperature - lower.temperature) / range
            return min(
                max(lower.fraction + progress * (upper.fraction - lower.fraction), 0),
                1
            )
        }
        return last.fraction
    }
}
