import Foundation

/// Serializes ServiceManagement mutations across startup, approval polling,
/// reconnects, and Settings. Removal invalidates every earlier installation.
@MainActor
final class HelperLifecycleCoordinator {
    private struct Installation {
        let id: UUID
        let generation: UInt64
        let task: Task<Bool, Never>
    }

    private struct Removal {
        let id: UUID
        let task: Task<Bool, Never>
    }

    private var generation: UInt64 = 0
    private var installation: Installation?
    private var removal: Removal?

    var isRemoving: Bool { removal != nil }
    var currentGeneration: UInt64 { generation }

    func acceptsInstallationResult(from generation: UInt64) -> Bool {
        removal == nil && generation == self.generation
    }

    func install(
        operation: @escaping @MainActor @Sendable () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, removal == nil else { return false }
        let pending: Installation
        if let installation {
            pending = installation
        } else {
            let task = Task { @MainActor in
                guard !Task.isCancelled else { return false }
                let result = await operation()
                return !Task.isCancelled && result
            }
            pending = Installation(id: UUID(), generation: generation, task: task)
            installation = pending
        }

        let result = await pending.task.value
        if installation?.id == pending.id {
            installation = nil
        }
        return !Task.isCancelled && acceptsInstallationResult(from: pending.generation) && result
    }

    func uninstall(
        operation: @escaping @MainActor @Sendable () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let pending: Removal
        if let removal {
            pending = removal
        } else {
            generation &+= 1
            let activeInstallation = installation?.task
            installation = nil
            activeInstallation?.cancel()
            let task = Task { @MainActor in
                if let activeInstallation {
                    _ = await activeInstallation.value
                }
                guard !Task.isCancelled else { return false }
                let result = await operation()
                return !Task.isCancelled && result
            }
            pending = Removal(id: UUID(), task: task)
            removal = pending
        }

        let result = await pending.task.value
        if removal?.id == pending.id {
            removal = nil
        }
        return !Task.isCancelled && result
    }
}
