// SystemStatusServices.swift
// Consolidated system status monitoring services, hardware compatibility reports, loggers, and system utility managers.

import Foundation
import IOKit.ps
import AppKit
import Combine
import OSLog
import ServiceManagement
import Darwin

// MARK: - App Logger

enum AppLogger {
    private static let subsystem = "com.teamstat.VentiladorMacOS"

    static let monitor = Logger(subsystem: subsystem, category: "monitor")
    static let smc = Logger(subsystem: subsystem, category: "smc")
    static let helper = Logger(subsystem: subsystem, category: "privileged-helper")
    static let learning = Logger(subsystem: subsystem, category: "learning")
    static let monitorSignposter = OSSignposter(logger: monitor)
    static let smcSignposter = OSSignposter(logger: smc)
}

// MARK: - Single Flight Gate & Control Retry Policy

struct SingleFlightGate: Sendable {
    private(set) var isActive = false

    mutating func begin() -> Bool {
        guard !isActive else { return false }
        isActive = true
        return true
    }

    mutating func end() {
        isActive = false
    }
}

enum ControlRetryPolicy {
    static let delays: [TimeInterval] = [0.5, 1, 2, 5, 10, 30]

    static func delay(afterConsecutiveFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return delays[min(failures - 1, delays.count - 1)]
    }

    static func shouldShowRestrictedState(afterConsecutiveFailures failures: Int) -> Bool {
        failures >= 3
    }
}

enum TelemetryPublicationPolicy {
    static let fanRPMDelta = 15.0
    static let temperatureDelta = 0.2

    static func shouldPublishFanRPM(previous: Double, next: Double, maximumRPM: Double? = nil) -> Bool {
        guard next.isFinite, next >= 0 else { return false }
        // A known hardware ceiling also bounds telemetry. Allow the same
        // tachometer tolerance as diagnostics, without hiding readings on
        // machines that cannot report their fan's control range.
        if let maximumRPM, maximumRPM.isFinite, maximumRPM > 0,
           FanDiagnosticPolicy.validatedRPM(next, maximumRPM: maximumRPM) == nil {
            return false
        }
        guard previous.isFinite, previous >= 0 else { return true }

        let stoppedStateChanged = (previous < 1) != (next < 1)
        return stoppedStateChanged || abs(next - previous) >= fanRPMDelta
    }

    static func shouldPublishTemperature(previous: Double, next: Double) -> Bool {
        guard next.isFinite, (5.0..<115.0).contains(next) else { return false }
        guard previous.isFinite, (5.0..<115.0).contains(previous) else { return true }
        return abs(next - previous) >= temperatureDelta
    }
}

struct ProcessCPUCounterSample: Sendable {
    let totalTicks: UInt64
    let sampledAtNanoseconds: UInt64
    let startSeconds: UInt64
    let startMicroseconds: UInt64

    var lifetimeKey: String { "\(startSeconds):\(startMicroseconds)" }
}

enum ProcessCPUUsagePolicy {
    static let visibleContributorThreshold = 0.05
    static let watchedAppThreshold = 0.10
    static let generalAppThreshold = 0.35
    static let watchedAppReleaseThreshold = 0.07
    static let generalAppReleaseThreshold = 0.25
    static let smoothingFactor = 0.5
    static let nanosecondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else {
            return 1
        }
        return Double(info.numer) / Double(info.denom)
    }()

    static func fraction(
        previousTicks: UInt64,
        currentTicks: UInt64,
        elapsed: TimeInterval,
        nanosecondsPerTick: Double = ProcessCPUUsagePolicy.nanosecondsPerTick
    ) -> Double {
        guard elapsed.isFinite,
              elapsed > 0,
              nanosecondsPerTick.isFinite,
              nanosecondsPerTick > 0,
              currentTicks >= previousTicks else {
            return 0
        }
        let elapsedNanoseconds = Double(currentTicks - previousTicks) * nanosecondsPerTick
        let fraction = elapsedNanoseconds / 1_000_000_000 / elapsed
        return fraction.isFinite && fraction >= 0 ? fraction : 0
    }

    static func fraction(
        previous: ProcessCPUCounterSample?,
        current: ProcessCPUCounterSample,
        nanosecondsPerTick: Double = ProcessCPUUsagePolicy.nanosecondsPerTick
    ) -> Double {
        guard let previous,
              previous.startSeconds == current.startSeconds,
              previous.startMicroseconds == current.startMicroseconds,
              current.sampledAtNanoseconds > previous.sampledAtNanoseconds else { return 0 }
        return fraction(
            previousTicks: previous.totalTicks,
            currentTicks: current.totalTicks,
            elapsed: Double(current.sampledAtNanoseconds - previous.sampledAtNanoseconds) / 1_000_000_000,
            nanosecondsPerTick: nanosecondsPerTick
        )
    }

    static func smoothed(previous: Double?, measurement: Double) -> Double {
        guard measurement.isFinite, measurement >= 0 else {
            return previous ?? 0
        }
        guard let previous, previous.isFinite, previous >= 0 else {
            return measurement
        }
        return previous + smoothingFactor * (measurement - previous)
    }

    static func isHeavy(
        cpuFraction: Double,
        isWatchedApp: Bool,
        wasHeavy: Bool = false
    ) -> Bool {
        guard cpuFraction.isFinite, cpuFraction >= 0 else { return false }
        let threshold: Double
        if wasHeavy {
            threshold = isWatchedApp
                ? watchedAppReleaseThreshold
                : generalAppReleaseThreshold
        } else {
            threshold = isWatchedApp
                ? watchedAppThreshold
                : generalAppThreshold
        }
        return cpuFraction >= threshold
    }
}

enum ProcessTreeInspectionPolicy {
    static let activeRootThreshold = 0.015

