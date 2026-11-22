import Foundation
import ServiceManagement
import VentiladorXPCProtocol

final class XPCReplyGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ value: sending Value, beforeResume: () -> Void = {}) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return false }
        // Claim first, then retire failed transport before allowing a caller
        // to retry. A competing late reply must not run this cleanup again.
        beforeResume()
        pending.resume(returning: value)
        return true
    }
}

private actor FanControlXPCClient {
    private var connection: NSXPCConnection?
    private var connectionGeneration: UInt64 = 0

    func ping() async -> Bool {
        await perform(timeout: 3) { proxy, reply in proxy.ping(withReply: reply) }.success
    }

    func setFanSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.setFanSpeed(fanIndex, rpm: rpm, withReply: reply)
        }.success
    }

    func setFanMode(fanIndex: Int, manual: Bool) async -> Bool {
        guard !manual || !Task.isCancelled else { return false }
        return await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.setFanMode(fanIndex, manual: manual, withReply: reply)
        }.success
    }

    func applyFanState(
        fanIndex: Int,
        manual: Bool,
        targetRPM: Double?
    ) async -> Bool {
        guard !manual || !Task.isCancelled else { return false }
        return await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.applyFanState(
                fanIndex,
                manual: manual,
                targetRPM: targetRPM ?? 0,
                hasTarget: targetRPM != nil,
                withReply: reply
            )
        }.success
    }

    func resetAllFans() async -> Bool {
        await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.resetAllFans(withReply: reply)
        }.success
    }

    func beginPowerTransitionSafetyWindow(duration: TimeInterval) async -> Bool {
        await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.beginPowerTransitionSafetyWindow(duration, withReply: reply)
        }.success
    }

    func heartbeat(controlledFanCount: Int) async -> FanControlLeaseStatus? {
        let (activeConnection, generation) = resolvedConnection()
        return await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<FanControlLeaseStatus?>(continuation)
            let proxy = activeConnection.remoteObjectProxyWithErrorHandler { [weak self] _ in
                Self.completeFailure(gate, returning: nil, client: self, generation: generation)
            } as? FanControlXPCProtocol
            guard let proxy else {
                finishFailure(gate, returning: nil, generation: generation)
                return
            }
            proxy.heartbeat(controlledFanCount: controlledFanCount) { success, data in
                let status = success ? try? JSONDecoder().decode(FanControlLeaseStatus.self, from: data) : nil
                gate.finish(status)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
                Self.completeFailure(gate, returning: nil, client: self, generation: generation)
            }
        }
    }

    func diagnostics() async -> Data? {
        let (activeConnection, generation) = resolvedConnection()
        return await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<Data?>(continuation)
            let proxy = activeConnection.remoteObjectProxyWithErrorHandler { [weak self] _ in
                Self.completeFailure(gate, returning: nil, client: self, generation: generation)
            } as? FanControlXPCProtocol
            guard let proxy else {
                finishFailure(gate, returning: nil, generation: generation)
                return
            }
            proxy.diagnostics { data in gate.finish(data) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
                Self.completeFailure(gate, returning: nil, client: self, generation: generation)
            }
        }
    }

    func disconnect() {
        invalidateConnection(ifGeneration: connectionGeneration)
    }

    private func perform(
        timeout: TimeInterval,
        _ operation: @escaping (
            FanControlXPCProtocol,
            @escaping @Sendable (Bool, String) -> Void
        ) -> Void
    ) async -> (success: Bool, message: String) {
        let (activeConnection, generation) = resolvedConnection()
        return await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<(success: Bool, message: String)>(continuation)
            let proxy = activeConnection.remoteObjectProxyWithErrorHandler { [weak self] _ in
                Self.completeFailure(gate, returning: (false, "XPC connection failed"),
                    client: self, generation: generation)
            } as? FanControlXPCProtocol
            guard let proxy else {
                finishFailure(gate, returning: (false, "XPC proxy unavailable"), generation: generation)
                return
            }
            operation(proxy) { success, message in gate.finish((success, message)) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
                Self.completeFailure(gate, returning: (false, "XPC operation timed out"),
                    client: self, generation: generation)
            }
        }
    }

    private nonisolated static func completeFailure<Value: Sendable>(
        _ gate: XPCReplyGate<Value>,
        returning value: Value,
        client: FanControlXPCClient?,
        generation: UInt64
    ) {
        Task {
            if let client {
                await client.finishFailure(gate, returning: value, generation: generation)
            } else {
                gate.finish(value)
            }
        }
    }

    private func finishFailure<Value: Sendable>(
        _ gate: XPCReplyGate<Value>,
        returning value: Value,
        generation: UInt64
    ) {
        gate.finish(value) {
            invalidateConnection(ifGeneration: generation)
        }
    }

    private func resolvedConnection() -> (NSXPCConnection, UInt64) {
        if let connection { return (connection, connectionGeneration) }
        connectionGeneration &+= 1
        let generation = connectionGeneration
        let newConnection = NSXPCConnection(
            machServiceName: FanControlXPC.machServiceName,
            options: .privileged
        )
        newConnection.remoteObjectInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
        newConnection.invalidationHandler = { [weak self] in
            Task { await self?.connectionEnded(generation: generation) }
        }
        newConnection.interruptionHandler = { [weak self] in
            Task { await self?.connectionEnded(generation: generation) }
        }
        newConnection.resume()
        connection = newConnection
        return (newConnection, generation)
    }

    private func connectionEnded(generation: UInt64) {
        invalidateConnection(ifGeneration: generation)
    }

    private func invalidateConnection(ifGeneration generation: UInt64) {
        guard generation == connectionGeneration else { return }
        let retiredConnection = connection
        connection = nil
        retiredConnection?.invalidate()
    }
}

