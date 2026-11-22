import Foundation
import IOKit.ps
import Security
import SystemConfiguration
import Darwin
import OSLog
import CSMCBridge
import VentiladorSMCCore
import VentiladorXPCProtocol

private let helperLog = Logger(
    subsystem: FanControlXPC.helperIdentifier,
    category: "PrivilegedControl"
)

private struct CodeIdentity {
    let identifier: String
    let teamIdentifier: String?
    let path: String
    let cdHash: Data
}

private enum XPCClientValidator {
    static func isAuthorized(_ connection: NSXPCConnection) -> Bool {
        guard let clientIdentity = identity(for: connection),
              let serverIdentity = bundledAppIdentity(),
              let consoleUserIdentifier = activeConsoleUserIdentifier() else {
            return false
        }

        return FanControlClientIdentityPolicy.isAuthorized(
            clientIdentifier: clientIdentity.identifier,
            clientTeamIdentifier: clientIdentity.teamIdentifier,
            clientPath: clientIdentity.path,
            clientCDHash: clientIdentity.cdHash,
            clientUserIdentifier: connection.effectiveUserIdentifier,
            expectedIdentifier: serverIdentity.identifier,
            expectedTeamIdentifier: serverIdentity.teamIdentifier,
            expectedPath: serverIdentity.path,
            expectedCDHash: serverIdentity.cdHash,
            expectedUserIdentifier: consoleUserIdentifier
        )
    }

    private static func identity(for connection: NSXPCConnection) -> CodeIdentity? {
        guard connection.effectiveUserIdentifier != 0,
              connection.processIdentifier > 0 else { return nil }

        var token = audit_token_t()
        guard get_connection_audit_token(
            Unmanaged.passUnretained(connection).toOpaque(),
            &token
        ) else {
            // A PID is not a stable process identity and can be reused. The
            // privileged boundary must fail closed if the kernel audit token
            // is unavailable instead of falling back to PID-based lookup.
            helperLog.error("Rejecting XPC client without kernel audit token")
            return nil
        }

        var tokenCopy = token
        let tokenData = Data(bytes: &tokenCopy, count: MemoryLayout<audit_token_t>.size)
        let attributes: CFDictionary = [
            kSecGuestAttributeAudit as String: tokenData as CFData
        ] as CFDictionary

        var dynamicCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &dynamicCode) == errSecSuccess,
              let dynamicCode,
              SecCodeCheckValidity(
                dynamicCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
              ) == errSecSuccess else {
            return nil
        }
        return identity(for: dynamicCode)
    }

    private static func bundledAppIdentity() -> CodeIdentity? {
        guard let helperURL = runningExecutableURL(),
              let executable = FanControlBundleLayout.mainExecutableURL(
                forHelperExecutable: helperURL
              ) else { return nil }

        var statInfo = stat()
        guard stat(executable.path, &statInfo) == 0,
              (statInfo.st_mode & S_IFMT) == S_IFREG,
              (statInfo.st_mode & 0o022) == 0 else {
            helperLog.fault("Refusing app identity without verified regular-file permissions")
            return nil
        }

        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(
                staticCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
              ) == errSecSuccess else { return nil }

        return identity(for: staticCode)
    }

    /// `launchd` is allowed to supply a relative argv[0] for BundleProgram.
    /// `_NSGetExecutablePath` returns the actual loaded executable location,
    /// avoiding accidental resolution against `/Contents/...`.
    private static func runningExecutableURL() -> URL? {
        var requiredSize: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &requiredSize)
        guard requiredSize > 1 else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(requiredSize))
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            _NSGetExecutablePath(pointer.baseAddress, &requiredSize)
        }
        guard result == 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { pointer in
            String(cString: pointer.baseAddress!)
        }
        return URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
    }

    private static func identity(for dynamicCode: SecCode) -> CodeIdentity? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(dynamicCode, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        return identity(for: staticCode)
    }

    private static func identity(for staticCode: SecStaticCode) -> CodeIdentity? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        ) == errSecSuccess,
        let values = information as? [String: Any],
        let identifier = values[kSecCodeInfoIdentifier as String] as? String,
        let cdHash = values[kSecCodeInfoUnique as String] as? Data else {
            return nil
        }

        var pathURL: CFURL?
        guard SecCodeCopyPath(staticCode, [], &pathURL) == errSecSuccess,
              let path = pathURL as URL? else { return nil }

        return CodeIdentity(
            identifier: identifier,
            teamIdentifier: values[kSecCodeInfoTeamIdentifier as String] as? String,
            path: path.standardizedFileURL.resolvingSymlinksInPath().path,
            cdHash: cdHash
        )
    }

    private static func activeConsoleUserIdentifier() -> uid_t? {
        var userIdentifier: uid_t = 0
        var groupIdentifier: gid_t = 0
        guard let user = SCDynamicStoreCopyConsoleUser(
            nil,
            &userIdentifier,
            &groupIdentifier
        ) as String?,
        !user.isEmpty,
        user != "loginwindow",
        userIdentifier != 0,
        userIdentifier != uid_t.max else {
            return nil
        }
        return userIdentifier
    }
}