    /// Storefronts and translation-library managers can be busy downloading,
    /// browsing or updating without a game running. Keep them visible as load
    /// contributors, but never treat their identity as evidence of a game or
    /// replay their old gaming profile as a predictive cooling floor.
    static func isGamingLauncher(bundleID: String?, localizedName: String?) -> Bool {
        let id = bundleID?.lowercased() ?? ""
        let name = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let identifiers: Set<String> = [
            "com.valvesoftware.steam", "com.epicgames.epicgameslauncher",
            "com.codeweavers.crossover", "com.isaacmarovitz.whisky", "com.portingkit.portingkit"
        ]
        let names: Set<String> = [
            "steam", "steam.exe", "steamwebhelper.exe", "epic games launcher", "epicgameslauncher.exe",
            "crossover", "whisky", "porting kit", "wine", "wineserver", "wine.exe", "wine64.exe",
            "wine-preloader.exe", "wine64-preloader.exe", "winewrapper.exe", "winedevice.exe", "wineboot.exe"
        ]
        return identifiers.contains(id) || names.contains(name) ||
            id.hasPrefix("com.valvesoftware.steam.helper") || name.hasPrefix("steam helper")
    }

    static func hasGamingWorkloadEvidence(bundleID: String?, localizedName: String?) -> Bool {
        !isGamingLauncher(bundleID: bundleID, localizedName: localizedName) &&
            isGamingOrEmulator(bundleID: bundleID, localizedName: localizedName)
    }

    static func permitsDemandingContribution(bundleID: String?, localizedName: String?, cpuFraction: Double) -> Bool {
        guard cpuFraction.isFinite, cpuFraction >= 0 else { return false }
        return !isGamingLauncher(bundleID: bundleID, localizedName: localizedName) || cpuFraction >= 0.35
    }

    static func isTranslationLayer(bundleID: String?, localizedName: String?) -> Bool {
        let identity = [bundleID, localizedName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return identity.contains("crossover") ||
            identity.contains("wineloader") ||
            identity.contains("whisky") ||
            identity.contains("wine") ||
            identity.contains("portingkit") ||
            identity.contains("porting kit")
    }

    static func isGamingOrEmulator(bundleID: String?, localizedName: String?) -> Bool {
        let identity = [bundleID, localizedName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return isTranslationLayer(bundleID: bundleID, localizedName: localizedName) ||
            isLikelyTranslatedGameExecutable(localizedName) ||
            identity.contains("steam") ||
            identity.contains("epicgames") ||
            identity.contains("epic games") ||
            identity.contains("retroarch") ||
            identity.contains("ppsspp") ||
            identity.contains("rpcs3") ||
            identity.contains("pcsx2") ||
            identity.contains("dolphin") ||
            identity.contains("ryujinx") ||
            identity.contains("unity") ||
            identity.contains("unreal") ||
            identity.contains("halocampaign") ||
            identity.contains("game")
    }

    /// Wine/CrossOver often reparents Windows processes to launchd instead of
    /// keeping them under the visible CrossOver app. Their executable path is
    /// still available locally through libproc. Ignore Wine infrastructure and
    /// classify the remaining active Windows executable as game evidence.
    static func isLikelyTranslatedGameExecutable(_ localizedName: String?) -> Bool {
        guard let localizedName else { return false }
        let name = localizedName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard name.hasSuffix(".exe") else { return false }
        let infrastructure: Set<String> = [
            "wine.exe", "wine64.exe", "wine-preloader.exe", "winewrapper.exe",
            "wineserver", "winedevice.exe", "wineboot.exe", "services.exe",
            "explorer.exe", "conhost.exe", "plugplay.exe", "rpcss.exe",
            "svchost.exe", "start.exe", "cmd.exe", "reg.exe", "msiexec.exe",
            "steam.exe", "steamwebhelper.exe", "crashpad_handler.exe"
        ]
        return !infrastructure.contains(name)
    }

    static func isShaderCompilerOrRenderWorker(bundleID: String?, localizedName: String?) -> Bool {
        let identity = [bundleID, localizedName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return identity.contains("mtlcompiler") ||
            identity.contains("metal") ||
            identity.contains("winedevice") ||
            identity.contains("clang") ||
            identity.contains("swift-frontend")
    }

    static func shouldInspectChildren(
        isWatched: Bool,
        isPresentationActive: Bool,
        rootCPUFraction: Double,
        bundleID: String?,
        localizedName: String?
    ) -> Bool {
        isWatched ||
            isPresentationActive ||
            rootCPUFraction >= activeRootThreshold ||
            isTranslationLayer(bundleID: bundleID, localizedName: localizedName)
    }

    static func maximumChildCount(
        isWatched: Bool,
        bundleID: String?,
        localizedName: String?
    ) -> Int {
        if isWatched || isTranslationLayer(bundleID: bundleID, localizedName: localizedName) {
            return 128
        }
        return 32
    }
}

// MARK: - Launch At Login Manager

struct LaunchAtLoginManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled {
                do {
                    try service.register()
                    AppLogger.monitor.info("Launch at login enabled")
                } catch {
                    AppLogger.monitor.error("Could not enable launch at login: \(error.localizedDescription, privacy: .private)")
                }
            }
        } else {
            if service.status == .enabled {
                do {
                    try service.unregister()
                    AppLogger.monitor.info("Launch at login disabled")
                } catch {
                    AppLogger.monitor.error("Could not disable launch at login: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
    }
}

// MARK: - Power Notification Context & Power State Service

private final class PowerNotificationContext: @unchecked Sendable {
    weak var owner: PowerStateService?

    init(owner: PowerStateService) {
        self.owner = owner
    }
}

enum BatteryTelemetryPolicy {
    static func percentage(current: Int?, maximum: Int?) -> Int? {
        guard let current, let maximum, maximum > 0,
              current >= 0, current <= maximum else { return nil }
        return Int((Double(current) / Double(maximum) * 100).rounded())
    }

    static func charging(isOnBattery: Bool, reportedCharging: Bool?) -> Bool? {
        isOnBattery ? false : reportedCharging
    }
}

@MainActor
final class PowerStateService: ObservableObject {
    @Published var isOnBattery: Bool = false
    @Published var batteryLevel: Int? = nil
    @Published private(set) var isCharging: Bool? = nil
    @Published private(set) var isPowerSourceKnown = false
    @Published private(set) var systemThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var runLoopSource: CFRunLoopSource?
    private var callbackContext: Unmanaged<PowerNotificationContext>?
    private var systemStateObservers = Set<AnyCancellable>()

    init() {
        updatePowerState()
        observeSystemConditions()
        startMonitoring()
    }

    isolated deinit {
        stopMonitoring()
    }

    private func startMonitoring() {
        stopMonitoring()
        let retainedContext = Unmanaged.passRetained(PowerNotificationContext(owner: self))
        callbackContext = retainedContext
        let context = retainedContext.toOpaque()
        if let sourceRef = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let box = Unmanaged<PowerNotificationContext>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                box.owner?.updatePowerState()
            }
        }, context) {
            let source = sourceRef.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        } else {
            callbackContext?.release()
            callbackContext = nil
        }
    }

    private func stopMonitoring() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            CFRunLoopSourceInvalidate(source)
            runLoopSource = nil
        }
        callbackContext?.release()
        callbackContext = nil
    }

    private func observeSystemConditions() {
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateSystemConditions()
            }
            .store(in: &systemStateObservers)

        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateSystemConditions()
            }
            .store(in: &systemStateObservers)
    }

    private func updateSystemConditions() {
        let processInfo = ProcessInfo.processInfo
        systemThermalState = processInfo.thermalState
        isLowPowerModeEnabled = processInfo.isLowPowerModeEnabled
    }

    private func updatePowerState() {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            // A failed read is unknown, not proof that AC was connected.
            isPowerSourceKnown = false
            batteryLevel = nil
            isCharging = nil
            return
        }
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let provider = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?

        var foundInternalBattery = false
        var updatedIsOnBattery = false
        var updatedBatteryLevel: Int?
        var updatedIsCharging: Bool?
        var knownSource = provider == kIOPSACPowerValue || provider == kIOPSBatteryPowerValue
        updatedIsOnBattery = provider == kIOPSBatteryPowerValue

        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            guard info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else {
                continue
            }
            foundInternalBattery = true

            if let powerSource = info[kIOPSPowerSourceStateKey] as? String {
                if powerSource == kIOPSBatteryPowerValue || powerSource == kIOPSACPowerValue {
                    updatedIsOnBattery = powerSource == kIOPSBatteryPowerValue
                    knownSource = true
                }
            }

            updatedBatteryLevel = BatteryTelemetryPolicy.percentage(
                current: info[kIOPSCurrentCapacityKey] as? Int,
                maximum: info[kIOPSMaxCapacityKey] as? Int
            )
            updatedIsCharging = knownSource ? BatteryTelemetryPolicy.charging(
                isOnBattery: updatedIsOnBattery,
                reportedCharging: info[kIOPSIsChargingKey] as? Bool
            ) : nil
            break
        }

        isPowerSourceKnown = knownSource
        if knownSource { isOnBattery = updatedIsOnBattery }
        isCharging = foundInternalBattery ? updatedIsCharging : nil
        batteryLevel = foundInternalBattery ? updatedBatteryLevel : nil
    }

    var shouldOptimizeForBattery: Bool {
        isOnBattery || isLowPowerModeEnabled
    }

    var powerStateDescription: String {
        guard isPowerSourceKnown else { return "Fuente de alimentación no disponible" }
        if isLowPowerModeEnabled {
            return isOnBattery ? "Batería · Bajo consumo" : "Bajo consumo"
        }
        if isOnBattery {
            if let level = batteryLevel {
                return "Batería \(level)%"
            }
            return "Batería"
        }
        return isCharging == true ? "Enchufado · Cargando" : "Enchufado"
    }

    var thermalStateDescription: String {
        switch systemThermalState {
        case .nominal: return "Nominal"
        case .fair: return "Moderado"
        case .serious: return "Elevado"
        case .critical: return "Crítico"
        @unknown default: return "Desconocido"
        }
    }

    var powerIcon: String {
        if isOnBattery {
            guard let level = batteryLevel else { return "battery.50" }
            switch level {
            case 0..<10:   return "battery.0"
            case 10..<30:  return "battery.25"
            case 30..<60:  return "battery.50"
            case 60..<90:  return "battery.75"
            default:       return "battery.100"
            }
        }
        return "bolt.fill"
    }
}

