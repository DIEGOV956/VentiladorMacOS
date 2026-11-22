import Foundation

/// One coherent search result for a render. Count, groups and derived sections
/// share the same pass instead of repeating text normalization for each view.
struct SensorBrowserSnapshot {
    private(set) var hardwareChannels: [TemperatureSensor] = []
    private(set) var hardwareByCategory: [SensorCategory: [TemperatureSensor]] = [:]
    private(set) var calculatedReadings: [TemperatureSensor] = []
    private(set) var unverifiedReadings: [TemperatureSensor] = []

    var count: Int { hardwareChannels.count + calculatedReadings.count + unverifiedReadings.count }
    var isEmpty: Bool { count == 0 }

    init(sensors: [TemperatureSensor], query: SensorBrowserQuery, category: SensorCategory?) {
        for sensor in sensors {
            guard category == nil || sensor.category == category, query.matches(sensor) else { continue }
            switch sensor.origin {
            case .smc, .iohid:
                hardwareChannels.append(sensor)
                hardwareByCategory[sensor.category, default: []].append(sensor)
            case .calculated:
                calculatedReadings.append(sensor)
            case .unknown:
                unverifiedReadings.append(sensor)
            }
        }
    }
}
