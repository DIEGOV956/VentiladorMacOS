import Foundation

struct MacMaintenanceConditions: Sendable {
    var isLowPowerModeEnabled = false
    var thermalState: ProcessInfo.ThermalState = .nominal
    var isSuspended = false

    var permitsMaintenance: Bool {
        !isLowPowerModeEnabled && !isSuspended && (thermalState == .nominal || thermalState == .fair)
    }
}

@MainActor
protocol MacMaintenanceScheduling: AnyObject {
    var shouldDefer: Bool { get }
    func schedule(
        _ handler: @escaping @Sendable (@escaping @Sendable (NSBackgroundActivityScheduler.Result) -> Void) -> Void
    )
    func invalidate()
}

@MainActor
private final class SystemMacMaintenanceScheduler: MacMaintenanceScheduling {
    private let activity = NSBackgroundActivityScheduler(
        identifier: "com.teamstat.VentiladorMacOS.learning-maintenance")

    init() {
        activity.repeats = true
        activity.interval = 30 * 60
        activity.tolerance = 10 * 60
        activity.qualityOfService = .background
    }

    var shouldDefer: Bool { activity.shouldDefer }

    func schedule(
        _ handler: @escaping @Sendable (@escaping @Sendable (NSBackgroundActivityScheduler.Result) -> Void) -> Void
    ) {
        activity.schedule(handler)
    }

    func invalidate() { activity.invalidate() }
}

/// Opportunistic maintenance only. Sensor sampling, fan targets and watchdog
/// heartbeats retain their independent, nondeferrable control schedules.
@MainActor
final class MacMaintenanceCoordinator {
    private let scheduler: any MacMaintenanceScheduling
    private let conditions: @MainActor () -> MacMaintenanceConditions
    private let operation: @MainActor () async -> Bool
    private var task: Task<Void, Never>?
    private var generation = 0
    private(set) var isScheduled = false

    init(
        scheduler: (any MacMaintenanceScheduling)? = nil,
        conditions: @escaping @MainActor () -> MacMaintenanceConditions,
        operation: @escaping @MainActor () async -> Bool
    ) {
        self.scheduler = scheduler ?? SystemMacMaintenanceScheduler()
        self.conditions = conditions
        self.operation = operation
    }

    func start() {
        guard !isScheduled else { return }
        isScheduled = true
        generation += 1
        let scheduledGeneration = generation
        scheduler.schedule { [weak self] completion in
            Task { @MainActor [weak self] in
                guard let self else { completion(.finished); return }
                guard self.generation == scheduledGeneration else { completion(.finished); return }
                self.perform(completion: completion)
            }
        }
    }

    func stop() {
        guard isScheduled else { return }
        isScheduled = false
        generation += 1
        scheduler.invalidate()
        task?.cancel()
    }

    private func perform(completion: @escaping @Sendable (NSBackgroundActivityScheduler.Result) -> Void) {
        guard isScheduled else { completion(.finished); return }
        guard task == nil, !scheduler.shouldDefer, conditions().permitsMaintenance else {
            completion(.deferred)
            return
        }
        let activeGeneration = generation
        task = Task { @MainActor [weak self] in
            guard let self else { completion(.finished); return }
            let succeeded = await self.operation()
            let canFinish =
                succeeded && !Task.isCancelled && self.isScheduled && activeGeneration == self.generation
                && !self.scheduler.shouldDefer && self.conditions().permitsMaintenance
            self.task = nil
            completion(canFinish ? .finished : .deferred)
        }
    }

    isolated deinit {
        scheduler.invalidate()
        task?.cancel()
    }
}