// MARK: - System Load Reader

@MainActor
struct SystemLoadReader {
    private static let hostPort = mach_host_self()
    private static var previousTicks: host_cpu_load_info? = nil

    static func cpuUsageDelta() -> Double {
        var current = host_cpu_load_info()
        var count   = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &current) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        defer { previousTicks = current }
        guard let prev = previousTicks else { return 0 }

        let userDelta   = Double(current.cpu_ticks.0 &- prev.cpu_ticks.0)
        let systemDelta = Double(current.cpu_ticks.1 &- prev.cpu_ticks.1)
        let idleDelta   = Double(current.cpu_ticks.2 &- prev.cpu_ticks.2)
        let niceDelta   = Double(current.cpu_ticks.3 &- prev.cpu_ticks.3)

        let total = userDelta + systemDelta + idleDelta + niceDelta
        guard total > 0 else { return 0 }

        return min(max((userDelta + systemDelta + niceDelta) / total, 0), 1)
    }

}

// MARK: - Process Monitor Service

struct ThermalContributor: Identifiable, Equatable, Sendable {
    let processID: Int32
    let bundleID: String?
    let name: String
    let cpuFraction: Double
    let residentMemoryBytes: UInt64
    let likelyGPUWorkload: Bool

    var id: Int32 { processID }

    var residentMemoryMB: Double {
        Double(residentMemoryBytes) / 1_048_576
    }
}

enum ProcessContributorPublicationPolicy {
    static func shouldPublish(previous: [ThermalContributor], next: [ThermalContributor]) -> Bool {
        guard previous.count == next.count else { return true }
        return zip(previous, next).contains { old, new in
            old.processID != new.processID ||
                old.bundleID != new.bundleID ||
                old.name != new.name ||
                abs(old.cpuFraction - new.cpuFraction) >= 0.02 ||
                abs(old.residentMemoryMB - new.residentMemoryMB) >= 16 ||
                old.likelyGPUWorkload != new.likelyGPUWorkload
        }
    }
}

enum ProcessResourcePublicationPolicy {
    static func shouldPublishMemoryMB(previous: Double, next: Double) -> Bool {
        shouldPublish(previous: previous, next: next, minimumDelta: 16)
    }

    static func shouldPublishCPUFraction(previous: Double, next: Double) -> Bool {
        shouldPublish(previous: previous, next: next, minimumDelta: 0.02)
    }

