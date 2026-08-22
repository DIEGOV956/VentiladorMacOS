import Foundation
import ServiceManagement
import VentiladorXPCProtocol

private final class XPCReplyGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ value: sending Value) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
        return pending != nil
    }
}

private actor FanControlXPCClient {
    private var connection: NSXPCConnection?
    private var connectionGeneration: UInt64 = 0

    func ping() async -> Bool {
        await perform(timeout: 3) { proxy, reply in proxy.ping(withReply: reply) }.success
    }

    func setFanSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.setFanSpeed(fanIndex, rpm: rpm, withReply: reply)
        }.success
    }

    func setFanMode(fanIndex: Int, manual: Bool) async -> Bool {
        await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
            proxy.setFanMode(fanIndex, manual: manual, withReply: reply)
        }.success
    }

    func applyFanState(
        fanIndex: Int,
        manual: Bool,
        targetRPM: Double?
    ) async -> Bool {
        await perform(timeout: FanControlXPC.controlOperationTimeout) { proxy, reply in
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
                if gate.finish(nil) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            } as? FanControlXPCProtocol
            guard let proxy else {
                if gate.finish(nil) {
                    invalidateConnection(ifGeneration: generation)
                }
                return
            }
            proxy.heartbeat(controlledFanCount: controlledFanCount) { success, data in
                let status = success ? try? JSONDecoder().decode(FanControlLeaseStatus.self, from: data) : nil
                gate.finish(status)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
                if gate.finish(nil) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            }
        }
    }

    func diagnostics() async -> Data? {
        let (activeConnection, generation) = resolvedConnection()
        return await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<Data?>(continuation)
            let proxy = activeConnection.remoteObjectProxyWithErrorHandler { [weak self] _ in
                if gate.finish(nil) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            } as? FanControlXPCProtocol
            guard let proxy else {
                if gate.finish(nil) {
                    invalidateConnection(ifGeneration: generation)
                }
                return
            }
            proxy.diagnostics { data in gate.finish(data) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
                if gate.finish(nil) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            }
        }
    }

    func disconnect() {
        connection?.invalidate()
        connection = nil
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
                if gate.finish((false, "XPC connection failed")) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            } as? FanControlXPCProtocol
            guard let proxy else {
                if gate.finish((false, "XPC proxy unavailable")) {
                    invalidateConnection(ifGeneration: generation)
                }
                return
            }
            operation(proxy) { success, message in gate.finish((success, message)) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
                if gate.finish((false, "XPC operation timed out")) {
                    Task { await self?.invalidateConnection(ifGeneration: generation) }
                }
            }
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
        guard generation == connectionGeneration else { return }
        connection = nil
    }

    private func invalidateConnection(ifGeneration generation: UInt64) {
        guard generation == connectionGeneration else { return }
        connection?.invalidate()
        connection = nil
    }
}

@MainActor
final class SMCHelperService {
    private static let client = FanControlXPCClient()
    private static let previousAuthorizationKey = "privilegedControlPreviouslyAuthorized"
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

    static func installHelper(openSystemSettingsIfNeeded: Bool = true) async -> Bool {
        do {
            await migrateLegacyDaemonIfNeeded()

            // Preserve the user's existing consent before an app update
            // temporarily removes the launchd registration.
            if daemonService.status == .enabled {
                UserDefaults.standard.set(true, forKey: previousAuthorizationKey)
            }
            if daemonService.status == .notRegistered || daemonService.status == .notFound {
                try await registerDaemonWithRetry()
            }

            if daemonService.status == .requiresApproval {
                if openSystemSettingsIfNeeded {
                    SMAppService.openSystemSettingsLoginItems()
                }
                AppLogger.helper.notice("Privileged XPC daemon requires user approval in System Settings")
                return false
            }

            guard daemonService.status == .enabled else { return false }
            var responsive = await waitForDaemonResponse()

            // Apple requires re-registration when the embedded daemon binary
            // changes. A registered but unreachable service is normally the
            // previous app version still held by launchd.
            if !responsive {
                AppLogger.helper.notice("Refreshing registered XPC daemon after an app update")
                await client.disconnect()
                try await daemonService.unregister()
                try await registerDaemonWithRetry(afterUnregister: true)

                if daemonService.status == .requiresApproval {
                    if openSystemSettingsIfNeeded {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                    return false
                }
                guard daemonService.status == .enabled else { return false }
                responsive = await waitForDaemonResponse()
            }
            if responsive {
                UserDefaults.standard.set(true, forKey: previousAuthorizationKey)
                NotificationCenter.default.post(name: .smcHelperInstalled, object: nil)
            }
            return responsive
        } catch {
            AppLogger.helper.error("Could not register XPC daemon: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func uninstallHelper() async -> Bool {
        _ = await client.resetAllFans()
        await client.disconnect()
        do {
            if daemonService.status != .notRegistered && daemonService.status != .notFound {
                try await daemonService.unregister()
            }
            let removed = daemonService.status == .notRegistered || daemonService.status == .notFound
            if removed {
                UserDefaults.standard.set(false, forKey: previousAuthorizationKey)
                NotificationCenter.default.post(name: .smcHelperRemoved, object: nil)
            }
            return removed
        } catch {
            AppLogger.helper.error("Could not unregister XPC daemon: \(error.localizedDescription, privacy: .public)")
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

    private static func migrateLegacyDaemonIfNeeded() async {
        for descriptor in legacyDaemonDescriptors {
            guard !UserDefaults.standard.bool(forKey: descriptor.migrationKey) else { continue }
            let service = SMAppService.daemon(plistName: descriptor.plistName)
            let status = service.status
            guard status != .notRegistered && status != .notFound else { continue }

            do {
                try await service.unregister()
                UserDefaults.standard.set(true, forKey: descriptor.migrationKey)
                AppLogger.helper.notice("Removed obsolete privileged helper registration")
            } catch {
                // Keep the migration pending so a later launch can retry after
                // ServiceManagement finishes any concurrent login-item update.
                AppLogger.helper.error(
                    "Could not remove obsolete privileged helper registration: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    private static func waitForDaemonResponse(attempts: Int = 3) async -> Bool {
        for attempt in 0..<max(1, attempts) {
            if await client.ping() {
                // Check if the daemon is the correct version
                if let diagData = await client.diagnostics(),
                   let json = try? JSONSerialization.jsonObject(with: diagData) as? [String: Any],
                   let schema = json["schema"] as? Int,
                   schema >= FanControlXPC.helperSchemaVersion {
                    return true
                }
                AppLogger.helper.notice("Daemon is responsive but has outdated schema. Forcing reload.")
                return false
            }
            if attempt + 1 < attempts {
                try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            }
        }
        return false
    }

    /// Service Management can briefly reject registration even after its
    /// asynchronous unregister call has completed. macOS 27 may need more
    /// than a single run-loop turn before accepting the replacement daemon.
    private static func registerDaemonWithRetry(afterUnregister: Bool = false) async throws {
        if afterUnregister {
            try await Task.sleep(for: .seconds(2))
        }

        var lastError: Error?
        for attempt in 0..<3 {
            do {
                try daemonService.register()
                return
            } catch {
                lastError = error
                if daemonService.status == .enabled { return }
                if daemonService.status == .requiresApproval { throw error }
                if attempt < 2 {
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
        }
        if let lastError { throw lastError }
    }
}

extension Notification.Name {
    static let smcHelperInstalled = Notification.Name("SMCHelperInstalled")
    static let smcHelperRemoved = Notification.Name("SMCHelperRemoved")
}
