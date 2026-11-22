import Foundation

struct HistoryChartInspection {
    let timestamp: Date
    let readings: [TemperatureDataPoint]

    /// Both charts share a clock, including earlier decision events, so an
    /// aligned position always represents the same instant in each chart.
    static func timeDomain(timestamps: [Date], fallback: Date = Date()) -> ClosedRange<Date> {
        var earliest = Double.infinity
        var latest = -Double.infinity
        for timestamp in timestamps {
            let seconds = timestamp.timeIntervalSinceReferenceDate
            guard seconds.isFinite else { continue }
            earliest = min(earliest, seconds)
            latest = max(latest, seconds)
        }
        guard earliest.isFinite else {
            return fallback.addingTimeInterval(-1)...fallback
        }
        let start = Date(timeIntervalSinceReferenceDate: earliest)
        let end = Date(timeIntervalSinceReferenceDate: latest)
        return start...(end > start ? end : start.addingTimeInterval(1))
    }

    /// Snap to an actual observation and show only series sampled at that
    /// instant. Interpolating here would present estimates as measured values.
    static func nearest(to requested: Date?, in points: [TemperatureDataPoint]) -> Self? {
        if let requested, !requested.timeIntervalSinceReferenceDate.isFinite { return nil }
        var selectedTimestamp: Date?
        var selectedDistance = Double.infinity
        // Pointer movement only needs the chosen timestamp. Avoid allocating
        // copies of the complete history for filtering and latest-date lookup.
        for point in points {
            guard point.timestamp.timeIntervalSinceReferenceDate.isFinite,
                point.temperature.isFinite
            else { continue }
            if let requested {
                let distance = abs(point.timestamp.timeIntervalSince(requested))
                if let selectedTimestamp,
                    !(distance < selectedDistance
                        || (distance == selectedDistance && point.timestamp < selectedTimestamp))
                {
                    continue
                }
                selectedDistance = distance
            } else if let selectedTimestamp, point.timestamp <= selectedTimestamp {
                continue
            }
            selectedTimestamp = point.timestamp
        }
        guard let timestamp = selectedTimestamp else { return nil }
        // Allocate only the measured series at this instant, preserving their
        // original order when duplicate sensor IDs compare equal during sort.
        var readings = points.filter { $0.timestamp == timestamp && $0.temperature.isFinite }
        readings.sort { $0.sensorId < $1.sensorId }
        return Self(timestamp: timestamp, readings: readings)
    }
}