    private static func shouldPublish(previous: Double, next: Double, minimumDelta: Double) -> Bool {
        guard next.isFinite, next >= 0 else { return false }
        guard previous.isFinite, previous >= 0 else { return true }
        // Noise suppression must never retain resource usage after the last
        // contributor exits, or hide its first nonzero reading.
        return (previous == 0) != (next == 0) || abs(next - previous) >= minimumDelta
    }
}

@MainActor
final class ProcessMonitorService: ObservableObject {
    @Published var heavyProcessDetected: Bool = false
    @Published var detectedProcessName: String? = nil
    @Published var isGamingProcessActive: Bool = false
    @Published var detectedGameName: String? = nil
    @Published var isShaderCompilerActive: Bool = false
    @Published private(set) var allActiveBundleIDs: [String] = []
    @Published private(set) var activeAppNames: [String: String] = [:]
    @Published private(set) var thermalContributors: [ThermalContributor] = []
    @Published private(set) var maximumProcessRSSMB: Double = 0
    @Published private(set) var activeWorkloadCPUFraction: Double = 0
    @Published private(set) var gpuWorkloadEvidence: Bool = false
    var isPresentationActive = false {
        didSet {
            if isEnabled && isPresentationActive && shouldPublishContributors(latestContributors) {
                thermalContributors = latestContributors
            }
            updateMonitoringSchedule()
        }
    }
    var isSuspended = false {
        didSet {
            if isSuspended {
                samplingTask?.cancel()
                samplingTask = nil
            } else if isEnabled {
                sampleProcessUsage()
            }
            updateMonitoringSchedule()
        }
    }
    var isBatteryPowered = false {
        didSet {
            if oldValue != isBatteryPowered {
                updateMonitoringSchedule()
            }
        }
    }
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "appAwareEnabled")
            if isEnabled {
                startMonitoring()
            } else {
                stopMonitoring()
                heavyProcessDetected = false
                detectedProcessName  = nil
                isGamingProcessActive = false
                detectedGameName     = nil
                isShaderCompilerActive = false
                allActiveBundleIDs   = []
                activeAppNames       = [:]
                latestContributors   = []
                thermalContributors  = []
                maximumProcessRSSMB = 0
                activeWorkloadCPUFraction = 0
                gpuWorkloadEvidence = false
            }
        }
    }

    private struct AppProcessDescriptor: Sendable {
        let processID: pid_t
        let bundleID: String?
        let localizedName: String?
    }

    private struct ProcessSampleResult: Sendable {
        let samples: [pid_t: ProcessCPUCounterSample]
        let smoothedCPUUsage: [String: Double]
        let contributors: [ThermalContributor]
    }

    private struct ProcessResourceUsage: Sendable {
        let cpuSample: ProcessCPUCounterSample
        let residentMemoryBytes: UInt64
    }

    private var cancellables = Set<AnyCancellable>()
    private var timerCancellable: AnyCancellable?
    private var debounceTask: Task<Void, Never>?
    private var watchedBundleIDs: [String: String] = [:]
    private var previousCPUSamples: [pid_t: ProcessCPUCounterSample] = [:]
    private var latestContributors: [ThermalContributor] = []
    private var smoothedCPUUsage: [String: Double] = [:]
    private var heavyProcessIDs = Set<Int32>()
    private var samplingTask: Task<Void, Never>?
    private var currentInterval: TimeInterval = 15.0
    private var monitoringStarted = false

    var isMonitoring: Bool {
        !cancellables.isEmpty || timerCancellable != nil || samplingTask != nil
    }

    static let defaultHeavyBundleIDs: [String: String] = [
        // Video & 3D Rendering
        "com.apple.FinalCut":                    "Final Cut Pro",
        "com.adobe.PremierePro":                 "Premiere Pro",
        "com.adobe.AfterEffects":                "After Effects",
        "com.blackmagic-design.DaVinciResolve":  "DaVinci Resolve",
        "com.apple.compressor":                  "Compressor",
        "com.apple.iMovieApp":                   "iMovie",
        "net.maxon.cinema4d":                    "Cinema 4D",
        "org.blenderfoundation.blender":         "Blender",
        "com.autodesk.maya":                     "Maya",
        "com.foundry.Modo":                      "Modo",
        "com.chaos.vray":                        "V-Ray",
        "com.obsproject.obs-studio":             "OBS Studio",
        "fr.handbrake.HandBrake":                "HandBrake",

        // Game Engines & Dev Tools
        "com.apple.dt.Xcode":                    "Xcode",
        "com.microsoft.VSCode":                  "Visual Studio Code",
        "com.jetbrains.intellij":                "IntelliJ IDEA",
        "com.jetbrains.CLion":                   "CLion",
        "com.jetbrains.AppCode":                 "AppCode",
        "com.jetbrains.PyCharm":                 "PyCharm",
        "com.jetbrains.WebStorm":                "WebStorm",
        "com.jetbrains.DataSpell":               "DataSpell",
        "com.google.android.studio":             "Android Studio",
        "com.apple.Playgrounds":                 "Swift Playgrounds",
        "com.epicgames.UnrealEditor":            "Unreal Engine",
        "com.unity3d.UnityEditor5.x":            "Unity Editor",
        "org.godotengine.godot":                 "Godot Engine",

        // AI / Local LLMs & Diffusion
        "com.lmstudio.app":                      "LM Studio",
        "org.ollama.Ollama":                     "Ollama",
        "com.jan.app":                           "Jan",
        "ai.gpt4all.gpt4all":                    "GPT4All",
        "com.stability.diffusion":               "DiffusionBee",

        // Gaming Platforms & Game Launchers
        "com.valvesoftware.steam":               "Steam",
        "com.epicgames.EpicGamesLauncher":       "Epic Games",
        "com.heroicgameslauncher.hgl":           "Heroic Games Launcher",
        "com.gog.galaxy":                        "GOG Galaxy",
        "com.ea.mac.eaapp":                      "EA App",
        "com.ea.Origin":                         "Origin",
        "net.battle.net":                        "Battle.net",
        "com.riotgames.RiotClient":              "Riot Client",
        "com.roblox.RobloxPlayer":               "Roblox",
        "com.mojang.minecraftlauncher":          "Minecraft Launcher",

        // Windows Game Translation & Compatibility Layers
        "com.codeweavers.CrossOver":             "CrossOver",
        "com.codeweavers.CrossOver.wineloader":  "CrossOver Wineloader",
        "com.isaacmarovitz.Whisky":              "Whisky",
        "com.PortingKit.app":                    "Porting Kit",
        "org.winehq.wine":                       "Wine",

        // Gaming Emulators
        "org.ryujinx.Ryujinx":                   "Ryujinx",
        "net.rpcs3.rpcs3":                       "RPCS3",
        "org.dolphin-emu.dolphin":               "Dolphin",
        "net.pcsx2.pcsx2":                       "PCSX2",
        "org.libretro.RetroArch":                "RetroArch",
        "org.ppsspp.ppsspp":                     "PPSSPP",
        "org.duckstation.DuckStation":           "DuckStation",
        "xyz.aethersx2.mac":                     "AetherSX2",
        "info.cemu.Cemu":                        "Cemu",
        "org.citra-emu.citra":                   "Citra",
        "org.yuzu_emu.yuzu":                     "Yuzu",
        "org.suyu_emu.suyu":                     "Suyu",

        // Creative Design & Vector
        "com.adobe.Photoshop":                   "Photoshop",
        "com.adobe.Lightroom":                   "Lightroom Classic",
        "com.adobe.Illustrator":                 "Illustrator",
        "com.adobe.InDesign":                    "InDesign",
        "com.figma.Desktop":                     "Figma",
        "com.sketch.app":                        "Sketch",

        // Virtual Machines & Containers
        "com.docker.docker":                     "Docker Desktop",
        "com.utmapp.UTM":                        "UTM",
        "com.parallels.desktop.console":         "Parallels Desktop",
        "com.vmware.fusion":                     "VMware Fusion",

        // Pro Audio DAWs
        "com.apple.logic10":                     "Logic Pro",
        "com.ableton.live":                      "Ableton Live",
        "com.image-line.flstudio":               "FL Studio",
        "com.steinberg.nuendo12":                "Nuendo",
        "com.rogueamoeba.soundsource":            "SoundSource",

        // Data Science & Numeric
        "org.jupyter.jupyterlab":                "JupyterLab",
        "com.rstudio.RStudio":                   "RStudio",
        "com.mathworks.matlab":                  "MATLAB",
    ]

    init(
        automaticallyStarts: Bool = true,
        initialBatteryPowered: Bool = false,
        initiallyEnabled: Bool? = nil
    ) {
        self.isEnabled = initiallyEnabled
            ?? (UserDefaults.standard.object(forKey: "appAwareEnabled") as? Bool ?? true)
        self.isBatteryPowered = initialBatteryPowered
        var apps = Self.defaultHeavyBundleIDs
        if let data = UserDefaults.standard.data(forKey: "customWatchedApps"),
           let savedCustom = try? JSONDecoder().decode([String: String].self, from: data) {
            for (bundleID, name) in savedCustom {
                apps[bundleID] = name
            }
        }
        self.watchedBundleIDs = apps
        if isEnabled && automaticallyStarts { startMonitoring() }
    }

    func startMonitoring() {
        stopMonitoring()
        guard isEnabled else { return }
        monitoringStarted = true
        sampleProcessUsage()
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleDebouncedSample() }
            .store(in: &cancellables)

        center.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleDebouncedSample() }
            .store(in: &cancellables)

        updateMonitoringSchedule()
    }

    private func updateMonitoringSchedule() {
        guard monitoringStarted, isEnabled, !isSuspended else {
            timerCancellable?.cancel()
            timerCancellable = nil
            return
        }

        let desiredInterval = ProcessMonitoringPolicy.interval(
            isPresentationActive: isPresentationActive,
            isBatteryPowered: isBatteryPowered,
            hasTranslationLayer: NSWorkspace.shared.runningApplications.contains {
                ProcessTreeInspectionPolicy.isTranslationLayer(
                    bundleID: $0.bundleIdentifier,
                    localizedName: $0.localizedName
                )
            }
        )

        if timerCancellable == nil || currentInterval != desiredInterval {
            currentInterval = desiredInterval
            timerCancellable?.cancel()
            timerCancellable = Timer.publish(every: desiredInterval, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in self?.sampleProcessUsage() }
        }
    }

    private func scheduleDebouncedSample() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            self?.sampleProcessUsage()
        }
    }

    func stopMonitoring() {
        monitoringStarted = false
        cancellables.removeAll()
        timerCancellable?.cancel()
        timerCancellable = nil
        debounceTask?.cancel()
        debounceTask = nil
        samplingTask?.cancel()
        samplingTask = nil
        previousCPUSamples.removeAll()
        smoothedCPUUsage.removeAll()
        heavyProcessIDs.removeAll()
    }

    private func sampleProcessUsage() {
        guard monitoringStarted, isEnabled, !isSuspended, samplingTask == nil else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> AppProcessDescriptor? in
            guard app.isFinishedLaunching,
                  !app.isTerminated,
                  app.processIdentifier != ownPID else { return nil }
            return AppProcessDescriptor(
                processID: app.processIdentifier,
                bundleID: app.bundleIdentifier,
                localizedName: app.localizedName
            )
        }
        let previousSamples = previousCPUSamples
        let previousSmoothedUsage = smoothedCPUUsage
        let watchedApps = watchedBundleIDs
        let presentationActive = isPresentationActive
        let hasTranslationLayer = running.contains {
            ProcessTreeInspectionPolicy.isTranslationLayer(
                bundleID: $0.bundleID,
                localizedName: $0.localizedName
            )
        }

        samplingTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) {
                Self.computeProcessSample(
                    applications: running,
                    previousSamples: previousSamples,
                    previousSmoothedUsage: previousSmoothedUsage,
                    watchedApps: watchedApps,
                    isPresentationActive: presentationActive,
                    hasTranslationLayer: hasTranslationLayer
                )
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.samplingTask = nil
            self.applyProcessSample(result)
        }
    }

    nonisolated private static func computeProcessSample(
        applications: [AppProcessDescriptor],
        previousSamples: [pid_t: ProcessCPUCounterSample],
        previousSmoothedUsage: [String: Double],
        watchedApps: [String: String],
        isPresentationActive: Bool,
        hasTranslationLayer: Bool
    ) -> ProcessSampleResult {
        let maximumTotalProcesses = 512
        var nextSamples: [pid_t: ProcessCPUCounterSample] = [:]
        var nextSmoothedCPUUsage: [String: Double] = [:]
        var assignedPIDs = Set<pid_t>()
        var contributors: [ThermalContributor] = []

        for app in applications {
            guard !Task.isCancelled else { break }
            guard assignedPIDs.count < maximumTotalProcesses,
                  !assignedPIDs.contains(app.processID) else { continue }

            let isWatched = app.bundleID.map { watchedApps[$0] != nil } ?? false
            let remainingBudget = maximumTotalProcesses - assignedPIDs.count

            // Measure root process CPU usage first
            var rootFraction = 0.0
            var residentMemoryBytes: UInt64 = 0
            if assignedPIDs.insert(app.processID).inserted {
                if let usage = processResourceUsage(for: app.processID) {
                    residentMemoryBytes = usage.residentMemoryBytes
                    nextSamples[app.processID] = usage.cpuSample
                    if let previous = previousSamples[app.processID] {
                        rootFraction = ProcessCPUUsagePolicy.fraction(previous: previous, current: usage.cpuSample)
                    }
                }
            }

            var cpuFraction = rootFraction

            // Translation layers often keep a quiet bundle root while a Wine
            // child performs the actual rendering work. Always inspect those
            // trees so a hidden Wineloader cannot disappear from monitoring.
            let shouldInspectChildren = ProcessTreeInspectionPolicy.shouldInspectChildren(
                isWatched: isWatched,
                isPresentationActive: isPresentationActive,
                rootCPUFraction: rootFraction,
                bundleID: app.bundleID,
                localizedName: app.localizedName
            )
            if shouldInspectChildren && remainingBudget > 1 {
                let maxAppChildren = ProcessTreeInspectionPolicy.maximumChildCount(
                    isWatched: isWatched,
                    bundleID: app.bundleID,
                    localizedName: app.localizedName
                )
                let processTree = processTree(
                    rootPID: app.processID,
                    maximumCount: min(maxAppChildren, remainingBudget)
                )

                for pid in processTree where pid != app.processID && assignedPIDs.insert(pid).inserted {
                    guard !Task.isCancelled else { break }
                    guard let usage = processResourceUsage(for: pid) else { continue }
                    let (updatedResidentMemory, overflow) = residentMemoryBytes.addingReportingOverflow(
                        usage.residentMemoryBytes
                    )
                    residentMemoryBytes = overflow ? UInt64.max : updatedResidentMemory
                    if let previous = previousSamples[pid] {
                        cpuFraction += ProcessCPUUsagePolicy.fraction(previous: previous, current: usage.cpuSample)
                    }
                    nextSamples[pid] = usage.cpuSample
                }
            }

            let lifetime = nextSamples[app.processID]?.lifetimeKey ?? "unavailable"
            let smoothingKey = "\(app.bundleID ?? "app"):\(app.processID):\(lifetime)"
            let stableCPUFraction = ProcessCPUUsagePolicy.smoothed(
                previous: previousSmoothedUsage[smoothingKey],
                measurement: cpuFraction
            )
            nextSmoothedCPUUsage[smoothingKey] = stableCPUFraction
            guard stableCPUFraction >= ProcessCPUUsagePolicy.visibleContributorThreshold else { continue }

            contributors.append(ThermalContributor(
                processID: app.processID,
                bundleID: app.bundleID,
                name: app.bundleID.flatMap { watchedApps[$0] }
                    ?? app.localizedName
                    ?? app.bundleID
                    ?? "PID \(app.processID)",
                cpuFraction: stableCPUFraction,
                residentMemoryBytes: residentMemoryBytes,
                likelyGPUWorkload: ProcessTreeInspectionPolicy.isGamingOrEmulator(
                    bundleID: app.bundleID,
                    localizedName: app.localizedName
                ) || ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(
                    bundleID: app.bundleID,
                    localizedName: app.localizedName
                )
            ))
        }

        // CrossOver/Wine can detach the Windows game from the visible app's
        // process tree and reparent it to launchd. Scan only when a known
        // translation layer is running, and keep the same CPU/time smoothing
        // and contributor threshold as normal app monitoring.
        if hasTranslationLayer {
            for processID in allProcessIDs() where !assignedPIDs.contains(processID) {
                guard !Task.isCancelled, assignedPIDs.count < maximumTotalProcesses else { break }
                guard let executableName = processExecutableName(for: processID),
                      ProcessTreeInspectionPolicy.isLikelyTranslatedGameExecutable(executableName) else { continue }
                assignedPIDs.insert(processID)
                guard let usage = processResourceUsage(for: processID) else { continue }

                let previous = previousSamples[processID]
                let measuredCPU = previous.map {
                    ProcessCPUUsagePolicy.fraction(previous: $0, current: usage.cpuSample)
                } ?? 0
                let smoothingKey = "pid:\(processID):\(usage.cpuSample.lifetimeKey)"
                let stableCPU = ProcessCPUUsagePolicy.smoothed(
                    previous: previousSmoothedUsage[smoothingKey],
                    measurement: measuredCPU
                )
                nextSamples[processID] = usage.cpuSample
                nextSmoothedCPUUsage[smoothingKey] = stableCPU
                guard stableCPU >= ProcessCPUUsagePolicy.visibleContributorThreshold else { continue }

                contributors.append(ThermalContributor(
                    processID: processID,
                    bundleID: nil,
                    name: executableName,
                    cpuFraction: stableCPU,
                    residentMemoryBytes: usage.residentMemoryBytes,
                    likelyGPUWorkload: true
                ))
            }
        }

        return ProcessSampleResult(
            samples: nextSamples,
            smoothedCPUUsage: nextSmoothedCPUUsage,
            contributors: contributors
        )
    }

    private func applyProcessSample(_ result: ProcessSampleResult) {
        previousCPUSamples = result.samples
        smoothedCPUUsage = result.smoothedCPUUsage
        var contributors = result.contributors
        contributors.sort { lhs, rhs in
            if lhs.cpuFraction == rhs.cpuFraction {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.cpuFraction > rhs.cpuFraction
        }

        let visibleContributors = Array(contributors.prefix(3))
        latestContributors = visibleContributors
        if isPresentationActive && shouldPublishContributors(visibleContributors) {
            thermalContributors = visibleContributors
        }

        let updatedMaximumRSS = contributors.map(\.residentMemoryMB).max() ?? 0
        if ProcessResourcePublicationPolicy.shouldPublishMemoryMB(previous: maximumProcessRSSMB, next: updatedMaximumRSS) {
            maximumProcessRSSMB = updatedMaximumRSS
        }
        let updatedCPUFraction = contributors.reduce(0) { $0 + $1.cpuFraction }
        if ProcessResourcePublicationPolicy.shouldPublishCPUFraction(previous: activeWorkloadCPUFraction, next: updatedCPUFraction) {
            activeWorkloadCPUFraction = updatedCPUFraction
        }
        let updatedGPUEvidence = contributors.contains(where: \.likelyGPUWorkload)
        if gpuWorkloadEvidence != updatedGPUEvidence {
            gpuWorkloadEvidence = updatedGPUEvidence
        }

        let heavyContributors = contributors.filter {
            ProcessTreeInspectionPolicy.permitsDemandingContribution(
                bundleID: $0.bundleID, localizedName: $0.name, cpuFraction: $0.cpuFraction
            ) && ProcessCPUUsagePolicy.isHeavy(
                cpuFraction: $0.cpuFraction,
                isWatchedApp: $0.bundleID.map { watchedBundleIDs[$0] != nil } ?? false,
                wasHeavy: heavyProcessIDs.contains($0.processID)
            )
        }
        heavyProcessIDs = Set(heavyContributors.map(\.processID))
        let found = heavyContributors.compactMap { contributor -> (bundleID: String, name: String)? in
            guard let bundleID = contributor.bundleID,
                  !ProcessTreeInspectionPolicy.isGamingLauncher(bundleID: bundleID, localizedName: contributor.name)
            else { return nil }
            return (bundleID, contributor.name)
        }
        let wasDetected = heavyProcessDetected
        let updatedBundleIDs = found.map(\.bundleID)
        let updatedNames = Dictionary(
            found.map { ($0.bundleID, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let updatedDetectedName = heavyContributors.first?.name
        if allActiveBundleIDs != updatedBundleIDs {
            allActiveBundleIDs = updatedBundleIDs
        }
        if activeAppNames != updatedNames {
            activeAppNames = updatedNames
        }
        if heavyProcessDetected != !heavyContributors.isEmpty {
            heavyProcessDetected = !heavyContributors.isEmpty
        }
        if detectedProcessName != updatedDetectedName {
            detectedProcessName = updatedDetectedName
        }

        // Detectar procesos de juegos / emuladores
        let gamingContributors = contributors.filter {
            ProcessTreeInspectionPolicy.hasGamingWorkloadEvidence(bundleID: $0.bundleID, localizedName: $0.name)
        }
        let updatedIsGaming = !gamingContributors.isEmpty
        let updatedGameName = gamingContributors.first?.name
        if isGamingProcessActive != updatedIsGaming {
            isGamingProcessActive = updatedIsGaming
        }
        if detectedGameName != updatedGameName {
            detectedGameName = updatedGameName
        }

        // Detectar compiladores de shaders / render workers (ej. MTLCompilerService > 30% CPU)
        let shaderContributors = contributors.filter {
            ProcessTreeInspectionPolicy.isShaderCompilerOrRenderWorker(bundleID: $0.bundleID, localizedName: $0.name) &&
            $0.cpuFraction >= 0.30
        }
        let updatedIsShader = !shaderContributors.isEmpty
        if isShaderCompilerActive != updatedIsShader {
            isShaderCompilerActive = updatedIsShader
        }

        if heavyProcessDetected && !wasDetected {
            let names = heavyContributors.map(\.name).joined(separator: " + ")
            AppLogger.learning.info("Demanding apps detected: \(names, privacy: .private)")
        } else if !heavyProcessDetected && wasDetected {
            AppLogger.learning.info("No demanding apps active")
        }
    }

    private func shouldPublishContributors(_ updated: [ThermalContributor]) -> Bool {
        ProcessContributorPublicationPolicy.shouldPublish(previous: thermalContributors, next: updated)
    }

    nonisolated private static func processTree(rootPID: pid_t, maximumCount: Int) -> [pid_t] {
        var result: [pid_t] = []
        var queue = [rootPID]
        var visited = Set<pid_t>()

        while let pid = queue.popLast(), result.count < maximumCount {
            guard !Task.isCancelled else { break }
            guard pid > 0, visited.insert(pid).inserted else { continue }
            result.append(pid)
            queue.append(contentsOf: childProcessIDs(of: pid))
        }
        return result
    }

    nonisolated private static func childProcessIDs(of parentPID: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 256)
        let returnedCount = children.withUnsafeMutableBytes { buffer in
            proc_listchildpids(parentPID, buffer.baseAddress, Int32(buffer.count))
        }
        guard returnedCount > 0 else { return [] }
        let count = min(Int(returnedCount), children.count)
        return children.prefix(count).filter { $0 > 0 }
    }

    nonisolated private static func allProcessIDs() -> [pid_t] {
        var processIDs = [pid_t](repeating: 0, count: 4_096)
        let returnedCount = processIDs.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(
                buffer.baseAddress,
                Int32(buffer.count * MemoryLayout<pid_t>.size)
            )
        }
        guard returnedCount > 0 else { return [] }
        return processIDs.prefix(min(Int(returnedCount), processIDs.count))
            .filter { $0 > 0 }
    }

    nonisolated private static func processExecutableName(for processID: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4_096)
        let returnedLength = path.withUnsafeMutableBufferPointer { buffer in
            proc_pidpath(processID, buffer.baseAddress, UInt32(buffer.count))
        }
        guard returnedLength > 0 else { return nil }
        let rawPath = path.withUnsafeBufferPointer { pointer in
            pointer.baseAddress.map { String(cString: $0) }
        }
        guard let rawPath, !rawPath.isEmpty else { return nil }
        let name = URL(fileURLWithPath: rawPath).lastPathComponent
        guard !name.isEmpty, name.count <= 180 else { return nil }
        let withoutControls = name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        return String(String.UnicodeScalarView(withoutControls))
    }

    nonisolated private static func processResourceUsage(for pid: pid_t) -> ProcessResourceUsage? {
        // BSD process identity and task counters come from the same kernel
        // lookup, preventing a reused PID from inheriting the old CPU delta.
        var info = proc_taskallinfo()
        let returnedBytes = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, $0, Int32(MemoryLayout<proc_taskallinfo>.size))
        }
        guard returnedBytes == MemoryLayout<proc_taskallinfo>.size else { return nil }
        let (total, overflow) = info.ptinfo.pti_total_user.addingReportingOverflow(info.ptinfo.pti_total_system)
        guard !overflow else { return nil }
        return ProcessResourceUsage(
            cpuSample: ProcessCPUCounterSample(
                totalTicks: total,
                sampledAtNanoseconds: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW),
                startSeconds: info.pbsd.pbi_start_tvsec,
                startMicroseconds: info.pbsd.pbi_start_tvusec
            ),
            residentMemoryBytes: info.ptinfo.pti_resident_size
        )
    }

    func addCustomApp(bundleID: String, name: String) {
        watchedBundleIDs[bundleID] = name
        saveCustomApps()
        sampleProcessUsage()
    }

    func removeApp(bundleID: String) {
        watchedBundleIDs.removeValue(forKey: bundleID)
        saveCustomApps()
        sampleProcessUsage()
    }

    private func saveCustomApps() {
        let customApps = watchedBundleIDs.filter { Self.defaultHeavyBundleIDs[$0.key] == nil }
        if let data = try? JSONEncoder().encode(customApps) {
            UserDefaults.standard.set(data, forKey: "customWatchedApps")
        }
    }

    var watchedApps: [(bundleID: String, name: String)] {
        watchedBundleIDs.sorted { $0.value < $1.value }
            .map { (bundleID: $0.key, name: $0.value) }
    }
}