/// ServiceManagement keeps an authorization record across app updates. A
/// changed ad-hoc signature can leave that record stale, which surfaces as
/// kSMErrorInvalidSignature even though the current bundle verifies correctly.
/// These errors are safe to repair by unregistering the stale record once and
/// registering the current embedded daemon again.
enum SMAppServiceRecoveryPolicy {
    static func shouldRefreshRegistration(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SMAppServiceErrorDomain else { return false }
        return nsError.code == Int(kSMErrorInvalidSignature)
            || nsError.code == Int(kSMErrorInvalidPlist)
            || nsError.code == Int(kSMErrorJobPlistNotFound)
            || nsError.code == Int(kSMErrorToolNotValid)
    }
}

@MainActor
final class SMCHelperService {
    private static let client = FanControlXPCClient()
    private static let lifecycle = HelperLifecycleCoordinator()
    private static let previousAuthorizationKey = "privilegedControlPreviouslyAuthorized"
    private(set) static var lastRegistrationFailure: String?
    private static let legacyDaemonDescriptors: [(plistName: String, migrationKey: String)] = [
        ("com.diogo.VentiladorMacOS.helper.plist", "legacyDiogoHelperMigrationCompleted"),
        ("com.diegoverdezoto.VentiladorMacOS.helper.plist", "legacyDiegoHelperMigrationCompleted")
    ]

    private static var daemonService: SMAppService {
        SMAppService.daemon(plistName: FanControlXPC.daemonPlistName)
    }

    /// v3.1 and earlier used a different launchd label. The migration-only
    /// manifest lets ServiceManagement unregister that obsolete privileged
    /// item without shell commands, credentials, or direct launchd file access.
    static var isInstalled: Bool {
        daemonService.status == .enabled
    }

    static var requiresApproval: Bool {
        daemonService.status == .requiresApproval
    }

    static var wasPreviouslyAuthorized: Bool {
        UserDefaults.standard.bool(forKey: previousAuthorizationKey)
    }

    static var statusDescription: String {
        switch daemonService.status {
        case .enabled: "Autorizado mediante XPC"
        case .requiresApproval: "Pendiente en Ítems de inicio"
        case .notRegistered: "No registrado"
        case .notFound: "Componente no encontrado en la app"
        @unknown default: "Estado desconocido"
        }
    }