/// Thread-safe latch set directly by the IOPowerSources callback. It does not
/// wait behind the helper's serial SMC queue, so a long manual-mode retry can
/// observe the transition and abort before issuing another write.
private final class PowerTransitionInterlock: @unchecked Sendable {
    private let lock = NSLock()
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?

    /// Returns true only for the first activation of a safety window.
    func activate(duration: TimeInterval) -> Bool {
        let window = PowerTransitionSafetyPolicy.normalizedWindow(duration)
        let now = clock.now
        let requestedDeadline = now.advanced(by: .seconds(window))

        lock.lock()
        defer { lock.unlock() }
        let wasActive = deadline.map { $0 > now } ?? false
        if let deadline, deadline > requestedDeadline {
            // Keep the longer active window.
        } else {
            self.deadline = requestedDeadline
        }
        return !wasActive
    }

    func remainingSeconds() -> TimeInterval {
        let now = clock.now
        lock.lock()
        defer { lock.unlock() }
        guard let deadline else { return 0 }
        let components = now.duration(to: deadline).components
        let remaining = Double(components.seconds) + Double(components.attoseconds) / 1e18
        if remaining <= 0 {
            self.deadline = nil
            return 0
        }
        return remaining
    }

    var isActive: Bool {
        PowerTransitionSafetyPolicy.isActive(remainingSeconds: remainingSeconds())
    }
}

private final class FanControlDaemon: NSObject, FanControlXPCProtocol, @unchecked Sendable {
    private static let stoppedFanActivationRetryDelay: TimeInterval = 0.1

    private enum ManualStateResult {
        case applied
        case deferredWhileStopped
        case failed
    }

    private let queue = DispatchQueue(label: "com.teamstat.VentiladorMacOS.helper.smc")
    private let smc = SMCKit()
    private let clock = ContinuousClock()
    private var watchdog: DispatchSourceTimer?
    private var lastHeartbeat: ContinuousClock.Instant?
    private var manualFanIndices: Set<Int> = []
    private var pendingFanTargets: [Int: Double] = [:]
    private var lastDeferredFanAttempted: Int?
    private var automaticRecoveryPending = true
    private var activeConnections = 0
    private var watchdogResetCount = 0
    private var controlGeneration: UInt64 = 0
    private let powerTransitionInterlock = PowerTransitionInterlock()
    private var powerTransitionResetCount = 0
    private var powerTransitionHandoffSucceeded = true
    private var lastAutomaticRecoverySucceeded = false
    private var lastAutomaticRecoveryReason = "daemon-initializing"