// MARK: - System Compatibility

enum AppleSiliconGeneration: String, Codable, CaseIterable, Sendable {
    case m1 = "M1"
    case m2 = "M2"
    case m3 = "M3"
    case m4 = "M4"
    case m5 = "M5"
    case m6 = "M6"
    case m7 = "M7"
    case mSeries = "M-Series"
    case a18Pro = "A18 Pro"
    case unknown = "Apple Silicon desconocido"

    static func detect(from brand: String) -> AppleSiliconGeneration {
        let tokens = brand.uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard tokens.contains("APPLE") else { return .unknown }
        if let index = tokens.firstIndex(of: "A18"), tokens.dropFirst(index + 1).first == "PRO" {
            return .a18Pro
        }
        guard let model = tokens.first(where: {
            $0.first == "M" && $0.count > 1 && $0.dropFirst().allSatisfy(\.isNumber)
        }) else { return .unknown }
        switch model {
        case "M1": return .m1
        case "M2": return .m2
        case "M3": return .m3
        case "M4": return .m4
        case "M5": return .m5
        case "M6": return .m6
        case "M7": return .m7
        default: return .mSeries
        }
    }
}

struct SystemCompatibilityReport: Codable, Sendable {
    let modelIdentifier: String
    let cpuBrand: String
    let chipGeneration: AppleSiliconGeneration
    let osVersion: String
    let osMajorVersion: Int
    let isSupportedOS: Bool
    let isSupportedArchitecture: Bool
    let status: String

