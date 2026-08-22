import Foundation
import IOKit.ps
import Security
import SystemConfiguration
import Darwin
import OSLog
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
        let attributes = [
            kSecGuestAttributePid as String: NSNumber(value: connection.processIdentifier)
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
    private static let stoppedFanActivationTimeout: TimeInterval = 3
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
                  minimum.isFinite,
                  maximum.isFinite,
                  rpm.isFinite else {
                reply(false, "RPM outside physical range")
                return
            }

            let safeRPM = min(max(rpm, minimum), maximum)

            guard manualFanIndices.contains(fanIndex) else {
                reply(false, "Fan is not in a helper-owned manual mode")
                return
            }
            let success = applyFanStateLocked(
                fanIndex: fanIndex,
                manual: true,
                targetRPM: safeRPM,
                hasTarget: true
            )
            reply(success, success ? "ok" : "SMC rejected target")
        }
    }

    func setFanMode(
        _ fanIndex: Int,
        manual: Bool,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    ) {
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
                      minimum.isFinite,
                      maximum.isFinite,
                      actual.isFinite else {
                    reply(false, "Could not establish a safe manual target")
                    return
                }
                success = applyFanStateLocked(
                    fanIndex: fanIndex,
                    manual: true,
                    targetRPM: min(max(actual, minimum), maximum),
                    hasTarget: true
                )
            } else {
                success = applyFanStateLocked(
                    fanIndex: fanIndex,
                    manual: false,
                    targetRPM: 0,
                    hasTarget: false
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
                hasTarget: hasTarget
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
                powerTransitionSafetyRemainingSeconds: safetyRemaining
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
                "lastHeartbeatAgeSeconds": heartbeatAgeSecondsLocked()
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
        hasTarget: Bool
    ) -> Bool {
        guard !manual || !isPowerTransitionSafetyActiveLocked() else { return false }
        guard validateFanLocked(fanIndex) else { return false }

        if !manual {
            let success = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            if success {
                manualFanIndices.remove(fanIndex)
                pendingFanTargets[fanIndex] = nil
                releaseManualSessionIfIdleLocked()
                lastHeartbeat = clock.now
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
              minimum.isFinite,
              maximum.isFinite,
              targetRPM.isFinite else {
            return false
        }

        let safeTarget = min(max(targetRPM, minimum), maximum)

        switch activateManualStateLocked(fanIndex: fanIndex, targetRPM: safeTarget) {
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
                return false
            }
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

    private func activateManualStateLocked(fanIndex: Int, targetRPM: Double) -> ManualStateResult {
        let initiallyStopped = smc.readFanSpeed("F\(fanIndex)Ac")
            .map { $0.isFinite && $0 < 100 } ?? false
        var result = attemptManualStateLocked(fanIndex: fanIndex, targetRPM: targetRPM)
        if case .applied = result {
            return .applied
        }
        guard !powerTransitionInterlock.isActive else { return .failed }

        // thermalmonitord can reclaim F<n>Md immediately whether the rotor is
        // stopped or already moving. Keep the safe, clamped target alive
        // briefly and retry the complete mode+target transaction in both cases.
        let deadline = clock.now.advanced(by: .seconds(Self.stoppedFanActivationTimeout))
        while clock.now < deadline {
            guard !powerTransitionInterlock.isActive else { return .failed }
            Thread.sleep(forTimeInterval: Self.stoppedFanActivationRetryDelay)
            result = attemptManualStateLocked(fanIndex: fanIndex, targetRPM: targetRPM)
            if case .applied = result {
                return .applied
            }
        }
        return initiallyStopped ? .deferredWhileStopped : result
    }

    private func attemptManualStateLocked(fanIndex: Int, targetRPM: Double) -> ManualStateResult {
        // Mode and target must be treated as one transaction. The read-back
        // detects both firmware rejections and immediate thermalmonitord
        // reclaiming of the fan.
        guard !powerTransitionInterlock.isActive,
              smc.enableManualMode(
                fanIndex: fanIndex,
                manual: true,
                shouldContinue: { [powerTransitionInterlock] in
                    !powerTransitionInterlock.isActive
                }
              ),
              !powerTransitionInterlock.isActive else {
            return .failed
        }

        guard smc.setFanSpeed(fanIndex: fanIndex, rpm: targetRPM),
              !powerTransitionInterlock.isActive else {
            _ = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            return .failed
        }

        let observedMode = smc.readFanMode(fanIndex: fanIndex)
        let observedTarget = smc.readFanSpeed("F\(fanIndex)Tg")
        let tolerance = max(50, targetRPM * 0.02)
        if observedMode == 1,
           let observedTarget,
           observedTarget.isFinite,
           abs(observedTarget - targetRPM) <= tolerance {
            return .applied
        }

        let actualRPM = smc.readFanSpeed("F\(fanIndex)Ac")
        let isHardwareStopped = actualRPM.map { $0.isFinite && $0 < 100 } ?? false
        if isHardwareStopped && observedMode != 1 {
            return .deferredWhileStopped
        }
        return .failed
    }

    @discardableResult
    private func resetAllFansLocked(reason: String) -> Bool {
        guard smc.open(), let count = smc.readFanCount() else {
            automaticRecoveryPending = true
            lastAutomaticRecoverySucceeded = false
            lastAutomaticRecoveryReason = reason
            helperLog.fault("Could not verify automatic fan control; reason=\(reason, privacy: .public)")
            return false
        }

        if count == 0 {
            manualFanIndices.removeAll()
            pendingFanTargets.removeAll()
            automaticRecoveryPending = false
            lastAutomaticRecoverySucceeded = true
            lastAutomaticRecoveryReason = reason
            controlGeneration &+= 1
            helperLog.info("No physical fans reported; automatic control is trivially safe")
            return true
        }

        var failedIndices: Set<Int> = []
        for fanIndex in 0..<count {
            if !smc.enableManualMode(fanIndex: fanIndex, manual: false) {
                failedIndices.insert(fanIndex)
            }
        }
        manualFanIndices = failedIndices
        pendingFanTargets.removeAll()
        automaticRecoveryPending = !failedIndices.isEmpty
        lastAutomaticRecoverySucceeded = failedIndices.isEmpty
        lastAutomaticRecoveryReason = reason
        if failedIndices.isEmpty {
            _ = smc.endManualControlSession()
        }
        controlGeneration &+= 1
        if failedIndices.isEmpty {
            helperLog.info("Restored automatic fan control; reason=\(reason, privacy: .public)")
        } else {
            helperLog.fault(
                "Automatic fan recovery remains pending; reason=\(reason, privacy: .public), failed=\(failedIndices.sorted())"
            )
        }
        return failedIndices.isEmpty
    }

    private func checkWatchdogLocked() {
        // Never refresh Ftst, retry a deferred target, or perform any other
        // nonessential SMC write while macOS changes its power source.
        guard !isPowerTransitionSafetyActiveLocked() else { return }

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
                retryDeferredFanTargetsLocked()
                // Keep Apple Silicon thermalmonitord at bay while we own fans
                // that have already transitioned to manual mode.
                _ = smc.maintainManualControlSession()
            }
            return
        }

        watchdogResetCount += 1
        helperLog.fault("Watchdog expired after \(age)s; restoring automatic fan control")
        _ = resetAllFansLocked(reason: "watchdog-timeout")
    }

    private func retryDeferredFanTargetsLocked() {
        guard !pendingFanTargets.isEmpty else { return }
        let pendingTargets = pendingFanTargets
        for (fanIndex, targetRPM) in pendingTargets {
            switch attemptManualStateLocked(fanIndex: fanIndex, targetRPM: targetRPM) {
            case .applied:
                pendingFanTargets[fanIndex] = nil
                helperLog.notice(
                    "Deferred fan control activated; fan=\(fanIndex) target=\(targetRPM)"
                )
            case .deferredWhileStopped:
                _ = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            case .failed:
                // Keep the request pending and the hardware safe. A later
                // heartbeat/watchdog pass may recover a transient SMC race.
                _ = smc.enableManualMode(fanIndex: fanIndex, manual: false)
            }
        }
    }

    private func releaseManualSessionIfIdleLocked() {
        guard manualFanIndices.isEmpty else { return }
        _ = smc.endManualControlSession()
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
RunLoop.current.run()
