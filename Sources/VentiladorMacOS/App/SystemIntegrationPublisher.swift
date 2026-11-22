import CoreSpotlight
import Foundation
import VentiladorAutomationCore
import WidgetKit

@MainActor
enum SystemIntegrationPublisher {
    private static var lastProfiles: [AutomationProfileDescriptor] = []
    private static var lastReload = Date.distantPast
    private static var lastPublishedMode: String?
    private static var lastPublishedProfileName: String?
    private static var indexingTask: Task<Void, Never>?

    static func publish(snapshot: ThermalStatusSnapshot, profiles: [FanControlProfile], controlAuthorized: Bool) {
        let descriptors = profiles.map {
            AutomationProfileDescriptor(id: $0.id, name: $0.name, isBuiltIn: $0.isBuiltIn)
        }
        let shared = SharedThermalSnapshot(
            timestamp: snapshot.timestamp, compositeTemperature: snapshot.compositeTemperature,
            maximumTemperature: snapshot.maximumTemperature, actualFanRPMs: snapshot.actualFanRPMs,
            modeRawValue: snapshot.mode?.rawValue, profileName: snapshot.profileName,
            controlAuthorized: controlAuthorized, profiles: descriptors)
        do {
            let stateChanged =
                snapshot.mode?.rawValue != lastPublishedMode || snapshot.profileName != lastPublishedProfileName
            if try SharedSnapshotStore.configured().write(shared),
                stateChanged || Date().timeIntervalSince(lastReload) >= 15 * 60
            {
                WidgetCenter.shared.reloadTimelines(ofKind: "VentiladorThermalWidget")
                lastReload = Date()
            }
            lastPublishedMode = snapshot.mode?.rawValue
            lastPublishedProfileName = snapshot.profileName
        } catch {
            AppLogger.monitor.error(
                "Could not publish widget snapshot: \(error.localizedDescription, privacy: .private)")
        }
        guard descriptors != lastProfiles else { return }
        lastProfiles = descriptors
        indexingTask?.cancel()
        let entities = profiles.map(CoolingProfileEntity.init)
        indexingTask = Task {
            do {
                let index = CSSearchableIndex.default()
                try Task.checkCancellation()
                try await index.deleteAppEntities(ofType: CoolingProfileEntity.self)
                try Task.checkCancellation()
                try await index.indexAppEntities(entities)
            } catch {
                if !Task.isCancelled {
                    AppLogger.monitor.error(
                        "Could not index cooling profiles: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
    }

    static func invalidate() {
        let store = SharedSnapshotStore.configured()
        guard store.directory != nil else { return }
        store.invalidate()
        WidgetCenter.shared.reloadTimelines(ofKind: "VentiladorThermalWidget")
    }
}