    override init() {
        super.init()
        // A daemon restart may occur while the SMC still retains a manual bit.
        // Reset before accepting any XPC request so a helper crash is fail-safe.
        _ = resetAllFansLocked(reason: "daemon-startup")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            self?.checkWatchdogLocked()
        }
        timer.resume()
        watchdog = timer
    }

    func clientConnected() {
        queue.async { [self] in
            activeConnections += 1
            lastHeartbeat = clock.now
        }
    }

    func clientDisconnected() {
        queue.async { [self] in
            activeConnections = max(0, activeConnections - 1)
            if activeConnections == 0 && (!manualFanIndices.isEmpty || automaticRecoveryPending) {
                helperLog.warning("XPC client disconnected; restoring automatic fan control")
                _ = resetAllFansLocked(reason: "client-disconnected")
            }
        }
    }

    func systemWillSleep() {
        queue.sync {
            helperLog.notice("Kernel reported system will sleep; restoring automatic fan control")
            _ = resetAllFansLocked(reason: "kernel-system-will-sleep")
        }
    }

    func systemDidWake() {
        queue.async { [self] in
            helperLog.notice("Kernel reported system did wake; verifying automatic state")
            _ = resetAllFansLocked(reason: "kernel-system-wake-reconcile")
        }
    }

    func ping(withReply reply: @escaping @Sendable (Bool, String) -> Void) {
        queue.async { [self] in
            let connected = smc.open()
            let count = connected ? smc.getFanCount() : 0
            // Ping reports XPC health only. Hardware availability is tracked
            // independently by the unprivileged monitor.
            reply(true, connected ? "\(count) fan(s)" : "SMC unavailable")
        }
    }

    func setFanSpeed(
        _ fanIndex: Int,
        rpm: Double,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    ) {
        let deadline = clock.now.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        queue.async { [self] in
            guard !isPowerTransitionSafetyActiveLocked() else {
                reply(false, "Power transition safety window active")
                return
            }
            guard !automaticRecoveryPending else {
                reply(false, "Automatic recovery is still pending")
                return
            }
            guard validateFanLocked(fanIndex),
                  let minimum = smc.readFanSpeed("F\(fanIndex)Mn"),
                  let maximum = smc.readFanSpeed("F\(fanIndex)Mx"),
                  let safeRPM = FanRPMRangePolicy.clamped(
                      rpm,
                      minimumRPM: minimum,
                      maximumRPM: maximum
                  ) else {
                reply(false, "RPM outside physical range")
                return
            }

            guard manualFanIndices.contains(fanIndex) else {
                reply(false, "Fan is not in a helper-owned manual mode")
                return
            }
            let success = applyFanStateLocked(
                fanIndex: fanIndex,
                manual: true,
                targetRPM: safeRPM,
                hasTarget: true,
                acquisitionDeadline: deadline
            )
            reply(success, success ? "ok" : "SMC rejected target")
        }
    }

    func setFanMode(
        _ fanIndex: Int,
        manual: Bool,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    ) {
        let deadline = clock.now.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        queue.async { [self] in
            guard !manual || !isPowerTransitionSafetyActiveLocked() else {
                reply(false, "Power transition safety window active")
                return
            }
            guard !manual || !automaticRecoveryPending else {
                reply(false, "Automatic recovery is still pending")
                return
            }
            guard validateFanLocked(fanIndex) else {
                reply(false, "Invalid physical fan index")
                return
            }

            let success: Bool
            if manual {
                guard let minimum = smc.readFanSpeed("F\(fanIndex)Mn"),
                      let maximum = smc.readFanSpeed("F\(fanIndex)Mx"),
                      let actual = smc.readFanSpeed("F\(fanIndex)Ac"),
                      let safeTarget = FanRPMRangePolicy.clamped(
                          actual,
                          minimumRPM: minimum,
                          maximumRPM: maximum
                      ) else {
                    reply(false, "Could not establish a safe manual target")
                    return
                }
                success = applyFanStateLocked(
                    fanIndex: fanIndex,
                    manual: true,
                    targetRPM: safeTarget,
                    hasTarget: true,
                    acquisitionDeadline: deadline
                )
            } else {
                success = applyFanStateLocked(
                    fanIndex: fanIndex,
                    manual: false,
                    targetRPM: 0,
                    hasTarget: false,
                    acquisitionDeadline: deadline
                )
            }
            reply(success, success ? "ok" : "SMC rejected mode")
        }
    }

    func applyFanState(
        _ fanIndex: Int,
        manual: Bool,
        targetRPM: Double,
        hasTarget: Bool,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    ) {
        let deadline = clock.now.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        queue.async { [self] in
            guard !manual || !isPowerTransitionSafetyActiveLocked() else {
                reply(false, "Power transition safety window active")
                return
            }
            guard !manual || !automaticRecoveryPending else {
                reply(false, "Automatic recovery is still pending")
                return
            }
            let success = applyFanStateLocked(
                fanIndex: fanIndex,
                manual: manual,
                targetRPM: targetRPM,
                hasTarget: hasTarget,
                acquisitionDeadline: deadline
            )
            reply(success, success ? "ok" : "SMC rejected atomic fan state")
        }
    }

    func resetAllFans(withReply reply: @escaping @Sendable (Bool, String) -> Void) {
        queue.async { [self] in
            let success = resetAllFansLocked(reason: "client-request")
            reply(success, success ? "automatic" : "SMC reset failed")
        }
    }

    func beginPowerTransitionSafetyWindow(
        _ duration: Double,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    ) {
        queue.async { [self] in
            let success = beginPowerTransitionSafetyLocked(
                duration: duration,
                reason: "client-power-source-transition"
            )
            reply(success, success ? "automatic; SMC writes suppressed" : "SMC hand-off failed")
        }
    }

    func powerSourceDidChange(isOnBattery: Bool) {
        let needsHandoff = powerTransitionInterlock.activate(
            duration: PowerTransitionSafetyPolicy.defaultWindow
        )
        queue.async { [self] in
            let success = needsHandoff
                ? performPowerTransitionHandoffLocked(
                    reason: isOnBattery ? "helper-detected-battery" : "helper-detected-ac",
                    window: PowerTransitionSafetyPolicy.defaultWindow
                )
                : powerTransitionHandoffSucceeded
            if !success {
                helperLog.fault("Could not fully return fans to macOS during a power-source transition")
            }
        }
    }

    func heartbeat(
        controlledFanCount: Int,
        withReply reply: @escaping @Sendable (Bool, Data) -> Void
    ) {
        queue.async { [self] in
            guard controlledFanCount >= 0 && controlledFanCount <= SMCKit.maximumFanCount else {
                reply(false, Data())
                return
            }
            lastHeartbeat = clock.now
            let safetyRemaining = powerTransitionSafetyRemainingSecondsLocked()
            let safetyActive = PowerTransitionSafetyPolicy.isActive(
                remainingSeconds: safetyRemaining
            )
            if !safetyActive && controlledFanCount == 0 && !manualFanIndices.isEmpty {
                _ = resetAllFansLocked(reason: "idle-heartbeat")
            }
            let status = FanControlLeaseStatus(
                controlGeneration: controlGeneration,
                manualFanIndices: manualFanIndices.sorted(),
                watchdogResetCount: watchdogResetCount,
                powerTransitionSafetyActive: safetyActive,
                powerTransitionSafetyRemainingSeconds: safetyRemaining,
                automaticRecoveryPending: automaticRecoveryPending
            )
            reply(true, (try? JSONEncoder().encode(status)) ?? Data())
        }
    }

    func diagnostics(withReply reply: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in
            let fanCount = smc.open() ? smc.getFanCount() : 0
            let safetyRemaining = powerTransitionSafetyRemainingSecondsLocked()
            let payload: [String: Any] = [
                "schema": FanControlXPC.helperSchemaVersion,
                "fanCount": fanCount,
                "manualFanCount": manualFanIndices.count,
                "activeConnections": activeConnections,
                "watchdogTimeoutSeconds": FanControlXPC.watchdogTimeout,
                "watchdogResetCount": watchdogResetCount,
                "powerTransitionResetCount": powerTransitionResetCount,
                // The hand-off key records the immediate first attempt. Recovery
                // keys report whether a later watchdog retry actually restored Auto.
                "powerTransitionHandoffSucceeded": powerTransitionHandoffSucceeded,
                "automaticRecoveryPending": automaticRecoveryPending,
                "lastAutomaticRecoverySucceeded": lastAutomaticRecoverySucceeded,
                "lastAutomaticRecoveryReason": lastAutomaticRecoveryReason,
                "powerTransitionSafetyActive": PowerTransitionSafetyPolicy.isActive(
                    remainingSeconds: safetyRemaining
                ),
                "powerTransitionSafetyRemainingSeconds": safetyRemaining,
                "controlGeneration": controlGeneration,
                "manualFanIndices": manualFanIndices.sorted(),
                "pendingFanIndices": pendingFanTargets.keys.sorted(),
                "lastHeartbeatAgeSeconds": FanWatchdogPolicy.diagnosticHeartbeatAge(
                    elapsed: heartbeatAgeSecondsLocked()
                )
            ]
            reply((try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data())
        }
    }

    private func beginPowerTransitionSafetyLocked(
        duration: TimeInterval,
        reason: String
    ) -> Bool {
        let window = PowerTransitionSafetyPolicy.normalizedWindow(duration)
        guard powerTransitionInterlock.activate(duration: window) else {
            return powerTransitionHandoffSucceeded
        }

        return performPowerTransitionHandoffLocked(reason: reason, window: window)
    }

    private func performPowerTransitionHandoffLocked(
        reason: String,
        window: TimeInterval
    ) -> Bool {
        powerTransitionResetCount += 1
        pendingFanTargets.removeAll()
        let resetSucceeded = resetAllFansLocked(reason: reason)
        if !resetSucceeded {
            // Even if a per-fan mode key rejected the reset, stop the global
            // Ftst lease and forget ownership so the helper cannot keep
            // thermalmonitord displaced during a power transition.
            _ = smc.endManualControlSession()
            pendingFanTargets.removeAll()
            automaticRecoveryPending = true
            controlGeneration &+= 1
        }
        powerTransitionHandoffSucceeded = resetSucceeded

        helperLog.notice(
            "Power-transition safety active for \(window)s; reason=\(reason, privacy: .public), handoff=\(resetSucceeded)"
        )
        return resetSucceeded
    }

    private func isPowerTransitionSafetyActiveLocked() -> Bool {
        powerTransitionInterlock.isActive
    }

    private func powerTransitionSafetyRemainingSecondsLocked() -> TimeInterval {
        powerTransitionInterlock.remainingSeconds()
    }

    private func validateFanLocked(_ fanIndex: Int) -> Bool {
        guard SMCKit.isValidFanIndex(fanIndex), smc.open() else { return false }
        let physicalFanCount = smc.getFanCount()
        return (1...SMCKit.maximumFanCount).contains(physicalFanCount) && fanIndex < physicalFanCount
    }

    private func applyFanStateLocked(
        fanIndex: Int,
        manual: Bool,
        targetRPM: Double,
        hasTarget: Bool,
        acquisitionDeadline: ContinuousClock.Instant
    ) -> Bool {
        guard !manual || !isPowerTransitionSafetyActiveLocked() else { return false }
        if manual && FanSystemSafetyPolicy.requiresAutomaticControl(
            thermalState: ProcessInfo.processInfo.thermalState
        ) {
            _ = resetAllFansLocked(reason: "critical-system-thermal-state")
            return false
        }
        guard validateFanLocked(fanIndex) else { return false }

        if !manual {
            let success = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            if success {
                manualFanIndices.remove(fanIndex)
                pendingFanTargets[fanIndex] = nil
                let sessionReleased = releaseManualSessionIfIdleLocked()
                lastHeartbeat = clock.now
                return sessionReleased
            } else {
                manualFanIndices.insert(fanIndex)
                automaticRecoveryPending = true
                helperLog.error("Could not restore automatic mode; fan=\(fanIndex)")
            }
            return success
        }

        guard hasTarget,
              let minimum = smc.readFanSpeed("F\(fanIndex)Mn"),
              let maximum = smc.readFanSpeed("F\(fanIndex)Mx"),
              let safeTarget = FanRPMRangePolicy.clamped(
                  targetRPM,
                  minimumRPM: minimum,
                  maximumRPM: maximum
              ) else {
            return false
        }

        let effectiveDeadline = manualAcquisitionDeadlineLocked(requested: acquisitionDeadline)
        switch activateManualStateLocked(
            fanIndex: fanIndex,
            targetRPM: safeTarget,
            deadline: effectiveDeadline
        ) {
        case .applied:
            pendingFanTargets[fanIndex] = nil
            manualFanIndices.insert(fanIndex)
            lastHeartbeat = clock.now
            return true
        case .deferredWhileStopped:
            // On several M2/M3 firmware revisions a stopped fan cannot be
            // claimed until macOS wakes it for thermal demand. Preserve the
            // requested target and retry from the watchdog, but explicitly
            // leave the hardware in Automatic meanwhile.
            guard smc.enableManualMode(fanIndex: fanIndex, manual: false) else {
                pendingFanTargets[fanIndex] = nil
                manualFanIndices.insert(fanIndex)
                automaticRecoveryPending = true
                helperLog.fault("Could not verify rollback after deferred fan activation; fan=\(fanIndex)")
                _ = resetAllFansLocked(reason: "deferred-fan-rollback-failed")
                return false
            }
            // The rollback has proved this fan belongs to macOS. Retire its
            // ownership before any further driver calls; a late completion
            // must not recreate a pending lease or renew the heartbeat.
            pendingFanTargets[fanIndex] = nil
            manualFanIndices.remove(fanIndex)
            let sessionReleased = releaseManualSessionIfIdleLocked()
            let acquisitionStillSafe = isManualAcquisitionSafeLocked()
            guard clock.now < effectiveDeadline, acquisitionStillSafe else {
                if !acquisitionStillSafe {
                    // Another fan may still be controlled when power or
                    // system thermal safety changes during the rollback.
                    _ = resetAllFansLocked(reason: "safety-changed-during-deferred-rollback")
                }
                return false
            }
            // A failed release has already armed automatic recovery. Keep
            // that state and do not present this acquisition as deferred.
            guard sessionReleased else { return false }
            pendingFanTargets[fanIndex] = safeTarget
            manualFanIndices.insert(fanIndex)
            lastHeartbeat = clock.now
            helperLog.notice(
                "Fan control deferred while hardware is stopped; fan=\(fanIndex) target=\(safeTarget)"
            )
            return true
        case .failed:
            let rollbackSucceeded = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            pendingFanTargets[fanIndex] = nil
            if rollbackSucceeded {
                manualFanIndices.remove(fanIndex)
            } else {
                manualFanIndices.insert(fanIndex)
                automaticRecoveryPending = true
                _ = resetAllFansLocked(reason: "manual-fan-rollback-failed")
            }
            releaseManualSessionIfIdleLocked()
            let observedActual = smc.readFanSpeed("F\(fanIndex)Ac") ?? -1
            let observedTarget = smc.readFanSpeed("F\(fanIndex)Tg") ?? -1
            let observedMode = smc.readFanMode(fanIndex: fanIndex).map(Int.init) ?? -1
            helperLog.error(
                "SMC rejected atomic fan state; fan=\(fanIndex) requested=\(safeTarget) actual=\(observedActual) target=\(observedTarget) mode=\(observedMode) rollback=\(rollbackSucceeded)"
            )
            return false
        }
    }

    private func manualAcquisitionDeadlineLocked(requested: ContinuousClock.Instant) -> ContinuousClock.Instant {
        // A new acquisition must not postpone recovery of fans whose existing
        // lease is about to expire. All fans retried in one pass share this cap.
        FanAcquisitionDeadlinePolicy.boundedDeadline(
            requested: requested,
            lastHeartbeat: manualFanIndices.isEmpty ? nil : lastHeartbeat
        )
    }

    private func isManualAcquisitionSafeLocked() -> Bool {
        !powerTransitionInterlock.isActive &&
            !FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: ProcessInfo.processInfo.thermalState)
    }

    private func activateManualStateLocked(
        fanIndex: Int,
        targetRPM: Double,
        deadline: ContinuousClock.Instant
    ) -> ManualStateResult {
        guard clock.now < deadline, isManualAcquisitionSafeLocked() else { return .failed }
        var result = ManualStateResult.failed
        // thermalmonitord can reclaim F<n>Md immediately whether the rotor is
        // stopped or moving. Mode unlock and every target retry consume the
        // same receipt-time budget, including time spent waiting on this queue.
        let finished = FanControlAcquisition.retry(
            until: deadline,
            interval: Self.stoppedFanActivationRetryDelay,
            shouldContinue: { isManualAcquisitionSafeLocked() },
            operation: {
                result = attemptManualStateLocked(fanIndex: fanIndex, targetRPM: targetRPM, deadline: deadline)
                switch result {
                case .applied, .deferredWhileStopped: return true
                case .failed: return false
                }
            }
        )
        guard clock.now < deadline, isManualAcquisitionSafeLocked(), finished else { return .failed }
        return result
    }

    private func attemptManualStateLocked(
        fanIndex: Int,
        targetRPM: Double,
        deadline: ContinuousClock.Instant
    ) -> ManualStateResult {
        // Mode and target must be treated as one transaction. The read-back
        // detects both firmware rejections and immediate thermalmonitord
        // reclaiming of the fan.
        guard clock.now < deadline,
              !powerTransitionInterlock.isActive,
              !FanSystemSafetyPolicy.requiresAutomaticControl(
                  thermalState: ProcessInfo.processInfo.thermalState
              ),
              smc.enableManualMode(
                fanIndex: fanIndex,
                manual: true,
                deadline: deadline,
                shouldContinue: { [powerTransitionInterlock] in
                    ContinuousClock().now < deadline && !powerTransitionInterlock.isActive &&
                        !FanSystemSafetyPolicy.requiresAutomaticControl(
                            thermalState: ProcessInfo.processInfo.thermalState
                        )
                }
              ),
              clock.now < deadline,
              !powerTransitionInterlock.isActive,
              !FanSystemSafetyPolicy.requiresAutomaticControl(
                  thermalState: ProcessInfo.processInfo.thermalState
              ) else {
            return .failed
        }

        guard smc.setFanSpeed(fanIndex: fanIndex, rpm: targetRPM),
              clock.now < deadline,
              !powerTransitionInterlock.isActive,
              !FanSystemSafetyPolicy.requiresAutomaticControl(
                  thermalState: ProcessInfo.processInfo.thermalState
              ) else {
            _ = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            return .failed
        }

        let observedManual = smc.isFanInVerifiedManualMode(fanIndex: fanIndex)
        let observedTarget = smc.readFanSpeed("F\(fanIndex)Tg")
        let tolerance = max(50, targetRPM * 0.02)
        guard clock.now < deadline, isManualAcquisitionSafeLocked() else { return .failed }
        if observedManual,
           let observedTarget,
           observedTarget.isFinite,
           abs(observedTarget - targetRPM) <= tolerance {
            return .applied
        }

        let actualRPM = smc.readFanSpeed("F\(fanIndex)Ac")
        let isHardwareStopped = actualRPM.map { $0.isFinite && $0 < 100 } ?? false
        if isHardwareStopped && !observedManual {
            return .deferredWhileStopped
        }
        return .failed
    }

    @discardableResult
    private func resetAllFansLocked(reason: String) -> Bool {
        // A reset cancels deferred acquisition even when FNum is temporarily
        // unreadable. Also release the global override independently of fan
        // discovery so a metadata failure cannot keep thermalmonitord yielded.
        pendingFanTargets.removeAll()
        guard smc.open(), let count = smc.readFanCount() else {
            _ = smc.endManualControlSession()
            automaticRecoveryPending = true
            lastAutomaticRecoverySucceeded = false
            lastAutomaticRecoveryReason = reason
            helperLog.fault("Could not verify automatic fan control; reason=\(reason, privacy: .public)")
            return false
        }

        if count == 0 {
            manualFanIndices.removeAll()
            pendingFanTargets.removeAll()
            let diagnosticReleased = smc.endManualControlSession()
            automaticRecoveryPending = !diagnosticReleased
            lastAutomaticRecoverySucceeded = diagnosticReleased
            lastAutomaticRecoveryReason = reason
            // Clear a stale global diagnostic lease even when firmware no
            // longer reports physical fans after sleep or a hot-plug event.
            controlGeneration &+= 1
            helperLog.info("No physical fans reported; diagnostic release=\(diagnosticReleased)")
            return diagnosticReleased
        }

        var failedIndices: Set<Int> = []
        for fanIndex in 0..<count {
            if !smc.enableManualMode(fanIndex: fanIndex, manual: false) {
                failedIndices.insert(fanIndex)
            }
        }
        manualFanIndices = failedIndices
        pendingFanTargets.removeAll()
        lastAutomaticRecoveryReason = reason
        // Ftst is a global diagnostic override, so it must be released even
        // when one fan's mode read-back fails. Keeping it asserted while
        // recovery retries would unnecessarily displace macOS's thermal
        // controller for the other fans.
        let diagnosticReleased = smc.endManualControlSession()
        let recovered = FanAutomaticRecoveryPolicy.isComplete(
            remainingManualFans: failedIndices.count,
            diagnosticOverrideReleased: diagnosticReleased
        )
        automaticRecoveryPending = !recovered
        lastAutomaticRecoverySucceeded = recovered
        controlGeneration &+= 1
        if recovered {
            helperLog.info("Restored automatic fan control; reason=\(reason, privacy: .public)")
        } else {
            helperLog.fault(
                "Automatic fan recovery remains pending; reason=\(reason, privacy: .public), failed=\(failedIndices.sorted())"
            )
        }
        return recovered
    }

    private func checkWatchdogLocked() {
        // Never refresh Ftst, retry a deferred target, or perform any other
        // nonessential SMC write while macOS changes its power source.
        guard !isPowerTransitionSafetyActiveLocked() else { return }

        if FanSystemSafetyPolicy.requiresAutomaticControl(
            thermalState: ProcessInfo.processInfo.thermalState
        ) {
            if !manualFanIndices.isEmpty || automaticRecoveryPending {
                _ = resetAllFansLocked(reason: "critical-system-thermal-state")
            }
            return
        }

        if automaticRecoveryPending {
            helperLog.warning("Retrying pending automatic fan recovery")
            _ = resetAllFansLocked(reason: "automatic-recovery-retry")
            return
        }

        let age = heartbeatAgeSecondsLocked()
        guard FanWatchdogPolicy.shouldRestoreAutomatic(
            manualFanCount: manualFanIndices.count,
            elapsed: age
        ) else {
            if !manualFanIndices.isEmpty {
                let retryBudgetRemaining = retryDeferredFanTargetsLocked()
                guard !automaticRecoveryPending else { return }
                guard !isPowerTransitionSafetyActiveLocked() else { return }
                if !retryBudgetRemaining || FanSystemSafetyPolicy.requiresAutomaticControl(
                    thermalState: ProcessInfo.processInfo.thermalState
                ) {
                    _ = resetAllFansLocked(reason: "deferred-acquisition-budget-or-safety-exhausted")
                    return
                }
                if FanWatchdogPolicy.shouldRestoreAutomatic(
                    manualFanCount: manualFanIndices.count,
                    elapsed: heartbeatAgeSecondsLocked()
                ) {
                    watchdogResetCount += 1
                    _ = resetAllFansLocked(reason: "watchdog-expired-during-acquisition")
                    return
                }
                // Keep Apple Silicon thermalmonitord at bay while we own fans
                // that have already transitioned to manual mode.
                if FanManualSessionPolicy.shouldMaintainOverride(
                    controlledFanIndices: manualFanIndices,
                    pendingFanIndices: Set(pendingFanTargets.keys)
                ) {
                    _ = smc.maintainManualControlSession()
                } else {
                    releaseManualSessionIfIdleLocked()
                }
            }
            return
        }

        watchdogResetCount += 1
        helperLog.fault("Watchdog expired after \(age)s; restoring automatic fan control")
        _ = resetAllFansLocked(reason: "watchdog-timeout")
    }

    private func retryDeferredFanTargetsLocked() -> Bool {
        guard !pendingFanTargets.isEmpty else { return true }
        let deadline = manualAcquisitionDeadlineLocked(
            requested: clock.now.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        )
        let pendingTargets = pendingFanTargets
        let indices = pendingTargets.keys.sorted()
        // A slow or unsupported fan must not consume every later retry pass.
        let ordered = lastDeferredFanAttempted.map { previous in
            indices.filter { $0 > previous } + indices.filter { $0 <= previous }
        } ?? indices
        for fanIndex in ordered {
            guard clock.now < deadline, let targetRPM = pendingTargets[fanIndex] else { return false }
            lastDeferredFanAttempted = fanIndex
            switch attemptManualStateLocked(fanIndex: fanIndex, targetRPM: targetRPM, deadline: deadline) {
            case .applied:
                pendingFanTargets[fanIndex] = nil
                helperLog.notice(
                    "Deferred fan control activated; fan=\(fanIndex) target=\(targetRPM)"
                )
            case .deferredWhileStopped, .failed:
                // Keep the request pending and the hardware safe. A later
                // heartbeat/watchdog pass may recover a transient SMC race.
                guard smc.enableManualMode(fanIndex: fanIndex, manual: false) else {
                    // An unverified rollback must never flow into the override
                    // refresh below. Cancel all acquisition and recover Auto.
                    _ = resetAllFansLocked(reason: "deferred-fan-rollback-failed")
                    return false
                }
            }
        }
        return clock.now < deadline
    }

    @discardableResult
    private func releaseManualSessionIfIdleLocked() -> Bool {
        guard !FanManualSessionPolicy.shouldMaintainOverride(
            controlledFanIndices: manualFanIndices,
            pendingFanIndices: Set(pendingFanTargets.keys)
        ) else { return true }
        let released = smc.endManualControlSession()
        if !released {
            automaticRecoveryPending = true
            lastAutomaticRecoverySucceeded = false
            lastAutomaticRecoveryReason = "diagnostic-override-release"
            controlGeneration &+= 1
        }
        return released
    }

    private func heartbeatAgeSecondsLocked() -> TimeInterval {
        guard let lastHeartbeat else { return .infinity }
        let components = lastHeartbeat.duration(to: clock.now).components
        return max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
    }
}

