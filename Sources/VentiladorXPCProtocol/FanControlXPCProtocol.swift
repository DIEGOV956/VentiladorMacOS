import Foundation

public enum FanSystemSafetyPolicy {
    public static func requiresAutomaticControl(thermalState: ProcessInfo.ThermalState) -> Bool {
        switch thermalState {
        case .nominal, .fair, .serious: false
        case .critical: true
        @unknown default: true
        }
    }
}

public enum FanAutomaticRecoveryPolicy {
    public static func isComplete(remainingManualFans: Int, diagnosticOverrideReleased: Bool) -> Bool {
        remainingManualFans == 0 && diagnosticOverrideReleased
    }
}

/// Deferred fans are tracked for lease recovery, but still belong to macOS.
/// Their pending requests alone must never keep the diagnostic override alive.
public enum FanManualSessionPolicy {
    public static func shouldMaintainOverride(
        controlledFanIndices: Set<Int>,
        pendingFanIndices: Set<Int>
    ) -> Bool {
        !controlledFanIndices.subtracting(pendingFanIndices).isEmpty
    }
}

public enum FanControlXPC {
    public static let machServiceName = "com.teamstat.VentiladorMacOS.helper"
    public static let daemonPlistName = "com.teamstat.VentiladorMacOS.helper.plist"
    public static let mainAppIdentifier = "com.teamstat.VentiladorMacOS"
    public static let helperIdentifier = "com.teamstat.VentiladorMacOS.helper"
    public static let mainExecutableName = "VentiladorMacOS"
    public static let watchdogTimeout: TimeInterval = 12
    public static let controlOperationTimeout: TimeInterval = 12
    /// Includes time waiting on the helper queue. Reserve the rest of the XPC
    /// timeout for rollback; synchronous driver calls remain non-preemptable.
    public static let manualAcquisitionTimeout: TimeInterval = 8
    public static let helperSchemaVersion = 14
}

public enum FanAcquisitionDeadlinePolicy {
    /// Reserve rollback time within both the request and the existing lease.
    /// An older lease cannot gain time merely because another fan is pending.
    public static func boundedDeadline(
        requested: ContinuousClock.Instant,
        lastHeartbeat: ContinuousClock.Instant?
    ) -> ContinuousClock.Instant {
        guard let lastHeartbeat else { return requested }
        return min(requested, lastHeartbeat.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout)))
    }
}

/// Shared fail-safe policy for AC/battery transitions. Both the GUI and the
/// privileged helper use the same bounded window so neither side can resume
/// SMC traffic while macOS is still reconfiguring its power and graphics
/// state.
public enum PowerTransitionSafetyPolicy {
    public static let defaultWindow: TimeInterval = 5
    public static let minimumWindow: TimeInterval = 3
    public static let maximumWindow: TimeInterval = 15

    public static func normalizedWindow(_ requested: TimeInterval) -> TimeInterval {
        guard requested.isFinite else { return defaultWindow }
        return min(max(requested, minimumWindow), maximumWindow)
    }

    public static func isActive(remainingSeconds: TimeInterval) -> Bool {
        remainingSeconds.isFinite && remainingSeconds > 0
    }
}

/// Validates a physical fan range before any privileged write. A malformed
/// SMC response must fail closed instead of being turned into an inverted
/// clamp or an unsafe target.
public enum FanRPMRangePolicy {
    public static func isValid(minimumRPM: Double, maximumRPM: Double) -> Bool {
        minimumRPM.isFinite && maximumRPM.isFinite &&
        minimumRPM >= 0 && maximumRPM > minimumRPM
    }

    public static func clamped(
        _ requestedRPM: Double,
        minimumRPM: Double,
        maximumRPM: Double
    ) -> Double? {
        guard requestedRPM.isFinite,
              isValid(minimumRPM: minimumRPM, maximumRPM: maximumRPM) else {
            return nil
        }
        return min(max(requestedRPM, minimumRPM), maximumRPM)
    }
}

/// Resolves the main executable only when the privileged helper is actually
/// embedded in the app-bundle layout accepted by ServiceManagement. New
/// releases place the helper beside the main executable in `Contents/MacOS`,
/// while the older `Contents/Library/HelperTools` location remains accepted
/// so an already-installed daemon can fail safely during migration.
public enum FanControlBundleLayout {
    public static func mainExecutableURL(forHelperExecutable helperURL: URL) -> URL? {
        let helper = helperURL.resolvingSymlinksInPath().standardizedFileURL
        guard helper.lastPathComponent == FanControlXPC.helperIdentifier else { return nil }

        let helperDirectory = helper.deletingLastPathComponent()
        let contents: URL
        switch helperDirectory.lastPathComponent {
        case "MacOS":
            contents = helperDirectory.deletingLastPathComponent()
        case "HelperTools":
            let library = helperDirectory.deletingLastPathComponent()
            guard library.lastPathComponent == "Library" else { return nil }
            contents = library.deletingLastPathComponent()
        default:
            return nil
        }
        guard contents.lastPathComponent == "Contents" else { return nil }
        let app = contents.deletingLastPathComponent()
        guard app.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }

        return contents
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(FanControlXPC.mainExecutableName, isDirectory: false)
            .standardizedFileURL
    }
}

/// Fail-closed identity policy shared with tests. Ad-hoc community builds have
/// no Team ID, so their privileged boundary also binds the exact executable
/// path and CDHash instead of trusting the bundle identifier alone.
public enum FanControlClientIdentityPolicy {
    public static func isAuthorized(
        clientIdentifier: String,
        clientTeamIdentifier: String?,
        clientPath: String,
        clientCDHash: Data,
        clientUserIdentifier: UInt32,
        expectedIdentifier: String,
        expectedTeamIdentifier: String?,
        expectedPath: String,
        expectedCDHash: Data,
        expectedUserIdentifier: UInt32
    ) -> Bool {
        guard clientUserIdentifier != 0,
              clientUserIdentifier == expectedUserIdentifier,
              !clientIdentifier.isEmpty,
              clientIdentifier == expectedIdentifier,
              clientTeamIdentifier == expectedTeamIdentifier,
              !clientPath.isEmpty,
              clientPath == expectedPath,
              !clientCDHash.isEmpty,
              clientCDHash == expectedCDHash else {
            return false
        }
        return true
    }
}

public enum FanWatchdogPolicy {
    /// Missing or invalid heartbeat ages remain fail-safe in the watchdog,
    /// but must use JSON null in diagnostics: JSON has no infinity/NaN.
    public static func diagnosticHeartbeatAge(elapsed: TimeInterval) -> Any {
        guard elapsed.isFinite, elapsed >= 0 else { return NSNull() }
        return elapsed
    }

    public static func shouldRestoreAutomatic(
        manualFanCount: Int,
        elapsed: TimeInterval,
        timeout: TimeInterval = FanControlXPC.watchdogTimeout
    ) -> Bool {
        guard manualFanCount > 0 else { return false }
        guard elapsed.isFinite,
              elapsed >= 0,
              timeout.isFinite,
              timeout > 0 else { return true }
        return elapsed >= timeout
    }

    public static func shouldRestoreAutomatic(
        manualFanCount: Int,
        lastHeartbeat: Date,
        now: Date = Date(),
        timeout: TimeInterval = FanControlXPC.watchdogTimeout
    ) -> Bool {
        shouldRestoreAutomatic(
            manualFanCount: manualFanCount,
            elapsed: now.timeIntervalSince(lastHeartbeat),
            timeout: timeout
        )
    }
}

/// State returned with every lease renewal. The GUI uses it to detect that the
/// watchdog or launchd restarted the helper and to reconcile its desired mode
/// with the mode the privileged process actually owns.
public struct FanControlLeaseStatus: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let controlGeneration: UInt64
    public let manualFanIndices: [Int]
    public let watchdogResetCount: Int
    public let powerTransitionSafetyActive: Bool
    public let powerTransitionSafetyRemainingSeconds: TimeInterval
    public let automaticRecoveryPending: Bool

    public init(
        schemaVersion: Int = 1,
        controlGeneration: UInt64,
        manualFanIndices: [Int],
        watchdogResetCount: Int,
        powerTransitionSafetyActive: Bool = false,
        powerTransitionSafetyRemainingSeconds: TimeInterval = 0,
        automaticRecoveryPending: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.controlGeneration = controlGeneration
        self.manualFanIndices = manualFanIndices
        self.watchdogResetCount = watchdogResetCount
        self.powerTransitionSafetyActive = powerTransitionSafetyActive
        self.powerTransitionSafetyRemainingSeconds = powerTransitionSafetyRemainingSeconds
        self.automaticRecoveryPending = automaticRecoveryPending
    }
}

@objc public protocol FanControlXPCProtocol {
    func ping(withReply reply: @escaping @Sendable (Bool, String) -> Void)
    func setFanSpeed(
        _ fanIndex: Int,
        rpm: Double,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    )
    func setFanMode(
        _ fanIndex: Int,
        manual: Bool,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    )
    /// Applies a target and mode as one privileged transaction. For manual
    /// mode the mode is enabled first, the target is written second, and any
    /// failure rolls the fan back to automatic control.
    func applyFanState(
        _ fanIndex: Int,
        manual: Bool,
        targetRPM: Double,
        hasTarget: Bool,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    )
    func resetAllFans(withReply reply: @escaping @Sendable (Bool, String) -> Void)
    /// Immediately returns all fans to macOS and blocks nonessential SMC
    /// writes for a bounded window while the power source is changing.
    func beginPowerTransitionSafetyWindow(
        _ duration: Double,
        withReply reply: @escaping @Sendable (Bool, String) -> Void
    )
    func heartbeat(
        controlledFanCount: Int,
        withReply reply: @escaping @Sendable (Bool, Data) -> Void
    )
    func diagnostics(withReply reply: @escaping @Sendable (Data) -> Void)
}
