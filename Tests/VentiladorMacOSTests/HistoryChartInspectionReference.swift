import Foundation
@testable import VentiladorMacOS

/// The original multi-pass inspection algorithm, retained for equivalence
/// checks and opt-in Release comparisons against identical chart inputs.
enum HistoryChartInspectionReference {
    static func timeDomain(timestamps: [Date], fallback: Date) -> ClosedRange<Date> {
        let dates = timestamps.filter { $0.timeIntervalSinceReferenceDate.isFinite }
        guard let start = dates.min(), let end = dates.max() else {
            return fallback.addingTimeInterval(-1)...fallback
        }
        return start...(end > start ? end : start.addingTimeInterval(1))
    }

    static func nearest(to requested: Date?, in points: [TemperatureDataPoint]) -> HistoryChartInspection? {
        let valid = points.filter { $0.timestamp.timeIntervalSinceReferenceDate.isFinite && $0.temperature.isFinite }
        guard let latest = valid.map(\.timestamp).max() else { return nil }
        let requested = requested ?? latest
        guard requested.timeIntervalSinceReferenceDate.isFinite else { return nil }
        guard let timestamp = valid.min(by: {
            let left = abs($0.timestamp.timeIntervalSince(requested))
            let right = abs($1.timestamp.timeIntervalSince(requested))
            return left == right ? $0.timestamp < $1.timestamp : left < right
        })?.timestamp else { return nil }
        return HistoryChartInspection(timestamp: timestamp,
            readings: valid.filter { $0.timestamp == timestamp }.sorted { $0.sensorId < $1.sensorId })
    }
}