    var chipDisplayName: String {
        chipGeneration == .unknown || chipGeneration == .mSeries ? cpuBrand : chipGeneration.rawValue
    }

    static func supports(osMajorVersion: Int) -> Bool {
        osMajorVersion >= 27
    }

    static func current() -> SystemCompatibilityReport {
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        let model = SystemHardware.sysctlString("hw.model") ?? "Desconocido"
        let isAppleSilicon = SystemHardware.isArm64
        let brand = SystemHardware.sysctlString("machdep.cpu.brand_string")
            ?? (isAppleSilicon ? "Apple Silicon" : "Procesador desconocido")
        return make(
            modelIdentifier: model, cpuBrand: brand,
            osVersion: process.operatingSystemVersionString,
            osMajorVersion: version.majorVersion, isAppleSilicon: isAppleSilicon
        )
    }

    static func make(
        modelIdentifier: String,
        cpuBrand: String,
        osVersion: String,
        osMajorVersion: Int,
        isAppleSilicon: Bool
    ) -> SystemCompatibilityReport {
        let brand = cpuBrand
        let generation = AppleSiliconGeneration.detect(from: brand)
        // Architecture is independent of a marketing-name allowlist. Fan
        // count, ranges, sensors and write access are discovered separately.
        let architectureSupported = isAppleSilicon
        let osSupported = supports(osMajorVersion: osMajorVersion)
        let status: String
        if !osSupported {
            status = "Se requiere macOS 27 o posterior"
        } else if !isAppleSilicon {
            status = "Solo monitoreo: se requiere Apple Silicon"
        } else if generation == .unknown {
            status = "Apple Silicon detectado · capacidades verificadas por equipo"
        } else {
            status = "Compatible: macOS \(osMajorVersion) · \(generation.rawValue) · capacidades verificadas por equipo"
        }

        return SystemCompatibilityReport(
            modelIdentifier: modelIdentifier,
            cpuBrand: brand,
            chipGeneration: generation,
            osVersion: osVersion,
            osMajorVersion: osMajorVersion,
            isSupportedOS: osSupported,
            isSupportedArchitecture: architectureSupported,
            status: status
        )
    }
}

enum SystemHardware {
    nonisolated static var isArm64: Bool {
#if arch(arm64)
        let processIsARM = true
#else
        let processIsARM = false
#endif
        return isAppleSiliconHardware(
            processIsARM: processIsARM,
            supportsARM64: sysctlInteger("hw.optional.arm64"),
            isTranslated: sysctlInteger("sysctl.proc_translated")
        )
    }

    nonisolated static func isAppleSiliconHardware(
        processIsARM: Bool,
        supportsARM64: Int?,
        isTranslated: Int?
    ) -> Bool {
        processIsARM || supportsARM64 == 1 || isTranslated == 1
    }

    nonisolated static func sysctlInteger(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size else { return nil }
        return Int(value)
    }

    nonisolated static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        let content = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: content, as: UTF8.self)
    }
}