private enum HelperPowerSourceReader {
    static func isOnBattery() -> Bool? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return nil
        }
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] ?? []

        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any],
                info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                let state = info[kIOPSPowerSourceStateKey] as? String else {
                continue
            }
            return state == kIOPSBatteryPowerValue
        }
        return nil
    }
}

private final class HelperPowerNotificationContext: @unchecked Sendable {
    weak var owner: PowerTransitionMonitor?

    init(owner: PowerTransitionMonitor) {
        self.owner = owner
    }
}

/// Runs inside the privileged process so the fail-safe still works when the
/// SwiftUI process is overloaded by a game or WindowServer is unhealthy.
private final class PowerTransitionMonitor: @unchecked Sendable {
    private weak var daemon: FanControlDaemon?
    private var lastKnownIsOnBattery: Bool?
    private var runLoopSource: CFRunLoopSource?
    private var callbackContext: Unmanaged<HelperPowerNotificationContext>?

    init(daemon: FanControlDaemon) {
        self.daemon = daemon
        self.lastKnownIsOnBattery = HelperPowerSourceReader.isOnBattery()
    }

    func start() {
        guard runLoopSource == nil else { return }
        let retainedContext = Unmanaged.passRetained(HelperPowerNotificationContext(owner: self))
        callbackContext = retainedContext

        guard let sourceRef = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<HelperPowerNotificationContext>
                .fromOpaque(context)
                .takeUnretainedValue()
            box.owner?.refreshPowerState()
        }, retainedContext.toOpaque()) else {
            retainedContext.release()
            callbackContext = nil
            helperLog.error("Could not register the helper power-source fail-safe observer")
            return
        }

        let source = sourceRef.takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        runLoopSource = source
    }

    private func refreshPowerState() {
        guard let current = HelperPowerSourceReader.isOnBattery() else { return }
        defer { lastKnownIsOnBattery = current }
        guard let previous = lastKnownIsOnBattery,
              previous != current else { return }
        daemon?.powerSourceDidChange(isOnBattery: current)
    }
}