    static var userFacingFailureDescription: String? {
        guard let lastRegistrationFailure else { return nil }
        return lastRegistrationFailure
    }

    static func installHelper(openSystemSettingsIfNeeded: Bool = true) async -> Bool {
        let installationGeneration = lifecycle.currentGeneration
        let installed = await lifecycle.install {
            await performInstallation()
        }
        // A user-initiated call may join an automatic reconnect that did not
        // request Settings. Honor that user's request after the shared result.
        if !installed, openSystemSettingsIfNeeded, !Task.isCancelled,
           lifecycle.acceptsInstallationResult(from: installationGeneration),
           daemonService.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        return installed
    }

    private static func performInstallation() async -> Bool {
        do {
            try Task.checkCancellation()
            lastRegistrationFailure = nil
            try await migrateLegacyDaemonIfNeeded()
            try Task.checkCancellation()

            // Preserve the user's existing consent before an app update
            // temporarily removes the launchd registration.
            if daemonService.status == .enabled {
                try Task.checkCancellation()
                UserDefaults.standard.set(true, forKey: previousAuthorizationKey)
            }
            if daemonService.status == .notRegistered || daemonService.status == .notFound {
                try await registerDaemonWithRetry()
            }

            if daemonService.status == .requiresApproval {
                try Task.checkCancellation()
                AppLogger.helper.notice("Privileged XPC daemon requires user approval in System Settings")
                startApprovalWatcher()
                return false
            }

            guard daemonService.status == .enabled else { return false }
            var responsive = try await waitForDaemonResponse()
            try Task.checkCancellation()

            // Apple requires re-registration when the embedded daemon binary
            // changes. A registered but unreachable service is normally the
            // previous app version still held by launchd.
            if !responsive {
                AppLogger.helper.notice("Refreshing registered XPC daemon after an app update")
                try Task.checkCancellation()
                await client.disconnect()
                try Task.checkCancellation()
                try await daemonService.unregister()
                try Task.checkCancellation()
                try await registerDaemonWithRetry(afterUnregister: true)
                try Task.checkCancellation()

                if daemonService.status == .requiresApproval {
                    startApprovalWatcher()
                    return false
                }
                guard daemonService.status == .enabled else { return false }
                responsive = try await waitForDaemonResponse()
                try Task.checkCancellation()
            }
            if responsive {
                try Task.checkCancellation()
                cancelApprovalWatcher()
                lastRegistrationFailure = nil
                UserDefaults.standard.set(true, forKey: previousAuthorizationKey)
                NotificationCenter.default.post(name: .smcHelperInstalled, object: nil)
            }
            return responsive
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            lastRegistrationFailure = registrationFailureDescription(for: error)
            AppLogger.helper.error("Could not register XPC daemon: \(error.localizedDescription, privacy: .private)")
            // `register()` can report the user's denial while macOS has
            // already moved the item to `.requiresApproval`. Keep watching
            // that state so enabling the item in System Settings immediately
            // reconnects the app instead of requiring another tap or reboot.
            if daemonService.status == .requiresApproval {
                startApprovalWatcher()
            }
            return false
        }
    }

    static func uninstallHelper() async -> Bool {
        guard !Task.isCancelled else { return false }
        cancelApprovalWatcher()
        return await lifecycle.uninstall {
            await performUninstallation()
        }
    }

