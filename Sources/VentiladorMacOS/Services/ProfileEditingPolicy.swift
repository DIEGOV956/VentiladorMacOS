import Foundation

/// Presentation limits match the persisted profile format. A global fixed RPM
/// must belong to every fan's reported range; a missing fan range is not a
/// reason to manufacture a default capability.
enum ProfileEditingPolicy {
    static let maximumRuleCount = 32
    static let maximumPointCount = 64
    static let storedRPMRange: ClosedRange<Double> = 800...7500
    static let curveTemperatureRange: ClosedRange<Double> = 20...105
    static let minimumTemperatureRange: ClosedRange<Double> = 25...95
    static let maximumTemperatureRange: ClosedRange<Double> = 30...105

    static func sharedRPMRange(for fans: [Fan]) -> ClosedRange<Double>? {
        guard !fans.isEmpty, fans.allSatisfy(\.hasValidatedRPMRange) else { return nil }
        let minimum = ceil(max(fans.map(\.minimumRPM).max() ?? 0, storedRPMRange.lowerBound))
        let maximum = floor(min(fans.map(\.maximumRPM).min() ?? 0, storedRPMRange.upperBound))
        guard minimum <= maximum else { return nil }
        return minimum...maximum
    }

    static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        let candidate = value.isFinite ? value : (fallback.isFinite ? fallback : range.lowerBound)
        return min(max(candidate, range.lowerBound), range.upperBound)
    }

    static func twoPointTemperatures(minimum: Double, maximum: Double) -> (minimum: Double, maximum: Double) {
        let lower = clamped(minimum, to: minimumTemperatureRange, fallback: 45)
        let upper = clamped(maximum, to: (lower + 5)...maximumTemperatureRange.upperBound, fallback: 80)
        return (lower, upper)
    }

    static func fixedRPM(_ value: Double, range: ClosedRange<Double>?) -> Int? {
        guard let range, value.isFinite, range.contains(value), storedRPMRange.contains(value) else { return nil }
        let rounded = value.rounded()
        guard range.contains(rounded), storedRPMRange.contains(rounded) else { return nil }
        return Int(rounded)
    }

    static func missingSensorIDs(in profile: FanControlProfile, availableSensorIDs: Set<String>) -> Set<String> {
        Set(
            profile.rules.compactMap { rule in
                guard rule.isEnabled, rule.source == .sensor else { return nil }
                let id = rule.sourceID ?? ""
                return availableSensorIDs.contains(id) ? nil : id
            })
    }
}