private final class ListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let daemon: FanControlDaemon

    init(daemon: FanControlDaemon) {
        self.daemon = daemon
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection connection: NSXPCConnection
    ) -> Bool {
        guard XPCClientValidator.isAuthorized(connection) else {
            helperLog.error("Rejected XPC client with invalid code signature")
            return false
        }

        connection.exportedInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
        connection.exportedObject = daemon
        let endGate = ConnectionEndGate { [weak daemon] in daemon?.clientDisconnected() }
        connection.invalidationHandler = { endGate.finish() }
        connection.interruptionHandler = { endGate.finish() }
        daemon.clientConnected()
        connection.resume()
        return true
    }
}

private final class ConnectionEndGate: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?

    init(action: @escaping @Sendable () -> Void) {
        self.action = action
    }

    func finish() {
        lock.lock()
        let pending = action
        action = nil
        lock.unlock()
        pending?()
    }
}

private final class SystemSleepMonitor: @unchecked Sendable {
    nonisolated(unsafe) private static weak var sharedDaemon: FanControlDaemon?

    static func start(daemon: FanControlDaemon) {
        sharedDaemon = daemon
        let ok = register_system_sleep_callback { isSleep in
            if isSleep != 0 {
                SystemSleepMonitor.sharedDaemon?.systemWillSleep()
            } else {
                SystemSleepMonitor.sharedDaemon?.systemDidWake()
            }
        }
        if ok {
            helperLog.info("Registered kernel sleep/wake notification listener")
        } else {
            helperLog.error("Could not register kernel sleep/wake notification listener")
        }
    }
}

guard geteuid() == 0 else {
    helperLog.fault("Refusing to run privileged daemon without root effective UID")
    exit(77)
}

private let daemon = FanControlDaemon()
private let powerTransitionMonitor = PowerTransitionMonitor(daemon: daemon)
private let delegate = ListenerDelegate(daemon: daemon)
private let listener = NSXPCListener(machServiceName: FanControlXPC.machServiceName)
listener.delegate = delegate
listener.resume()
powerTransitionMonitor.start()
SystemSleepMonitor.start(daemon: daemon)
RunLoop.current.run()