    private static func performUninstallation() async -> Bool {
        do {
            try Task.checkCancellation()
            _ = await client.resetAllFans()
            try Task.checkCancellation()
            await client.disconnect()
            try Task.checkCancellation()
            if daemonService.status != .notRegistered && daemonService.status != .notFound {
                try await daemonService.unregister()
                try Task.checkCancellation()
            }
            let removed = daemonService.status == .notRegistered || daemonService.status == .notFound
            if removed {
                UserDefaults.standard.set(false, forKey: previousAuthorizationKey)
                NotificationCenter.default.post(name: .smcHelperRemoved, object: nil)
            }
            return removed
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            AppLogger.helper.error("Could not unregister XPC daemon: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    nonisolated static func setFanSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        await client.setFanSpeed(fanIndex: fanIndex, rpm: rpm)
    }

    nonisolated static func enableManualMode(fanIndex: Int, manual: Bool) async -> Bool {
        await client.setFanMode(fanIndex: fanIndex, manual: manual)
    }

    nonisolated static func applyFanState(
        fanIndex: Int,
        manual: Bool,
        targetRPM: Double?
    ) async -> Bool {
        await client.applyFanState(
            fanIndex: fanIndex,
            manual: manual,
            targetRPM: targetRPM
        )
    }

    nonisolated static func resetAllFans() async -> Bool {
        await client.resetAllFans()
    }

    nonisolated static func beginPowerTransitionSafetyWindow(
        duration: TimeInterval = PowerTransitionSafetyPolicy.defaultWindow
    ) async -> Bool {
        await client.beginPowerTransitionSafetyWindow(duration: duration)
    }

    nonisolated static func heartbeat(controlledFanCount: Int) async -> FanControlLeaseStatus? {
        await client.heartbeat(controlledFanCount: controlledFanCount)
    }

    nonisolated static func diagnostics() async -> Data? {
        await client.diagnostics()
    }

    private static func migrateLegacyDaemonIfNeeded() async throws {
        for descriptor in legacyDaemonDescriptors {
            try Task.checkCancellation()
            guard !UserDefaults.standard.bool(forKey: descriptor.migrationKey) else { continue }
            let service = SMAppService.daemon(plistName: descriptor.plistName)
            let status = service.status
            guard status != .notRegistered && status != .notFound else { continue }

            do {
                try Task.checkCancellation()
                try await service.unregister()
                try Task.checkCancellation()
                UserDefaults.standard.set(true, forKey: descriptor.migrationKey)
                AppLogger.helper.notice("Removed obsolete privileged helper registration")
            } catch {
                if Task.isCancelled || error is CancellationError {
                    throw CancellationError()
                }
                // Keep the migration pending so a later launch can retry after
                // ServiceManagement finishes any concurrent login-item update.
                AppLogger.helper.error(
                    "Could not remove obsolete privileged helper registration: \(error.localizedDescription, privacy: .private)"
                )
            }
        }
    }

    private static func waitForDaemonResponse(attempts: Int = 3) async throws -> Bool {
        for attempt in 0..<max(1, attempts) {
            try Task.checkCancellation()
            let responsive = await client.ping()
            try Task.checkCancellation()
            if responsive {
                // Check if the daemon is the correct version
                let diagnosticData = await client.diagnostics()
                try Task.checkCancellation()
                if let diagData = diagnosticData,
                   let json = try? JSONSerialization.jsonObject(with: diagData) as? [String: Any],
                   let schema = json["schema"] as? Int,
                   schema >= FanControlXPC.helperSchemaVersion {
                    return true
                }
                AppLogger.helper.notice("Daemon is responsive but has outdated schema. Forcing reload.")
                return false
            }
            if attempt + 1 < attempts {
                try await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            }
        }
        return false
    }

    /// Service Management can briefly reject registration even after its
    /// asynchronous unregister call has completed. macOS 27 may need more
    /// than a single run-loop turn before accepting the replacement daemon.
    private static func registerDaemonWithRetry(afterUnregister: Bool = false) async throws {
        try Task.checkCancellation()
        if afterUnregister {
            try await Task.sleep(for: .seconds(2))
            try Task.checkCancellation()
        }

        var lastError: Error?
        var refreshedStaleRegistration = false
        for attempt in 0..<4 {
            do {
                try Task.checkCancellation()
                try daemonService.register()
                try Task.checkCancellation()
                return
            } catch {
                if Task.isCancelled || error is CancellationError {
                    throw CancellationError()
                }
                lastError = error
                if daemonService.status == .enabled { return }
                if daemonService.status == .requiresApproval { throw error }
                if !refreshedStaleRegistration,
                   SMAppServiceRecoveryPolicy.shouldRefreshRegistration(error) {
                    refreshedStaleRegistration = true
                    AppLogger.helper.notice("Refreshing stale ServiceManagement registration after a code-signature or plist mismatch")
                    try Task.checkCancellation()
                    await client.disconnect()
                    try Task.checkCancellation()
                    try? await daemonService.unregister()
                    try Task.checkCancellation()
                    try await Task.sleep(for: .seconds(1))
                    try Task.checkCancellation()
                    continue
                }
                if attempt < 2 {
                    try await Task.sleep(for: .seconds(attempt + 1))
                    try Task.checkCancellation()
                }
            }
        }
        if let lastError { throw lastError }
    }

    private static func registrationFailureDescription(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == SMAppServiceErrorDomain {
            switch nsError.code {
            case Int(kSMErrorInvalidSignature):
                return "macOS conserva una autorización antigua del componente. La app intentó repararla; si Ítems de inicio sigue activo, cierra y abre Ventilador macOS una vez más."
            case Int(kSMErrorInvalidPlist), Int(kSMErrorJobPlistNotFound), Int(kSMErrorToolNotValid):
                return "macOS rechazó la estructura del componente de control. Instala la versión más reciente desde un DMG nuevo y vuelve a autorizarla en Ítems de inicio."
            case Int(kSMErrorLaunchDeniedByUser):
                return "macOS aún no ha aprobado el componente. Activa Ventilador macOS en Ajustes del Sistema › General › Ítems de inicio."
            default:
                break
            }
        }
        return "macOS no pudo registrar o iniciar el servicio XPC de control (\(nsError.domain) / \(nsError.code))."
    }

    // MARK: - Approval watcher

    /// Active watcher task; kept to avoid launching duplicate watchers.
    private static var approvalWatcherTask: Task<Void, Never>?
    private static var approvalWatcherGeneration: UInt64 = 0

    /// Polls `SMAppService` every 2 s for up to 5 minutes while the daemon
    /// status is `requiresApproval`. The instant macOS flips it to `.enabled`
    /// (because the user toggled the switch in System Settings › Login Items)
    /// this method calls `installHelper()` to establish the XPC connection and
    /// posts `smcHelperInstalled` — automatically unblocking RPM control
    /// without requiring the user to tap "Autorizar control" again.
    private static func startApprovalWatcher() {
        guard !Task.isCancelled, !lifecycle.isRemoving else { return }
        guard approvalWatcherTask == nil else { return }
        guard daemonService.status == .requiresApproval else { return }

        AppLogger.helper.notice("Approval watcher started — waiting for user to enable daemon in System Settings")
        approvalWatcherGeneration &+= 1
        let watcherGeneration = approvalWatcherGeneration
        approvalWatcherTask = Task { @MainActor in
            defer {
                if watcherGeneration == approvalWatcherGeneration {
                    approvalWatcherTask = nil
                }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(300))
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, watcherGeneration == approvalWatcherGeneration,
                      !lifecycle.isRemoving else { return }

                let status = daemonService.status
                // Any status other than requiresApproval means a state change happened.
                // If it became enabled, complete the connection; otherwise stop watching.
                guard status == .requiresApproval || status == .enabled else {
                    AppLogger.helper.notice("Approval watcher: unexpected daemon status; stopping")
                    return
                }
                guard status == .enabled else { continue }

                AppLogger.helper.notice("Approval watcher: daemon approved; finalizing XPC connection")
                _ = await installHelper(openSystemSettingsIfNeeded: false)
                return
            }
            AppLogger.helper.notice("Approval watcher timed out after 5 minutes")
        }
    }

    private static func cancelApprovalWatcher() {
        approvalWatcherGeneration &+= 1
        approvalWatcherTask?.cancel()
        approvalWatcherTask = nil
    }
}

extension Notification.Name {
    static let smcHelperInstalled = Notification.Name("SMCHelperInstalled")
    static let smcHelperRemoved = Notification.Name("SMCHelperRemoved")
}
