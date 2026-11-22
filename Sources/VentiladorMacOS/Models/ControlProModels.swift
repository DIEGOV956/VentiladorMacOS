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

public enum CurveInterpolationMode: String, Codable, CaseIterable, Sendable {
    case linear
    case intelligentSpline

    var displayName: String {
        switch self {
        case .linear: return "Lineal (Estándar)".localized
        case .intelligentSpline: return "Curva S suavizada (transición gradual)".localized
        }
    }
}

struct SensorFanRule: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var source: SensorRuleSource
    /// SensorCategory.rawValue for category rules or the SMC key for sensor rules.
    var sourceID: String?
    var isEnabled: Bool
    var curve: [ThermalCurvePoint]
    var interpolationMode: CurveInterpolationMode

    enum CodingKeys: String, CodingKey {
        case id, name, source, sourceID, isEnabled, curve, interpolationMode
    }

    init(
        id: UUID = UUID(),
        name: String,
        source: SensorRuleSource,
        sourceID: String? = nil,
        isEnabled: Bool = true,
        curve: [ThermalCurvePoint],
        interpolationMode: CurveInterpolationMode = .linear
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.sourceID = sourceID
        self.isEnabled = isEnabled
        self.curve = curve
        self.interpolationMode = interpolationMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decode(String.self, forKey: .name)
        self.source = try container.decode(SensorRuleSource.self, forKey: .source)
        self.sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.curve = try container.decode([ThermalCurvePoint].self, forKey: .curve)
        self.interpolationMode = try container.decodeIfPresent(CurveInterpolationMode.self, forKey: .interpolationMode) ?? .linear
    }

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
            return sensors.filter(\.isHardwareChannel).map(\.temperature).filter(Self.validTemperature).max()
        case .category:
            guard let sourceID, let category = SensorCategory(rawValue: sourceID) else { return nil }
            let values = sensors
                .filter { $0.category == category && $0.isHardwareChannel }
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
        return FanCurveInterpolator.fraction(at: temperature, points: curve, mode: interpolationMode)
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

    /// Evaluates target fraction for a specific sensor temperature (used for bound fans).
    func targetFraction(for temperature: Double) -> Double? {
        guard temperature.isFinite else { return nil }
        let targets = rules.compactMap { rule -> Double? in
            rule.targetFraction(for: temperature)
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

    /// The single adaptive profile exposed by Intelligent mode.  Its two
    /// sensor rules combine a balanced composite response with a protective
    /// hottest-sensor response; workload evidence, learning and the cooling
    /// preference then refine the target continuously.
    static let unifiedIntelligent: FanControlProfile = FanControlProfile(
        id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
        name: "Inteligente",
        rules: [
            SensorFanRule(
                name: "Temperatura compuesta",
                source: .composite,
                curve: [
                    .init(temperature: 38, fanFraction: 0.04),
                    .init(temperature: 50, fanFraction: 0.18),
                    .init(temperature: 64, fanFraction: 0.52),
                    .init(temperature: 74, fanFraction: 0.80),
                    .init(temperature: 84, fanFraction: 1.0)
                ]
            ),
            SensorFanRule(
                name: "Protección del sensor más caliente",
                source: .hottest,
                curve: [
                    .init(temperature: 68, fanFraction: 0.12),
                    .init(temperature: 78, fanFraction: 0.38),
                    .init(temperature: 88, fanFraction: 0.70),
                    .init(temperature: 95, fanFraction: 1.0)
                ]
            )
        ],
        minimumFraction: 0.04,
        maximumFraction: 1,
        isBuiltIn: true
    )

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
            name: "Máximo Rendimiento",
            rules: [SensorFanRule(
                name: "Sensor crítico",
                source: .hottest,
                curve: [
                    .init(temperature: 35, fanFraction: 0.25),
                    .init(temperature: 45, fanFraction: 0.50),
                    .init(temperature: 55, fanFraction: 0.75),
                    .init(temperature: 68, fanFraction: 0.90),
                    .init(temperature: 78, fanFraction: 1.0)
                ]
            )],
            minimumFraction: 0.25,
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
    static func fraction(
        at temperature: Double,
        points: [ThermalCurvePoint],
        mode: CurveInterpolationMode = .linear
    ) -> Double? {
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
            let rawProgress = (temperature - lower.temperature) / range
            let clampedU = min(max(rawProgress, 0.0), 1.0)
            let progress: Double
            switch mode {
            case .linear:
                progress = clampedU
            case .intelligentSpline:
                // Smoothstep C1 Hermite spline (eliminates derivative discontinuities and hunting): 3u^2 - 2u^3
                progress = clampedU * clampedU * (3.0 - 2.0 * clampedU)
            }
            return min(
                max(lower.fraction + progress * (upper.fraction - lower.fraction), 0),
                1
            )
        }
        return last.fraction
    }
}
