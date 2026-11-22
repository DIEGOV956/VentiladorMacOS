// FanMonitorService.swift
// Real-time SMC polling and fan-control service.

import Foundation
import Combine
import AppKit
import IOKit
import VentiladorSMCCore
import VentiladorXPCProtocol
import VentiladorAutomationCore

/// Routes GUI writes through the privileged helper, which serializes shared
/// SMC read/modify/write operations on its dedicated queue.
private actor PrivilegedSMCWriter {
    func setFanSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await SMCHelperService.setFanSpeed(fanIndex: fanIndex, rpm: rpm)
    }

    func setFanMode(fanIndex: Int, manual: Bool) async -> Bool {
        await SMCHelperService.enableManualMode(fanIndex: fanIndex, manual: manual)
    }

    func applyFanState(fanIndex: Int, manual: Bool, targetRPM: Double?) async -> Bool {
        guard !manual || !Task.isCancelled else { return false }
        return await SMCHelperService.applyFanState(
            fanIndex: fanIndex,
            manual: manual,
            targetRPM: targetRPM
        )
    }

    func resetAllFans() async -> Bool {
        await SMCHelperService.resetAllFans()
    }

    func beginPowerTransitionSafetyWindow(duration: TimeInterval) async -> Bool {
        await SMCHelperService.beginPowerTransitionSafetyWindow(duration: duration)
    }

    func heartbeat(controlledFanCount: Int) async -> FanControlLeaseStatus? {
        await SMCHelperService.heartbeat(controlledFanCount: controlledFanCount)
    }
}

private struct MonitoredSMCState: Sendable {
    let fanRPMs: [Double?]
    let sensorTemps: [Double?]
    let successfulReads: Int
}

/// IOKit calls can occasionally take longer while macOS is waking or changing
/// power state. Keeping them on this actor prevents a slow driver response from
/// freezing SwiftUI or delaying app lifecycle notifications.
private actor SMCReadService {
    private let kit = SMCKit()

    func discoverSystem() -> DiscoveredSystem {
        let state = AppLogger.smcSignposter.beginInterval("SMCDiscover")
        defer { AppLogger.smcSignposter.endInterval("SMCDiscover", state) }
        return kit.discoverSystem()
    }

    func readSystemState(fanIndices: [Int], sensorIds: [String]) -> MonitoredSMCState {
        let interval = AppLogger.smcSignposter.beginInterval("SMCReadBatch")
        defer { AppLogger.smcSignposter.endInterval("SMCReadBatch", interval) }
        let state = kit.readSystemState(
            fanIndices: fanIndices,
            sensorIds: sensorIds,
            shouldContinue: { !Task.isCancelled }
        )
        return MonitoredSMCState(
            fanRPMs: state.fanRPMs,
            sensorTemps: state.sensorTemps,
            successfulReads: state.successfulReads
        )
    }

    func close() {
        kit.close()
    }
}

/// Service that periodically reads fan speeds and temperatures from the SMC.
/// Retries the SMC connection periodically if it becomes unavailable.
@MainActor
final class FanMonitorService: ObservableObject {

    private typealias Polling = PollingPolicy


    private let smc = SMCReadService()
    private let privilegedWriter = PrivilegedSMCWriter()
    private let previewMode: Bool
    var isUsingSimulatedTelemetry: Bool { previewMode }
    private var timer: Timer?
    private var pollTask: Task<Void, Never>?
    private var pollGate = SingleFlightGate()

    @Published var fans: [Fan] = []
    @Published var sensors: [TemperatureSensor] = []
    @Published private(set) var temperatureHistory: [TemperatureDataPoint] = []
    @Published var isConnected = false
    @Published private(set) var isReadOnlyTelemetryConnected = false
    @Published private(set) var reportedFanCount: Int?
    @Published var isWriteRestricted = false
    /// True when the SMAppService XPC daemon is approved and ready for writes.
    @Published var helperAvailable = false
    @Published private(set) var isInstallingHelper = false
    @Published private(set) var isRemovingHelper = false
    @Published private(set) var pendingFanControls: Set<Int> = []
    @Published private(set) var isPowerTransitionSafetyActive = false
    @Published private(set) var isThermalTelemetryFresh = false
    @Published private(set) var isSystemThermalHandoffInProgress = false
    @Published private(set) var isAutomaticRecoveryPending = false
    @Published private(set) var staleSensorIDs: Set<String> = []
    @Published private(set) var hardwareCalibration = MacThermalCalibration(
        modelIdentifier: "Apple Silicon",
        family: .generic,
        aggressiveness: 1.05,
        minimumProtectionFraction: 0.03,
        coordinationStrength: 0,
        explanation: "Apple Silicon · calibración preventiva"
    )
    @Published private(set) var controlEvaluationSummary = ThermalControlEvaluationSummary.empty
    @Published private(set) var isAdaptiveSafetyFallbackActive = false
    @Published var currentQuickPreset: QuickCoolingPreset? = nil
    @Published var controlErrorMessage: String?

    var hasThermalConnection: Bool { isConnected || isReadOnlyTelemetryConnected }

    var thermalConnectionDescription: String {
        if isConnected { return "SMC conectado" }
        if isReadOnlyTelemetryConnected { return "Sensores IOHID · solo lectura" }
        return "Sin telemetría térmica"
    }

    var fanAvailabilityDescription: String {
        if equipmentTypeOverride == "fanless" {
            return "El control de ventiladores está desactivado por la configuración de solo monitoreo."
        }
        guard let reportedFanCount else {
            return "No se pudo leer la cantidad de ventiladores; el control permanece desactivado."
        }
        if reportedFanCount == 0 {
            return "El controlador informa que este equipo no tiene ventiladores."
        }
        return "La disponibilidad de control depende de los límites RPM leídos del equipo."
    }
    @Published private(set) var hasAcceptedCurrentAgreement: Bool
    @Published var isDashboardVisible = false {
        didSet {
            // A visual preview must remain fully synthetic. Activating the
            // process monitor here would eventually publish the user's real
            // running applications into screenshots made with `--ui-preview`.
            if !previewMode {
                processMonitor.isPresentationActive = isDashboardVisible || isMenuBarVisible
            }
            if isDashboardVisible && !oldValue {
                publishHistoryForDashboard(force: true)
            }
            updateTimerInterval()
        }
    }
    @Published var isMenuBarVisible = false {
        didSet {
            if !previewMode {
                processMonitor.isPresentationActive = isDashboardVisible || isMenuBarVisible
            }
            updateTimerInterval()
        }
    }
    private var helperInstalledObserver: AnyCancellable?
    private var nativeFanRequestObserver: AnyCancellable?
    private var helperRemovedObserver: AnyCancellable?
    private var willTerminateObserver: LearningTerminationObserver?

    // Sub-services for advanced awareness
    let processMonitor: ProcessMonitorService
    let powerState = PowerStateService()
    let learningEngine: AdaptiveLearningEngine
    let forecast = ThermalForecastService()
    let ambientCalibrator = AmbientBaselineCalibrator()
    let profileStore: CoolingProfileStore
    let alertService: ThermalAlertService
    let updateService = SignedUpdateService()
    let compatibility = SystemCompatibilityReport.current()
    private let persistentHistory: PersistentThermalHistory

    @Published private(set) var activeDecision: ThermalDecision?
    @Published private(set) var historyExportMessage: String?
    @Published private(set) var supportPackageMessage: String?
    @Published var coolingPreference: Double {
        didSet {
            let normalized = coolingPreference.isFinite ? min(max(coolingPreference, 0), 1) : 0.5
            // Published re-enters the observer when assigned from didSet.
            if coolingPreference != normalized { coolingPreference = normalized }
            if !previewMode {
                UserDefaults.standard.set(normalized, forKey: "coolingPreference")
            }
        }
    }

    @Published private(set) var compositeTempHistory: [TemperatureDataPoint] = []
    @Published private(set) var maximumTempHistory: [TemperatureDataPoint] = []
    @Published private(set) var actualRPMHistory: [FanRPMDataPoint] = []
    @Published private(set) var targetRPMHistory: [FanRPMDataPoint] = []
    @Published private(set) var peakHistoricalTemperature: Double = 0.0
    private var compositeTempHistoryBuffer: [TemperatureDataPoint] = []
    private var maximumTempHistoryBuffer: [TemperatureDataPoint] = []
    private var persistedCompositeHistory: [TemperatureDataPoint] = []
    private var persistedMaximumHistory: [TemperatureDataPoint] = []
    private var persistedActualRPMHistory: [FanRPMDataPoint] = []
    private var persistedTargetRPMHistory: [FanRPMDataPoint] = []
    private var historicalContextBuffer = HistoricalThermalContextBuffer()
    private var lastPersistedHistoryTrim = Date.distantPast
    private var lastHistoryPublication = Date.distantPast
    private var lastPublishedThermalStatusSnapshot: ThermalStatusSnapshot?
    private var persistentHistoryLoadTask: Task<Void, Never>?
    private var maintenanceCoordinator: MacMaintenanceCoordinator?
    private var forecastUpdateCounter = 0
    private var controlEvaluator = ThermalControlEvaluator()
    private var modelSafetyFallbackLatch = ModelSafetyFallbackLatch()
    private var lastEvaluationPublication = Date.distantPast
    private var lastEvaluationPersistence = Date.distantPast

    private(set) var cpuTemperature: Double = 0.0
    private(set) var maxTemperature: Double = 0.0
    private(set) var compositeTemperature: Double = 0.0
    private(set) var categoryTemperatureAverages: [SensorCategory: Double] = [:]
    private(set) var categoryTemperatureRepresentatives: [SensorCategory: Double] = [:]
    @Published private(set) var historicalThermalContext: HistoricalThermalContext = .empty
    @Published public private(set) var batteryHealth: BatteryHealthTelemetry = BatteryHealthTelemetry()
    @Published public private(set) var isFanTestRunning = false
    @Published public private(set) var fanTestProgress: Double = 0.0
    @Published public private(set) var fanTestStatusMessage: String = ""
    @Published public private(set) var fanTestResults: [FanTestResult] = []
    private var fanTestTask: Task<Void, Never>?
    private var fanTestCancellationMessage: String?
    /// Raw readings from the last successful batch; absent readings are never
    /// replaced by the retained RPM value displayed in the interface.
    private var lastFanRPMReadings: [Int: Double] = [:]
    private var wakeObserver: AnyCancellable?
    private var willSleepObserver: AnyCancellable?
    private var screenSleepObserver: AnyCancellable?
    private var screenWakeObserver: AnyCancellable?
    private var systemConditionsObserver: AnyCancellable?
    private var powerSourceObserver: AnyCancellable?
    private var profileStoreObserver: AnyCancellable?
    private var preferencesObserver: AnyCancellable?
    private var lastPowerStateTransitionDate = Date.distantPast
    private let powerTransitionSettlingWindow = PowerTransitionSafetyPolicy.defaultWindow
    private var powerTransitionTask: Task<Void, Never>?
    private var powerTransitionGeneration: UInt64 = 0
    private var controlLifecycle = FanControlLifecycle()
    private var fanControlTasks: [Int: Task<Void, Never>] = [:]
    private var fanControlOperationIDs: [Int: UUID] = [:]
    private var fanGroupActivationID: UUID?
    private var isThermalTelemetryHandoffInProgress = false
    private var lastAppliedPowerProfile: PowerProfileSelection?
    private var simulatedFanStateWriter: (@MainActor (Int, Bool, Double?) async -> Bool)?
    private var simulatedFanReset: (@MainActor () async -> Bool)?
    private var simulatedFanDiagnostics: (@MainActor () async -> Data?)?

    private var usesImmediateControlPreview: Bool { previewMode && simulatedFanStateWriter == nil }

    /// Exercises the actual asynchronous transaction path using synthetic data.
    /// A running application cannot replace its privileged writer through this seam.
    @discardableResult
    func installSimulatedFanControl(
        applyState: @escaping @MainActor (Int, Bool, Double?) async -> Bool,
        resetAll: @escaping @MainActor () async -> Bool,
        diagnostics: (@MainActor () async -> Data?)? = nil
    ) -> Bool {
        guard previewMode, fanControlTasks.isEmpty, !isFanTestRunning else { return false }
        simulatedFanStateWriter = applyState
        simulatedFanReset = resetAll
        simulatedFanDiagnostics = diagnostics
        return true
    }

    private struct PowerProfileSelection: Equatable {
        let isOnBattery: Bool
        let profileID: UUID
    }
    private var systemLifecycleTask: Task<Void, Never>?
    private var screenLifecycleTask: Task<Void, Never>?
    private var systemLifecycleGeneration: UInt64 = 0
    private var isScreenAsleep: Bool {
        get { controlLifecycle.isScreenAsleep }
        set {
            controlLifecycle.setScreenAsleep(newValue)
            if newValue { cancelPendingControlTasks() }
        }
    }
    private var isSystemSleeping: Bool {
        get { controlLifecycle.isSystemSleeping }
        set {
            controlLifecycle.setSystemSleeping(newValue)
            if newValue { cancelPendingControlTasks() }
        }
    }
    private var lastConnectionAttempt = Date.distantPast
    private var lastPersistentHistorySample = Date.distantPast
    private var lastFullSensorRead = Date.distantPast
    private var consecutiveSMCReadFailures = 0
    private var consecutiveTemperatureReadFailures = 0
    private var lastSuccessfulTemperatureReadDate: Date?
    private var sensorLastSuccessfulReadDates: [String: Date] = [:]
    private var sensorConsecutiveReadFailures: [String: Int] = [:]
    private var faultSimulator = SMCFaultSimulator.explicitlyEnabled()
    private var macModelIdentifier = "Apple Silicon"
    private var lastCalibrationRefresh = Date.distantPast
    private var consecutiveControlFailures = 0
    private var nextControlRetry = Date.distantPast
    private var lastHelperControlGeneration: UInt64?
    private var lastHelperRecoveryAttempt = Date.distantPast
    private var forceControlReconciliation = true
    private var connectionSetupInProgress = false

    @Published var selectedMenuBarSensorId: String {
        didSet {
            UserDefaults.standard.set(selectedMenuBarSensorId, forKey: "selectedMenuBarSensorId")
        }
    }

    private var equipmentOverrideTask: Task<Void, Never>?

    @Published var equipmentTypeOverride: String {
        didSet {
            UserDefaults.standard.set(equipmentTypeOverride, forKey: "equipmentTypeOverride")
            equipmentOverrideTask?.cancel()
            equipmentOverrideTask = Task { [weak self] in
                guard let self else { return }
                while self.connectionSetupInProgress {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled else { return }
                await self.setupConnection(preserveControlState: true)
            }
        }
    }

    private var lastWrittenSMCTargets: [Int: Double] = [:]
    // Acoustically calibrated ramp: progressive rise (160 RPM/cycle), gradual decay (70 RPM/cycle)
    // to preserve stable speed plateaus and prevent audible revving/hunting.
    private let maxRPMStepUp: Double = 160.0
    private let maxRPMStepDown: Double = 70.0
    private var aiControllers: [Int: ThermalAIController] = [:]
    private var targetStabilizers: [Int: TargetRPMStabilizer] = [:]
    private var thermalInertiaFilter = ThermalInertiaFilter()
    private var thermalHysteresisFilters: [Int: ThermalHysteresisFilter] = [:]
    private static let staleThermalTelemetryMessage =
        "Se perdió la lectura de temperatura. Los ventiladores volvieron a Automático hasta recuperar una señal térmica válida."
    private static let criticalThermalStateMessage =
        "macOS informa de un estado térmico crítico. Se solicitó devolverle el control de los ventiladores."
    private static let automaticRecoveryPendingMessage =
        "La devolución del control a macOS sigue pendiente de confirmación. El helper reintentará la recuperación."

    var isSystemThermalSafetyActive: Bool {
        FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: powerState.systemThermalState)
    }

    var hasUnavailableFanLimits: Bool {
        fans.contains { !$0.hasValidatedRPMRange }
    }
    private static let historyBufferPruningThreshold = 60

    var canControlFans: Bool {
        canControlFans(allowPendingAutomaticRecovery: false)
    }

    private func canControlFans(allowPendingAutomaticRecovery: Bool) -> Bool {
        guard isConnected, (reportedFanCount ?? 0) > 0,
              !connectionSetupInProgress, controlLifecycle.allowsActiveControl,
              !isPowerTransitionSafetyActive, !isRemovingHelper,
              !isSystemThermalHandoffInProgress, !isThermalTelemetryHandoffInProgress,
              (allowPendingAutomaticRecovery || !isAutomaticRecoveryPending),
              !fans.isEmpty, !hasUnavailableFanLimits else { return false }
        return previewMode || (
            hasAcceptedCurrentAgreement &&
            helperAvailable &&
            isThermalTelemetryFresh && !isSystemThermalSafetyActive
        )
    }

    private func isCurrentControlOperation(_ generation: UInt64) -> Bool {
        !Task.isCancelled && canControlFans &&
        controlLifecycle.acceptsCompletion(from: generation)
    }

    private func cancelPendingControlTasks() {
        for task in fanControlTasks.values { task.cancel() }
        fanTestTask?.cancel()
    }

    private func invalidateControlSession() {
        controlLifecycle.invalidate()
        cancelPendingControlTasks()
    }

    init(previewMode: Bool = false) {
        self.previewMode = previewMode
        // The UI and App Intents must observe the same catalog so a profile
        // created or removed while the app runs is immediately visible to both.
        self.profileStore = previewMode ? CoolingProfileStore(persistenceEnabled: false) : .shared
        self.persistentHistory = previewMode
            ? PersistentThermalHistory(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("VentiladorPreview-\(UUID().uuidString).csv"))
            : .shared
        self.processMonitor = ProcessMonitorService(automaticallyStarts: !previewMode)
        self.alertService = ThermalAlertService(previewMode: previewMode)
        self.learningEngine = AdaptiveLearningEngine(persistenceEnabled: !previewMode)
        self.hasAcceptedCurrentAgreement = previewMode || UserAgreementStore.hasAcceptedCurrent
        self.selectedMenuBarSensorId = UserDefaults.standard.string(forKey: "selectedMenuBarSensorId") ?? ""
        self.equipmentTypeOverride = UserDefaults.standard.string(forKey: "equipmentTypeOverride") ?? "auto"
        let savedPreference = previewMode
            ? 0.5
            : (UserDefaults.standard.object(forKey: "coolingPreference") as? Double ?? 0.5)
        self.coolingPreference = savedPreference.isFinite ? min(max(savedPreference, 0), 1) : 0.5
        self.processMonitor.isBatteryPowered = powerState.isOnBattery
        // Settings and shortcuts share this nested store. Forward edits even
        // when telemetry is unchanged or polling is paused.
        profileStoreObserver = profileStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Gaming evidence is consumed directly by the unified Intelligent
        // controller. It no longer swaps a separate Gamer profile in and out.

        if let faultSimulator {
            AppLogger.smc.warning(
                "Explicit SMC fault simulator enabled: \(faultSimulator.scenario.rawValue, privacy: .public)"
            )
        }

        // Opt-in launch mode for visual regression testing. It never opens or
        // writes the SMC, so UI work cannot affect a production app instance.
        if previewMode {
            configurePreviewData()
            return
        }

        refreshBatteryHealth(force: true)

        preferencesObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }

        AppDataLocations.removeLegacyHelperArtifacts()

        // Installed and responsive are different states. Keep writes disabled
        // until the signed XPC peer actually answers.
        helperAvailable = false
        if SMCHelperService.isInstalled || (
            hasAcceptedCurrentAgreement && SMCHelperService.wasPreviouslyAuthorized
        ) {
            Task { @MainActor [weak self] in
                // Existing approval is also the update path: if launchd still
                // owns an older embedded helper, refresh it without surprising
                // the user by opening System Settings.
                let responsive = await SMCHelperService.installHelper(
                    openSystemSettingsIfNeeded: false
                )
                self?.helperAvailable = responsive
                self?.isWriteRestricted = !responsive
            }
        }

        nativeFanRequestObserver = NotificationCenter.default
            .publisher(for: NativeFanRequestStore.didEnqueueNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyPendingShortcutAction() }

        // Listen for helper installation notifications
        helperInstalledObserver = NotificationCenter.default
            .publisher(for: .smcHelperInstalled)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isRemovingHelper else { return }
                self.helperAvailable = true
                self.isWriteRestricted = false
                AppLogger.helper.info("Privileged helper detected; SMC writes enabled")
            }

        helperRemovedObserver = NotificationCenter.default
            .publisher(for: .smcHelperRemoved)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.helperAvailable = false
                self?.isWriteRestricted = true
                AppLogger.helper.info("Privileged helper removed")
            }

        willTerminateObserver = LearningTerminationObserver(learningEngine: learningEngine)

        wakeObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleWakeFromSleep()
                }
            }

        willSleepObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemWillSleep()
                }
            }

        screenSleepObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.screensDidSleepNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScreenSleep()
                }
            }

        screenWakeObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.screensDidWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScreenWake()
                }
            }

        systemConditionsObserver = powerState.$systemThermalState
            .combineLatest(powerState.$isLowPowerModeEnabled)
            .dropFirst()
            .sink { [weak self] state, _ in
                self?.objectWillChange.send()
                self?.updateTimerInterval()
                self?.handleSystemThermalState(state)
            }

        powerSourceObserver = powerState.$isOnBattery
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isOnBattery in
                self?.handlePowerSourceTransition(isOnBattery: isOnBattery)
            }

        Task {
            await setupConnection()
            self.start()
            if !self.previewMode {
                self.refreshBatteryHealth(force: true)
                self.evaluateAutoPowerSwitch()
            }
        }
        persistentHistoryLoadTask = Task { @MainActor [weak self] in
            await self?.loadPersistentHistory()
        }
    }

    /// System thermal pressure is independent of individual SMC temperatures.
    /// Keep writes blocked until the asynchronous hardware release completes,
    /// even if macOS returns to Nominal before the XPC response arrives.
    private func handleSystemThermalState(_ state: ProcessInfo.ThermalState) {
        guard !previewMode else { return }
        guard FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: state) else {
            if controlErrorMessage == Self.criticalThermalStateMessage {
                controlErrorMessage = nil
            }
            return
        }
        guard !isSystemThermalHandoffInProgress,
              fans.contains(where: { FanControlModePolicy.requiresActiveControl($0.mode) }) else { return }
        isSystemThermalHandoffInProgress = true
        invalidateControlSession()
        for index in fans.indices {
            fans[index].mode = .auto
            fans[index].targetRPM = nil
        }
        activeDecision = nil
        lastWrittenSMCTargets.removeAll()
        forceControlReconciliation = true
        controlErrorMessage = Self.criticalThermalStateMessage
        controlEvaluator.recordSafetyIntervention(at: Date())
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSystemThermalHandoffInProgress = false }
            await self.resetAllFansToAuto()
            self.requestPoll()
        }
    }

    /// Makes the power-source transition a hardware hand-off instead of only
    /// slowing the UI timer. The helper returns every fan to Automatic and
    /// independently rejects manual SMC writes for the same safety window.
    private func handlePowerSourceTransition(isOnBattery: Bool) {
        processMonitor.isBatteryPowered = isOnBattery
        let transitionDate = Date()
        // End partial learning windows at the actual event, before SMC polling
        // pauses: two power changes can occur without an intervening update.
        learningEngine.handlePowerSourceTransition(at: transitionDate)
        lastPowerStateTransitionDate = transitionDate
        isPowerTransitionSafetyActive = true
        invalidateControlSession()
        forceControlReconciliation = true
        lastWrittenSMCTargets.removeAll()
        targetStabilizers.removeAll()
        pollTask?.cancel()

        powerTransitionGeneration &+= 1
        let generation = powerTransitionGeneration
        powerTransitionTask?.cancel()

        AppLogger.monitor.notice(
            "Power source transition detected (isOnBattery: \(isOnBattery)); handing fans to macOS and suppressing SMC traffic for \(self.powerTransitionSettlingWindow)s."
        )

        powerTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.helperAvailable {
                let activated = await self.privilegedWriter.beginPowerTransitionSafetyWindow(
                    duration: self.powerTransitionSettlingWindow
                )
                if !activated {
                    AppLogger.helper.error(
                        "Privileged helper could not confirm the power-transition hand-off; its local fail-safe remains authoritative"
                    )
                }
            }

            let elapsed = Date().timeIntervalSince(transitionDate)
            let remaining = max(0, self.powerTransitionSettlingWindow - elapsed)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled,
                  generation == self.powerTransitionGeneration else { return }

            self.isPowerTransitionSafetyActive = false
            self.forceControlReconciliation = true
            self.powerTransitionTask = nil
            AppLogger.monitor.info("Power transition safety window completed; controlled modes may now reconcile")
            self.evaluateAutoPowerSwitch()
            self.refreshBatteryHealth(force: true)
            self.requestPoll()
            self.updateTimerInterval()
        }

        updateTimerInterval()
    }

    /// Adopts a safety window reported by the helper when its independent
    /// IOPowerSources observer saw a transition before the GUI did.
    private func adoptHelperPowerTransitionSafetyWindow(remainingSeconds: TimeInterval) {
        guard PowerTransitionSafetyPolicy.isActive(remainingSeconds: remainingSeconds) else { return }

        let boundedRemaining = min(
            remainingSeconds,
            PowerTransitionSafetyPolicy.maximumWindow
        )
        lastPowerStateTransitionDate = Date()
        isPowerTransitionSafetyActive = true
        invalidateControlSession()
        forceControlReconciliation = true
        lastWrittenSMCTargets.removeAll()
        pollTask?.cancel()

        powerTransitionGeneration &+= 1
        let generation = powerTransitionGeneration
        powerTransitionTask?.cancel()
        powerTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(boundedRemaining))
            guard !Task.isCancelled,
                  generation == self.powerTransitionGeneration else { return }
            self.isPowerTransitionSafetyActive = false
            self.powerTransitionTask = nil
            self.requestPoll()
            self.updateTimerInterval()
        }
    }

    isolated deinit {
        maintenanceCoordinator?.stop()
        timer?.invalidate()
        pollTask?.cancel()
        powerTransitionTask?.cancel()
        persistentHistoryLoadTask?.cancel()
        fanTestTask?.cancel()
        batteryHealthRefreshTask?.cancel()
        equipmentOverrideTask?.cancel()
        systemLifecycleTask?.cancel()
        screenLifecycleTask?.cancel()
        for task in fanControlTasks.values { task.cancel() }
    }

    private var activeTimerInterval = Polling.defaultInterval

    // MARK: - Lifecycle

    func start() {
        startOpportunisticMaintenance()
        guard timer == nil else {
            updateTimerInterval()
            return
        }

        scheduleTimer(interval: currentDynamicInterval(), pollImmediately: true)
    }

    private func startOpportunisticMaintenance() {
        guard !previewMode else { return }
        if maintenanceCoordinator == nil {
            maintenanceCoordinator = MacMaintenanceCoordinator(
                conditions: { [weak self] in
                    guard let self else { return MacMaintenanceConditions(isSuspended: true) }
                    return MacMaintenanceConditions(
                        isLowPowerModeEnabled: self.powerState.isLowPowerModeEnabled,
                        thermalState: self.powerState.systemThermalState,
                        isSuspended: self.isSystemSleeping || self.isPowerTransitionSafetyActive ||
                            !self.learningEngine.isEnabled
                    )
                },
                operation: { [weak self] in
                    guard let engine = self?.learningEngine else { return false }
                    await engine.refreshEvaluation()
                    return engine.evaluationSnapshot.storageIssue == nil
                }
            )
        }
        maintenanceCoordinator?.start()
    }

    private func scheduleTimer(interval: TimeInterval, pollImmediately: Bool) {
        timer?.invalidate()
        activeTimerInterval = interval

        if pollImmediately {
            requestPoll()
        }

        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.requestPoll()
                self.updateTimerInterval()
            }
        }
        newTimer.tolerance = min(interval * 0.1, 0.5)
        timer = newTimer
        RunLoop.main.add(newTimer, forMode: .common)
    }

    private func updateTimerInterval() {
        guard timer != nil else { return }

        let newInterval = currentDynamicInterval()
        if newInterval != activeTimerInterval {
            AppLogger.monitor.debug("Polling interval changed from \(self.activeTimerInterval)s to \(newInterval)s")
            scheduleTimer(interval: newInterval, pollImmediately: false)
        }
    }

    /// Applies a changed polling preference without forcing an extra SMC read.
    func refreshPollingInterval() {
        updateTimerInterval()
    }

    private func currentDynamicInterval() -> TimeInterval {
        let configured = UserDefaults.standard.double(forKey: "pollingInterval")
        let hasControlled = fans.contains {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }
        return PollingPolicy.dynamicInterval(
            isScreenAsleep: isScreenAsleep,
            isUnderSystemThermalPressure: isUnderSystemThermalPressure,
            isDashboardVisible: isDashboardVisible,
            isMenuBarVisible: isMenuBarVisible,
            hasControlledFans: hasControlled,
            isLowPowerModeEnabled: powerState.isLowPowerModeEnabled,
            isBatteryPowered: powerState.isOnBattery,
            isOnExternalPower: powerState.isPowerSourceKnown && !powerState.isOnBattery,
            heavyProcessDetected: processMonitor.heavyProcessDetected,
            configuredForegroundInterval: configured
        )
    }

    func stop() {
        maintenanceCoordinator?.stop()
        if isFanTestRunning { cancelFanTest() }
        timer?.invalidate()
        timer = nil
        pollTask?.cancel()
        pollTask = nil
    }

    /// Starts at most one complete read/control cycle. Timer ticks that arrive
    /// while XPC or IOKit is still busy are intentionally coalesced.
    private func requestPoll() {
        guard !isSystemSleeping else { return }

        let elapsedSincePowerChange = Date().timeIntervalSince(lastPowerStateTransitionDate)
        if isPowerTransitionSafetyActive || elapsedSincePowerChange < powerTransitionSettlingWindow {
            let remaining = max(0, powerTransitionSettlingWindow - elapsedSincePowerChange)
            AppLogger.monitor.debug("Deferring SMC poll during AC/Battery power transition settling window (\(String(format: "%.1f", remaining))s remaining)")
            return
        }

        guard pollGate.begin() else { return }
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.pollGate.end()
                self.pollTask = nil
            }
            guard !Task.isCancelled else { return }
            await self.poll()
        }
    }

    private func setupConnection(preserveControlState: Bool = false) async {
        guard !connectionSetupInProgress else { return }
        connectionSetupInProgress = true
        defer { connectionSetupInProgress = false }

        lastConnectionAttempt = Date()
        var generation = controlLifecycle.generation
        let discovery = await smc.discoverSystem()
        guard !Task.isCancelled, !isSystemSleeping,
              generation == controlLifecycle.generation else { return }
        // Preserve the latest desired modes, including a user change that
        // arrived while IOKit was discovering the hardware.
        let previousFans = Dictionary(uniqueKeysWithValues: fans.map { ($0.id, $0) })
        updateConnectionState(from: discovery)
        let controlMetadataLost = !discovery.isConnected || discovery.fans.isEmpty || discovery.fans.contains {
            !FanRPMRangePolicy.isValid(minimumRPM: $0.minimumRPM, maximumRPM: $0.maximumRPM)
        }
        if controlMetadataLost && previousFans.values.contains(where: {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }) {
            let previousControlTasks = Array(fanControlTasks.values)
            invalidateControlSession()
            generation = controlLifecycle.generation
            for index in fans.indices {
                fans[index].mode = .auto
                fans[index].targetRPM = nil
            }
            pendingFanControls.removeAll()
            lastWrittenSMCTargets.removeAll()
            activeDecision = nil
            for task in previousControlTasks { await task.value }
            guard !Task.isCancelled, !isSystemSleeping,
                  generation == controlLifecycle.generation else { return }
            let released = helperAvailable ? await privilegedWriter.resetAllFans() : false
            isAutomaticRecoveryPending = !released
            if !released { controlErrorMessage = Self.automaticRecoveryPendingMessage }
            guard !Task.isCancelled, !isSystemSleeping,
                  generation == controlLifecycle.generation else { return }
        }
        if hasThermalConnection {
            let model = getMacModelIdentifier()
            macModelIdentifier = model
            let isFanless: Bool
            switch equipmentTypeOverride {
            case "fanless":
                isFanless = true
            case "withFans":
                isFanless = false
            default:
                isFanless = discovery.reportedFanCount == 0
            }

            if isFanless {
                AppLogger.monitor.info("Fan control disabled for this device; model: \(model, privacy: .public)")
                fans = []
            } else {
                AppLogger.monitor.info("Detected \(discovery.fans.count) fan(s)")
                fans = discovery.fans.map { f in
                    let previous = preserveControlState && !controlMetadataLost ? previousFans[f.id] : nil
                    let savedBindingRaw = UserDefaults.standard.string(forKey: "fan_thermal_binding_\(f.id)")
                    let binding = FanRuntimePresentationPolicy.thermalBinding(
                        savedRawValue: savedBindingRaw, previous: previous?.thermalSourceBinding
                    )

                    return Fan(
                        id: f.id,
                        name: f.name,
                        actualRPM: f.actualRPM,
                        minimumRPM: f.minimumRPM,
                        // Never invent or raise a hardware limit. The privileged
                        // helper independently validates this value against SMC.
                        maximumRPM: f.maximumRPM,
                        targetRPM: previous?.targetRPM,
                        mode: previous?.mode ?? .auto,
                        thermalSourceBinding: binding
                    )
                }

                // Explicitly disable manual mode on startup for all auto fans
                if !preserveControlState {
                    for fan in fans {
                        guard !Task.isCancelled, !isSystemSleeping,
                              generation == controlLifecycle.generation else { return }
                        _ = await writeSMCMode(fanIndex: fan.id, manual: false)
                    }
                }
                reconcileQuickPresetAfterModeChange()
            }

            guard !Task.isCancelled, !isSystemSleeping,
                  generation == controlLifecycle.generation else { return }
            AppLogger.monitor.info("Detected \(discovery.sensors.count) temperature sensor(s)")
            if isReadOnlyTelemetryConnected {
                AppLogger.monitor.notice("AppleSMC unavailable; reading actual IOHID temperatures without fan control")
            } else if discovery.reportedFanCount == nil {
                AppLogger.monitor.notice("Fan count unavailable; temperature monitoring continues without fan control")
            }
            sensors = discovery.sensors.map { s in
                let category = SensorCategory(rawValue: s.category) ?? .other
                return TemperatureSensor(
                    id: s.key,
                    name: s.name,
                    category: category,
                    temperature: s.value,
                    icon: s.icon
                )
            }
            let discoveryDate = Date()
            sensorLastSuccessfulReadDates = Dictionary(uniqueKeysWithValues: sensors.compactMap { sensor in
                guard sensor.temperature.isFinite,
                      ThermalSignalPolicy.validTemperatureRange.contains(sensor.temperature) else { return nil }
                return (sensor.id, discoveryDate)
            })
            sensorConsecutiveReadFailures = [:]
            let discoveryHasValidTemperature = !sensorLastSuccessfulReadDates.isEmpty
            lastSuccessfulTemperatureReadDate = discoveryHasValidTemperature ? discoveryDate : nil
            consecutiveTemperatureReadFailures = 0
            refreshCriticalSensorFreshness(now: discoveryDate)
            if !discoveryHasValidTemperature {
                invalidateThermalStatusSnapshot()
            }
            refreshHardwareCalibration(now: discoveryDate, force: true)
            recalculateDerivedThermalMetrics()
            consecutiveSMCReadFailures = 0
            forceControlReconciliation = true
        } else {
            isConnected = false
            isReadOnlyTelemetryConnected = false
            AppLogger.monitor.error("SMC unavailable; connection will be retried")
            isThermalTelemetryFresh = false
            staleSensorIDs = Set(sensors.map(\.id))
            invalidateThermalStatusSnapshot()
            if !preserveControlState {
                fans = []
                sensors = []
            }
        }
    }

    /// Transport state is separate from fan-control authorization. This also
    /// permits deterministic integration checks with injected discovery data.
    func updateConnectionState(from discovery: DiscoveredSystem) {
        isConnected = discovery.isConnected
        isReadOnlyTelemetryConnected = !discovery.isConnected && !discovery.sensors.isEmpty
        reportedFanCount = discovery.reportedFanCount
    }

    // MARK: - Polling

    private func poll() async {
        let interval = AppLogger.monitorSignposter.beginInterval("ThermalPoll")
        defer { AppLogger.monitorSignposter.endInterval("ThermalPoll", interval) }

        if (!isConnected || reportedFanCount == nil),
           Date().timeIntervalSince(lastConnectionAttempt) >= Polling.reconnectionInterval {
            await setupConnection(preserveControlState: true)
        }
        guard hasThermalConnection else { return }

        if hasUnavailableFanLimits {
            if fans.contains(where: { FanControlModePolicy.requiresActiveControl($0.mode) }) {
                invalidateControlSession()
                for index in fans.indices {
                    fans[index].mode = .auto
                    fans[index].targetRPM = nil
                }
                lastWrittenSMCTargets.removeAll()
                activeDecision = nil
                forceControlReconciliation = true
                await resetAllFansToAuto()
            }
            if Date().timeIntervalSince(lastConnectionAttempt) >= Polling.reconnectionInterval {
                await smc.close()
                await setupConnection(preserveControlState: true)
            }
        }

        let hasUsableThermalTelemetry = await updateRealData()
        guard hasUsableThermalTelemetry,
              hasThermalConnection,
              !isSystemSleeping,
              !Task.isCancelled else { return }

        applyPendingShortcutAction()
        refreshThermalForecastForControl(now: Date())

        if isConnected && !previewMode && isSystemThermalSafetyActive {
            handleSystemThermalState(powerState.systemThermalState)
            return
        }

        if isConnected && !isScreenAsleep {
            await renewAndReconcileControlLease()
            guard !Task.isCancelled, controlLifecycle.allowsActiveControl else { return }
            if !isFanTestRunning {
                await applySmartControlIfNeeded()
                guard !Task.isCancelled, controlLifecycle.allowsActiveControl else { return }
                await applyFanRamping()
                recordControlEvaluation(now: Date())
            }
        } else if isConnected && helperAvailable {
            // The display sleeping is an explicit temporary hand-off to macOS.
            // Renewing an empty lease also reconciles any failed Auto write.
            if await privilegedWriter.heartbeat(controlledFanCount: 0) != nil {
                forceControlReconciliation = true
            }
        }

        publishThermalStatusSnapshot(now: Date())

        // Record the thermal envelope. These two synthetic series work on
        // every Apple-silicon model and never depend on model-specific SMC keys.
        let now = Date()
        let compTemp = compositeTemperature
        let currentCompTemp = compTemp > 0 ? compTemp : 40.0
        compositeTempHistoryBuffer.append(TemperatureDataPoint(
            timestamp: now,
            sensorId: ThermalHistorySeriesID.composite,
            temperature: currentCompTemp
        ))
        let currentMaximum = ThermalSignalPolicy.controlTemperature(
            composite: currentCompTemp,
            maximum: maxTemperature
        )
        maximumTempHistoryBuffer.append(TemperatureDataPoint(
            timestamp: now,
            sensorId: ThermalHistorySeriesID.maximum,
            temperature: currentMaximum
        ))
        // Update ambient calibrator
        let isHeavy = processMonitor.heavyProcessDetected
        let isAnyFanAboveMin = fans.contains { ($0.actualRPM) > ($0.minimumRPM + 100.0) }
        ambientCalibrator.update(
            currentTemp: currentCompTemp,
            isHeavyAppActive: isHeavy,
            isAnyFanAboveMinimum: isAnyFanAboveMin
        )

        alertService.evaluate(
            composite: currentCompTemp,
            maximum: maxTemperature,
            decision: activeDecision?.summary
        )

        let historyInterval = PersistentHistorySamplingPolicy.interval(
            hasControlledFans: fans.contains {
                FanControlModePolicy.requiresActiveControl($0.mode)
            },
            isUnderSystemThermalPressure: isUnderSystemThermalPressure,
            secondsSincePowerTransition: now.timeIntervalSince(lastPowerStateTransitionDate),
            compositeTemperature: currentCompTemp,
            maximumTemperature: maxTemperature
        )
        if !isScreenAsleep,
           !isSystemSleeping,
           now.timeIntervalSince(lastPersistentHistorySample) >= historyInterval {
            lastPersistentHistorySample = now
            let snapshot = PersistentThermalSnapshot(
                timestamp: now,
                composite: currentCompTemp,
                maximum: currentMaximum,
                categoryTemperatures: categoryTemperatureRepresentatives,
                fans: fans
            )
            do {
                try await persistentHistory.append(snapshot)
                historicalContextBuffer.ingest(timestamp: now, maximum: currentMaximum, now: Date())
                persistedCompositeHistory.append(TemperatureDataPoint(
                    timestamp: now,
                    sensorId: ThermalHistorySeriesID.composite,
                    temperature: currentCompTemp
                ))
                persistedMaximumHistory.append(TemperatureDataPoint(
                    timestamp: now,
                    sensorId: ThermalHistorySeriesID.maximum,
                    temperature: currentMaximum
                ))
                let actualValues = fans.map(\.actualRPM).filter { $0.isFinite && $0 >= 0 }
                if !actualValues.isEmpty {
                    persistedActualRPMHistory.append(FanRPMDataPoint(
                        timestamp: now,
                        seriesID: "rpm.actual",
                        rpm: actualValues.reduce(0, +) / Double(actualValues.count)
                    ))
                }
                let targetValues = fans.compactMap(\.targetRPM).filter { $0.isFinite && $0 >= 0 }
                if !targetValues.isEmpty {
                    persistedTargetRPMHistory.append(FanRPMDataPoint(
                        timestamp: now,
                        seriesID: "rpm.target",
                        rpm: targetValues.reduce(0, +) / Double(targetValues.count)
                    ))
                }
                trimPersistedHistoryIfNeeded(now: now)
            } catch {
                AppLogger.monitor.error("Could not persist thermal history: \(error.localizedDescription, privacy: .private)")
            }
        }

        // Trim history
        let cutoff = ThermalHistoryRetentionPolicy.liveCutoff(now: now)
        if let first = compositeTempHistoryBuffer.first, first.timestamp < cutoff {
            if let idx = compositeTempHistoryBuffer.firstIndex(where: { $0.timestamp >= cutoff }) {
                if idx >= Self.historyBufferPruningThreshold {
                    compositeTempHistoryBuffer.removeSubrange(0..<idx)
                }
            } else {
                compositeTempHistoryBuffer.removeAll(keepingCapacity: true)
            }
        }
        if let first = maximumTempHistoryBuffer.first, first.timestamp < cutoff {
            if let idx = maximumTempHistoryBuffer.firstIndex(where: { $0.timestamp >= cutoff }) {
                if idx >= Self.historyBufferPruningThreshold {
                    maximumTempHistoryBuffer.removeSubrange(0..<idx)
                }
            } else {
                maximumTempHistoryBuffer.removeAll(keepingCapacity: true)
            }
        }

        refreshHardwareCalibration(now: Date())
        if isDashboardVisible {
            publishHistoryForDashboard()
        }
        // Authorization or telemetry can recover after the launch evaluation.
        // The committed power selection prevents this retry from replacing a
        // later manual choice on every poll.
        if isConnected && !isScreenAsleep { evaluateAutoPowerSwitch() }
    }

    /// The on-disk history is already bounded to the retention window, but the
    /// in-memory copy used by the dashboard used to grow for the entire app
    /// lifetime. Trim it periodically so a long-running menu-bar process keeps
    /// a predictable memory footprint even while a fan is actively controlled.
    private func trimPersistedHistoryIfNeeded(now: Date) {
        guard now.timeIntervalSince(lastPersistedHistoryTrim) >= 60 else { return }
        lastPersistedHistoryTrim = now
        ThermalHistoryRetentionPolicy.trimDashboardHistory(
            &persistedCompositeHistory, timestamp: \.timestamp, now: now
        )
        ThermalHistoryRetentionPolicy.trimDashboardHistory(
            &persistedMaximumHistory, timestamp: \.timestamp, now: now
        )
        ThermalHistoryRetentionPolicy.trimDashboardHistory(
            &persistedActualRPMHistory, timestamp: \.timestamp, now: now
        )
        ThermalHistoryRetentionPolicy.trimDashboardHistory(
            &persistedTargetRPMHistory, timestamp: \.timestamp, now: now
        )
    }

    private func publishHistoryForDashboard(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastHistoryPublication) >= 8 else { return }
        lastHistoryPublication = now
        let cutoff = ThermalHistoryRetentionPolicy.dashboardCutoff(now: now)

        let liveStart = [
            compositeTempHistoryBuffer.first(where: { $0.timestamp >= cutoff })?.timestamp,
            maximumTempHistoryBuffer.first(where: { $0.timestamp >= cutoff })?.timestamp
        ].compactMap { $0 }.min() ?? .distantFuture
        let persistedComposite = persistedCompositeHistory.filter {
            $0.timestamp >= cutoff && $0.timestamp < liveStart
        }
        let persistedMaximum = persistedMaximumHistory.filter {
            $0.timestamp >= cutoff && $0.timestamp < liveStart
        }
        let liveComposite: [TemperatureDataPoint]
        if let first = compositeTempHistoryBuffer.first, first.timestamp >= cutoff {
            liveComposite = compositeTempHistoryBuffer
        } else {
            liveComposite = compositeTempHistoryBuffer.filter { $0.timestamp >= cutoff }
        }
        let liveMaximum: [TemperatureDataPoint]
        if let first = maximumTempHistoryBuffer.first, first.timestamp >= cutoff {
            liveMaximum = maximumTempHistoryBuffer
        } else {
            liveMaximum = maximumTempHistoryBuffer.filter { $0.timestamp >= cutoff }
        }
        let composite = ThermalHistoryDownsampler.preservingExtrema(
            persistedComposite + liveComposite
        )
        let maximum = ThermalHistoryDownsampler.preservingExtrema(
            persistedMaximum + liveMaximum
        )
        compositeTempHistory = composite
        maximumTempHistory = maximum
        peakHistoricalTemperature = maximum.map(\.temperature).max() ?? maxTemperature
        temperatureHistory = (composite + maximum).sorted {
            if $0.timestamp == $1.timestamp { return $0.sensorId < $1.sensorId }
            return $0.timestamp < $1.timestamp
        }
        actualRPMHistory = FanRPMHistoryDownsampler.preservingExtrema(
            persistedActualRPMHistory.filter { $0.timestamp >= cutoff },
            maximumPointsPerSeries: 720
        )
        targetRPMHistory = FanRPMHistoryDownsampler.preservingExtrema(
            persistedTargetRPMHistory.filter { $0.timestamp >= cutoff },
            maximumPointsPerSeries: 720
        )
    }

    private func loadPersistentHistory() async {
        do {
            let records = try await persistentHistory.recentRecords(
                since: Date().addingTimeInterval(-HistoricalThermalContextBuffer.retentionInterval),
                limit: HistoricalThermalContextBuffer.maximumSampleCount,
                maximumBytes: 16 * 1024 * 1024
            )
            guard !Task.isCancelled else { return }
            let loadedAt = Date()
            historicalContextBuffer.merge(records: records, now: loadedAt)
            refreshHardwareCalibration(now: loadedAt, force: true)
            // Learning keeps bounded, full-resolution observations. Charts
            // retain their shorter display window and extrema reduction.
            let chartCutoff = ThermalHistoryRetentionPolicy.dashboardCutoff(now: loadedAt)
            let chartRecords = records.filter { $0.timestamp >= chartCutoff && $0.timestamp <= loadedAt }
            let loadedComposite = chartRecords.map {
                TemperatureDataPoint(
                    timestamp: $0.timestamp,
                    sensorId: ThermalHistorySeriesID.composite,
                    temperature: $0.composite
                )
            }
            let loadedMaximum = chartRecords.map {
                TemperatureDataPoint(
                    timestamp: $0.timestamp,
                    sensorId: ThermalHistorySeriesID.maximum,
                    temperature: $0.maximum
                )
            }
            let loadedActualRPM = chartRecords.compactMap { record -> FanRPMDataPoint? in
                guard let rpm = record.averageActualRPM else { return nil }
                return FanRPMDataPoint(timestamp: record.timestamp, seriesID: "rpm.actual", rpm: rpm)
            }
            let loadedTargetRPM = chartRecords.compactMap { record -> FanRPMDataPoint? in
                guard let rpm = record.averageTargetRPM else { return nil }
                return FanRPMDataPoint(timestamp: record.timestamp, seriesID: "rpm.target", rpm: rpm)
            }
            persistedCompositeHistory = ThermalHistoryDownsampler.preservingExtrema(
                loadedComposite + persistedCompositeHistory,
                maximumPointsPerSeries: 720
            )
            persistedMaximumHistory = ThermalHistoryDownsampler.preservingExtrema(
                loadedMaximum + persistedMaximumHistory,
                maximumPointsPerSeries: 720
            )
            persistedActualRPMHistory = FanRPMHistoryDownsampler.preservingExtrema(
                loadedActualRPM + persistedActualRPMHistory,
                maximumPointsPerSeries: 720
            )
            persistedTargetRPMHistory = FanRPMHistoryDownsampler.preservingExtrema(
                loadedTargetRPM + persistedTargetRPMHistory,
                maximumPointsPerSeries: 720
            )
            if isDashboardVisible {
                publishHistoryForDashboard(force: true)
            }
            AppLogger.monitor.info(
                "Loaded \(records.count) persisted thermal samples; p95=\(self.historicalThermalContext.percentile95) °C"
            )
        } catch {
            AppLogger.monitor.error("Could not load thermal history: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Returns false when this cycle must not perform any fan-control writes.
    private func updateRealData(isFanTestRead: Bool = false) async -> Bool {
        let now = Date()
        let generation = controlLifecycle.generation
        let fanIndices = fans.map(\.id)
        let targetSensorIds = sensorIDsForCurrentPoll(now: now)

        let state = await smc.readSystemState(fanIndices: fanIndices, sensorIds: targetSensorIds)
        guard !Task.isCancelled, !isSystemSleeping,
              generation == controlLifecycle.generation else { return false }
        let fanRPMs = state.fanRPMs
        lastFanRPMReadings = Dictionary(uniqueKeysWithValues: fanIndices.enumerated().compactMap { index, id in
            guard index < fanRPMs.count,
                  let fan = fans.first(where: { $0.id == id }),
                  let rpm = FanDiagnosticPolicy.validatedRPM(fanRPMs[index], maximumRPM: fan.maximumRPM) else {
                return nil
            }
            return (id, rpm)
        })
        var sensorTemps = state.sensorTemps
        if var simulator = faultSimulator {
            sensorTemps = simulator.transform(
                sensorIDs: targetSensorIds,
                categoriesByID: Dictionary(uniqueKeysWithValues: sensors.map { ($0.id, $0.category) }),
                values: sensorTemps
            )
            faultSimulator = simulator
        }
        let successfulTemperatureReads =
            ThermalTelemetryFreshnessPolicy.validTemperatureReadCount(sensorTemps)
        let hasControlledFans = fans.contains {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }

        let previousStaleSensorIDs = staleSensorIDs
        for (index, sensorID) in targetSensorIds.enumerated() {
            let value = index < sensorTemps.count ? sensorTemps[index] : nil
            if let value,
               value.isFinite,
               ThermalSignalPolicy.validTemperatureRange.contains(value) {
                sensorLastSuccessfulReadDates[sensorID] = now
                sensorConsecutiveReadFailures[sensorID] = 0
            } else {
                sensorConsecutiveReadFailures[sensorID, default: 0] += 1
            }
        }

        var shouldEnterThermalFailSafe = false
        if !targetSensorIds.isEmpty {
            if successfulTemperatureReads > 0 {
                consecutiveTemperatureReadFailures = 0
                lastSuccessfulTemperatureReadDate = now
            } else {
                consecutiveTemperatureReadFailures += 1
                // Force a complete retry rather than waiting for the normal
                // full-sensor cadence after a failed batch.
                lastFullSensorRead = .distantPast
                AppLogger.smc.error(
                    "Temperature batch returned no valid values (failure \(self.consecutiveTemperatureReadFailures))"
                )
            }

            let wasFresh = isThermalTelemetryFresh
            let freshness = refreshCriticalSensorFreshness(now: now)
            if !freshness.hasFreshControlSignal {
                lastFullSensorRead = .distantPast
                if wasFresh { invalidateThermalStatusSnapshot() }
                shouldEnterThermalFailSafe = hasControlledFans
                if !freshness.staleRequiredCategories.isEmpty {
                    let categories = freshness.staleRequiredCategories
                        .map(\.rawValue)
                        .sorted()
                        .joined(separator: ",")
                    AppLogger.smc.error(
                        "Critical thermal categories stale: \(categories, privacy: .public)"
                    )
                }
            } else if !wasFresh {
                AppLogger.smc.notice("Valid critical temperature telemetry recovered")
                if controlErrorMessage == Self.staleThermalTelemetryMessage {
                    controlErrorMessage = nil
                }
            }
        }

        let attemptedReads = fanIndices.count + targetSensorIds.count
        if attemptedReads > 0 && state.successfulReads == 0 {
            consecutiveSMCReadFailures += 1
            AppLogger.smc.error("SMC batch returned no values (failure \(self.consecutiveSMCReadFailures))")
            if shouldEnterThermalFailSafe {
                await enterThermalTelemetryFailSafe(waitForFanTest: !isFanTestRead)
            }
            if consecutiveSMCReadFailures >= 3 {
                let wasSMCConnected = isConnected
                await smc.close()
                isConnected = false
                isReadOnlyTelemetryConnected = false
                reportedFanCount = nil
                isThermalTelemetryFresh = false
                // A failed IOHID batch must not turn into an AppleSMC open
                // attempt on every telemetry tick. Keep its normal backoff.
                lastConnectionAttempt = wasSMCConnected ? Date.distantPast : Date()
                forceControlReconciliation = true
                AppLogger.smc.fault("SMC connection invalidated after repeated empty reads")
            }
            return false
        }
        consecutiveSMCReadFailures = 0

        if shouldEnterThermalFailSafe {
            await enterThermalTelemetryFailSafe(waitForFanTest: !isFanTestRead)
            return false
        }

        var updatedFans = fans
        var didUpdateFans = false
        for i in updatedFans.indices {
            if i < fanRPMs.count,
               let rpm = fanRPMs[i],
               rpm.isFinite,
               rpm >= 0,
               TelemetryPublicationPolicy.shouldPublishFanRPM(
                   previous: updatedFans[i].actualRPM,
                   next: rpm,
                   maximumRPM: updatedFans[i].maximumRPM
               ) {
                updatedFans[i].actualRPM = rpm
                didUpdateFans = true
            }
        }
        if didUpdateFans {
            fans = updatedFans
        }

        // Update only the sensors we actually polled
        var updatedSensors = sensors
        var didUpdateSensors = false
        let sensorIndices = Dictionary(
            uniqueKeysWithValues: updatedSensors.indices.map { (updatedSensors[$0].id, $0) }
        )
        for (idx, id) in targetSensorIds.enumerated() {
            if idx < sensorTemps.count,
               let temp = sensorTemps[idx],
               temp.isFinite,
               ThermalSignalPolicy.validTemperatureRange.contains(temp),
               let sensorIndex = sensorIndices[id],
               TelemetryPublicationPolicy.shouldPublishTemperature(
                   previous: updatedSensors[sensorIndex].temperature,
                   next: temp
               ) {
                updatedSensors[sensorIndex].temperature = temp
                didUpdateSensors = true
            }
        }
        if didUpdateSensors {
            sensors = updatedSensors
        }
        if didUpdateSensors || previousStaleSensorIDs != staleSensorIDs {
            recalculateDerivedThermalMetrics()
        }
        return isThermalTelemetryFresh
    }

    @discardableResult
    private func refreshCriticalSensorFreshness(now: Date) -> CriticalSensorFreshnessAssessment {
        let assessment = CriticalSensorFreshnessPolicy.assess(
            sensors: sensors,
            lastSuccessfulReadByID: sensorLastSuccessfulReadDates,
            consecutiveFailuresByID: sensorConsecutiveReadFailures,
            now: now,
            hasControlledFans: fans.contains {
                FanControlModePolicy.requiresActiveControl($0.mode)
            }
        )
        if staleSensorIDs != assessment.staleSensorIDs {
            staleSensorIDs = assessment.staleSensorIDs
        }
        isThermalTelemetryFresh = assessment.hasFreshControlSignal
        return assessment
    }

    var freshSensors: [TemperatureSensor] {
        sensors.filter { !staleSensorIDs.contains($0.id) }
    }

    func isSensorFresh(_ sensorID: String) -> Bool {
        !staleSensorIDs.contains(sensorID)
    }

    /// Stops all app-owned fan control when temperature—not merely RPM—has
    /// gone stale. The helper reset is authoritative; the local transition to
    /// Auto also prevents any later stage of this poll from writing a target.
    func enterThermalTelemetryFailSafe(waitForFanTest: Bool = true) async {
        isThermalTelemetryFresh = false
        guard !isThermalTelemetryHandoffInProgress else { return }
        guard fans.contains(where: {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }) || !fanControlTasks.isEmpty || isFanTestRunning || isAutomaticRecoveryPending else { return }
        isThermalTelemetryHandoffInProgress = true
        defer { isThermalTelemetryHandoffInProgress = false }
        let pendingTransactions = Array(fanControlTasks.values)
        let pendingDiagnostic = waitForFanTest ? fanTestTask : nil
        invalidateControlSession()
        isAutomaticRecoveryPending = true
        currentQuickPreset = nil
        for index in fans.indices {
            fans[index].mode = .auto
            fans[index].targetRPM = nil
        }
        activeDecision = nil
        lastWrittenSMCTargets.removeAll()
        controlEvaluator.recordSafetyIntervention(at: Date())
        publishControlEvaluationIfNeeded(now: Date(), force: true)
        AppLogger.smc.fault(
            "Temperature telemetry expired while fan control was active; returning all fans to Automatic"
        )

        // A delayed manual transaction must finish before the final reset.
        // A diagnostic calling from its own read does not await itself; its
        // cancelled task runs its normal release immediately after this read.
        for transaction in pendingTransactions { await transaction.value }
        await pendingDiagnostic?.value
        let helperConfirmedReset = await releaseHardwareFanControl()
        isAutomaticRecoveryPending = !helperConfirmedReset
        if !helperConfirmedReset {
            AppLogger.helper.error(
                "Thermal-telemetry fail-safe reset was not confirmed; automatic recovery remains pending"
            )
        }
        currentQuickPreset = helperConfirmedReset && !fans.isEmpty ? .macOSAuto : nil
        forceControlReconciliation = true
        controlErrorMessage = helperConfirmedReset
            ? Self.staleThermalTelemetryMessage : Self.automaticRecoveryPendingMessage
        updateTimerInterval()
    }

    private func sensorIDsForCurrentPoll(now: Date) -> [String] {
        let hasControlledFans = fans.contains {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }
        let readAll = SensorPollingPolicy.shouldReadAllSensors(
            isDashboardVisible: isDashboardVisible,
            isMenuBarVisible: isMenuBarVisible,
            isUnderSystemThermalPressure: isUnderSystemThermalPressure,
            hasControlledFans: hasControlledFans,
            secondsSinceFullRefresh: now.timeIntervalSince(lastFullSensorRead)
        )
        if readAll {
            lastFullSensorRead = now
            return sensors.map(\.id)
        }

        let budget = SensorPollingPolicy.backgroundBudget(hasControlledFans: hasControlledFans)
        let hottestSensorID = sensors
            .filter { $0.temperature.isFinite }
            .max(by: { $0.temperature < $1.temperature })?.id
        let selectedSensorID = selectedMenuBarSensorId
        let currentStaleSensorIDs = staleSensorIDs
        let prioritizedSensors = sensors.map { sensor -> (sensor: TemperatureSensor, priority: Double) in
            var value = sensor.temperature.isFinite ? sensor.temperature : -1_000.0
            if currentStaleSensorIDs.contains(sensor.id) { value += 2_000 }
            if sensor.id == hottestSensorID { value += 1_000 }
            if sensor.id == selectedSensorID { value += 900 }
            switch sensor.category {
            case .cpu: value += 700
            case .gpu: value += 600
            case .battery: value += 400
            case .memory: value += 300
            case .ssd: value += 250
            case .ambient, .other: break
            }
            return (sensor, value)
        }
        return prioritizedSensors.sorted {
            if $0.priority == $1.priority { return $0.sensor.id < $1.sensor.id }
            return $0.priority > $1.priority
        }
        .prefix(budget)
        .map(\.sensor.id)
    }

    private func renewAndReconcileControlLease() async {
        let generation = controlLifecycle.generation
        guard !Task.isCancelled, controlLifecycle.allowsActiveControl else { return }
        guard helperAvailable else {
            await recoverHelperIfNeeded()
            return
        }
        let desiredManualIndices = Set(fans.filter {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }.map(\.id))
        AppLogger.monitor.debug("Renewing control lease for \(desiredManualIndices.count) manual fan(s)")

        let leaseStatus = await privilegedWriter.heartbeat(
            controlledFanCount: desiredManualIndices.count
        )
        guard !Task.isCancelled,
              controlLifecycle.acceptsCompletion(from: generation) else { return }
        guard let status = leaseStatus else {
            // When all fans are in auto mode, a heartbeat timeout is harmless:
            // macOS already owns fan control. Only surface the error to the
            // user when they actually have fans under manual/smart control.
            if desiredManualIndices.isEmpty {
                AppLogger.monitor.debug("Ignoring an idle control heartbeat timeout")
            } else {
                AppLogger.monitor.error("Control heartbeat timed out while manual control was active")
                reportControlFailure()
            }
            // A registered service can still be stale after an app update or
            // launchd restart. Mark it unavailable and use a bounded recovery
            // attempt on a later poll so the UI cannot claim that RPM writes
            // are ready while the XPC peer is unreachable.
            helperAvailable = false
            isWriteRestricted = true
            return
        }

        if status.powerTransitionSafetyActive {
            AppLogger.monitor.notice(
                "Privileged helper is suppressing SMC writes for another \(status.powerTransitionSafetyRemainingSeconds)s"
            )
            adoptHelperPowerTransitionSafetyWindow(
                remainingSeconds: status.powerTransitionSafetyRemainingSeconds
            )
            return
        }

        isAutomaticRecoveryPending = status.automaticRecoveryPending
        if status.automaticRecoveryPending {
            forceControlReconciliation = true
            controlErrorMessage = Self.automaticRecoveryPendingMessage
            return
        }
        if controlErrorMessage == Self.automaticRecoveryPendingMessage {
            controlErrorMessage = nil
        }

        let helperIndices = Set(status.manualFanIndices)
        if lastHelperControlGeneration != status.controlGeneration ||
            helperIndices != desiredManualIndices {
            forceControlReconciliation = true
        }
        lastHelperControlGeneration = status.controlGeneration

        // The observation owns its explicit target transaction. Renew its
        // safety lease without replacing that target with a resumption ramp.
        if isFanTestRunning { return }

        // Mode changes are applied asynchronously. Their desired indices are
        // already reflected in `fans`; do not queue a competing reconciliation
        // until those explicit transactions have completed.
        if !pendingFanControls.isEmpty {
            return
        }

        // A zero-count heartbeat is also meaningful: the helper uses it to
        // clear any stale manual state left by a delayed or lost Auto reply.
        if desiredManualIndices.isEmpty {
            forceControlReconciliation = false
            lastWrittenSMCTargets.removeAll()
            reportControlSuccess()
            return
        }

        if !forceControlReconciliation {
            reportControlSuccess()
            return
        }
        guard isControlAttemptAllowed else { return }

        for fan in fans {
            guard isCurrentControlOperation(generation) else { return }
            // The array is a value snapshot. A user selecting Automatic on
            // another fan during the previous await invalidates that entry.
            guard let currentFan = fans.first(where: { $0.id == fan.id }),
                  currentFan.mode == fan.mode,
                  !pendingFanControls.contains(fan.id) else {
                forceControlReconciliation = true
                return
            }
            let manual = FanControlModePolicy.requiresActiveControl(fan.mode)
            // Resume from measured hardware speed after a hand-off. The desired
            // target stays intact and the polling ramp approaches it afterward.
            let target = FanControlResumptionPolicy.initialTarget(
                fan: currentFan,
                controlTemperature: ThermalSignalPolicy.controlTemperature(
                    composite: compositeTemperature,
                    maximum: maxTemperature
                )
            )
            let success = await writeSMCFanState(
                fanIndex: fan.id,
                manual: manual,
                targetRPM: target
            )
            guard isCurrentControlOperation(generation) else { return }
            guard success else {
                reportControlFailure()
                return
            }
            if manual, let target {
                lastWrittenSMCTargets[fan.id] = target
            } else {
                lastWrittenSMCTargets[fan.id] = nil
            }
        }

        forceControlReconciliation = false
        reportControlSuccess()
    }

    func applyPendingShortcutAction(defaults: UserDefaults = .standard) {
        if FanAutomationBridge.discardExpiredRequest(defaults: defaults) { return }
        if let rawProfileID = defaults.string(
            forKey: FanAutomationBridge.pendingProfileIDKey
        ) {
            guard let profileID = UUID(uuidString: rawProfileID),
                  let profile = (profileStore.adaptiveProfiles + profileStore.fixedSpeedProfiles)
                    .first(where: { $0.id == profileID }) else {
                defaults.removeObject(forKey: FanAutomationBridge.pendingProfileIDKey)
                AppLogger.monitor.error("Shortcut requested an unavailable fan profile")
                controlErrorMessage = "El perfil solicitado por Atajos ya no está disponible."
                return
            }
            guard activateProfile(profile) else { return }
            defaults.removeObject(forKey: FanAutomationBridge.pendingProfileIDKey)
            return
        }

        guard let raw = defaults.string(
            forKey: FanAutomationBridge.pendingActionKey
        ) else { return }
        guard let action = FanAutomationAction(rawValue: raw) else {
            defaults.removeObject(forKey: FanAutomationBridge.pendingActionKey)
            AppLogger.monitor.error("Shortcut requested an unknown fan action")
            controlErrorMessage = "La acción solicitada por Atajos no es compatible."
            return
        }
        if action == .automatic && !fans.isEmpty && !isFanTestRunning && !isAutomaticRecoveryPending &&
            pendingFanControls.isEmpty && fans.allSatisfy({ $0.mode == .auto }) {
            defaults.removeObject(forKey: FanAutomationBridge.pendingActionKey)
            return
        }
        let accepted: Bool
        switch action {
        case .automatic:
            accepted = activateQuickPreset(.macOSAuto)
        case .intelligent:
            accepted = activateSmartMode()
        case .silent, .balanced:
            // Legacy shortcut aliases now resolve to the unified Intelligent
            // controller; acoustic and performance balance is continuous.
            accepted = activateSmartMode()
        case .maximum:
            accepted = activateFanGroup(mode: .manual, profile: nil, forceMaximumRPM: true)
        }
        if accepted { defaults.removeObject(forKey: FanAutomationBridge.pendingActionKey) }
    }

    private func recoverHelperIfNeeded() async {
        guard !previewMode,
              !isInstallingHelper, !isRemovingHelper,
              hasAcceptedCurrentAgreement,
              SMCHelperService.isInstalled,
              Date().timeIntervalSince(lastHelperRecoveryAttempt) >= 10 else {
            return
        }
        lastHelperRecoveryAttempt = Date()
        let responsive = await SMCHelperService.installHelper(
            openSystemSettingsIfNeeded: false
        )
        helperAvailable = responsive
        isWriteRestricted = !responsive
        if responsive {
            forceControlReconciliation = true
            controlErrorMessage = nil
            AppLogger.helper.notice("Privileged helper recovered after an XPC interruption")
        }
    }

    private func publishThermalStatusSnapshot(now: Date) {
        guard isThermalTelemetryFresh,
              let telemetryDate = lastSuccessfulTemperatureReadDate else { return }

        let unifiedMode = MenuBarPresentationPolicy.unifiedMode(in: fans)
        let snapshot = ThermalStatusSnapshot(
            timestamp: telemetryDate,
            compositeTemperature: compositeTemperature,
            maximumTemperature: maxTemperature,
            actualFanRPMs: fans.map(\.actualRPM),
            mode: unifiedMode,
            profileName: FanRuntimePresentationPolicy.profileName(
                mode: unifiedMode, selectedProfileName: profileStore.selectedProfile?.name, hasFans: !fans.isEmpty
            )
        )
        guard ThermalStatusPolicy.shouldPublish(
            previous: lastPublishedThermalStatusSnapshot,
            next: snapshot,
            now: now
        ) else { return }

        do {
            let data = try JSONEncoder().encode(snapshot)
            UserDefaults.standard.set(data, forKey: FanAutomationBridge.thermalStatusSnapshotKey)
            lastPublishedThermalStatusSnapshot = snapshot
            SystemIntegrationPublisher.publish(
                snapshot: snapshot,
                profiles: profileStore.adaptiveProfiles + profileStore.fixedSpeedProfiles,
                controlAuthorized: canControlFans && hasAcceptedCurrentAgreement
            )
        } catch {
            AppLogger.monitor.error(
                "Could not publish thermal status for Shortcuts: \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    private func invalidateThermalStatusSnapshot() {
        SystemIntegrationPublisher.invalidate()
        UserDefaults.standard.removeObject(
            forKey: FanAutomationBridge.thermalStatusSnapshotKey
        )
        lastPublishedThermalStatusSnapshot = nil
    }

    /// Refreshes the short-horizon model before choosing RPM. Active control
    /// uses at most 30 recent points per poll; background monitoring keeps the
    /// previous eight-cycle cadence to avoid turning prediction into workload.
    private func refreshThermalForecastForControl(now: Date) {
        forecastUpdateCounter += 1
        let hasControlledFans = fans.contains {
            FanControlModePolicy.requiresActiveControl($0.mode)
        }
        let shouldRefresh = hasControlledFans ||
            isDashboardVisible ||
            isMenuBarVisible ||
            isUnderSystemThermalPressure ||
            forecastUpdateCounter >= 8
        guard shouldRefresh else { return }

        let currentMaximum = ThermalSignalPolicy.controlTemperature(
            composite: compositeTemperature,
            maximum: maxTemperature
        )
        var recent = maximumTempHistoryBuffer.suffix(29).map {
            (date: $0.timestamp, temperature: $0.temperature)
        }
        recent.append((date: now, temperature: currentMaximum))
        forecast.update(history: recent, now: now)
        forecastUpdateCounter = 0
    }

    private func refreshHardwareCalibration(now: Date, force: Bool = false) {
        guard force || now < lastCalibrationRefresh || now.timeIntervalSince(lastCalibrationRefresh) >= 60 else { return }
        lastCalibrationRefresh = now
        let context = historicalContextBuffer.context(now: now)
        if historicalThermalContext != context {
            historicalThermalContext = context
        }
        let updated = MacModelThermalCalibrationPolicy.profile(
            modelIdentifier: macModelIdentifier,
            fanCount: fans.count,
            historicalRiskScore: historicalThermalContext.riskScore,
            ambientOffset: ambientCalibrator.ambientOffset
        )
        if hardwareCalibration != updated {
            hardwareCalibration = updated
        }
    }

    private func recordControlEvaluation(now: Date) {
        guard isThermalTelemetryFresh, !fans.isEmpty, pendingFanControls.isEmpty,
              !isAutomaticRecoveryPending, !isThermalTelemetryHandoffInProgress,
              !isSystemThermalHandoffInProgress else { return }
        let controlledFans = fans.filter { FanControlModePolicy.requiresActiveControl($0.mode) }
        // Evaluate commands acknowledged by the helper, including thermal
        // protection and ramping, rather than the user's requested speed.
        let activeTargets = controlledFans.compactMap { lastWrittenSMCTargets[$0.id] }
        guard activeTargets.count == controlledFans.count else { return }
        let evaluatedFans = controlledFans.isEmpty ? fans : controlledFans
        let temperature = ThermalSignalPolicy.controlTemperature(
            composite: compositeTemperature,
            maximum: maxTemperature
        )
        let shadowTargets = evaluatedFans.map { fan in
            ShadowControlPolicy.targetRPM(
                temperature: temperature,
                slopePerMinute: forecast.slopePerMinute,
                forecastConfidence: forecast.r2,
                isHeavyWorkload: processMonitor.heavyProcessDetected || processMonitor.gpuWorkloadEvidence,
                fan: fan,
                calibration: hardwareCalibration
            )
        }
        guard !shadowTargets.isEmpty else { return }
        let shadowTarget = shadowTargets.reduce(0, +) / Double(shadowTargets.count)
        let activeTarget = activeTargets.isEmpty
            ? shadowTarget
            : activeTargets.reduce(0, +) / Double(activeTargets.count)
        let reliablePrediction = forecast.r2 >= 0.50 ? forecast.temp30s : nil

        controlEvaluator.record(
            timestamp: now,
            temperature: temperature,
            activeTargetRPM: activeTarget,
            shadowTargetRPM: shadowTarget,
            predictedTemperature30s: reliablePrediction
        )

        var latchSummary = controlEvaluator.summary
        if controlledFans.isEmpty {
            latchSummary.recommendsConservativeFallback = false
        }
        let previousFallback = isAdaptiveSafetyFallbackActive
        let updatedFallback = modelSafetyFallbackLatch.update(summary: latchSummary, now: now)
        if previousFallback != updatedFallback {
            isAdaptiveSafetyFallbackActive = updatedFallback
            for controller in aiControllers.values {
                controller.resetForFallback()
            }
            if updatedFallback {
                AppLogger.learning.fault(
                    "Controller evaluation isolated predictive adjustments; conservative fallback enabled"
                )
            } else {
                AppLogger.learning.notice(
                    "Controller evaluation recovered; predictive adjustments re-enabled"
                )
            }
        }
        publishControlEvaluationIfNeeded(now: now, force: previousFallback != updatedFallback)
    }

    private func publishControlEvaluationIfNeeded(now: Date, force: Bool = false) {
        guard force || now.timeIntervalSince(lastEvaluationPublication) >= 30 else { return }
        lastEvaluationPublication = now
        controlEvaluationSummary = controlEvaluator.summary

        if now.timeIntervalSince(lastEvaluationPersistence) >= 5 * 60,
           let data = try? JSONEncoder().encode(controlEvaluator.summary) {
            lastEvaluationPersistence = now
            UserDefaults.standard.set(data, forKey: "controlEvaluationV4")
        }
    }

    private func applySmartControlIfNeeded() async {
        guard isThermalTelemetryFresh else { return }

        let hasSmartOrGamerFans = fans.contains(where: {
            FanControlModePolicy.usesAdaptiveTarget($0.mode)
        })
        if !hasSmartOrGamerFans, activeDecision != nil {
            activeDecision = nil
        }

        let now = Date()
        let currentTemp = ThermalSignalPolicy.controlTemperature(
            composite: compositeTemperature,
            maximum: maxTemperature
        )
        // Thermal inertia reflects heatsink mass; dampens transient 1-second silicon spikes
        let smoothedControlTemp = thermalInertiaFilter.update(rawTemperature: currentTemp)
        refreshHardwareCalibration(now: now)
        let trajectory = ThermalTrajectoryPolicy.assess(
            currentTemperature: currentTemp,
            predictedTemperature30s: forecast.temp30s,
            slopePerMinute: forecast.slopePerMinute,
            confidence: forecast.r2
        )
        let reliableThermalSlopePerSecond = trajectory.confidence >= 0.50
            ? trajectory.slopePerMinute / 60
            : 0
        let currentCPUTemperature = categoryTemperatureRepresentatives[.cpu]
        let currentGPUTemperature = categoryTemperatureRepresentatives[.gpu]
        let isHeavy    = processMonitor.heavyProcessDetected
        let onBattery  = powerState.shouldOptimizeForBattery
        let profileFraction = profileStore.targetFraction(
            sensors: freshSensors,
            compositeTemperature: compositeTemperature > 0 ? compositeTemperature : smoothedControlTemp
        )
        let primarySmartFanID = fans.first(where: {
            FanControlModePolicy.usesAdaptiveTarget($0.mode)
        })?.id
        let isGamerModeActive = fans.contains(where: { $0.mode == .gamer }) ||
            (fans.contains(where: { $0.mode == .smart }) &&
             (processMonitor.isGamingProcessActive ||
              processMonitor.isShaderCompilerActive ||
              (learningEngine.isEnabled && learningEngine.neuralBrain.currentWorkload?.category == .gaming3D)))

        if processMonitor.isShaderCompilerActive {
            learningEngine.forceShaderPreRamp(
                minRPM: fans.first?.minimumRPM ?? 0,
                maxRPM: fans.first?.maximumRPM ?? 0
            )
        }

        // ════════════════════════════════════════════════════════════════
        // v2.0 — INTEGRACIÓN CON MOTOR DE APRENDIZAJE ADAPTATIVO
        // ════════════════════════════════════════════════════════════════
        learningEngine.update(
            activeBundleIDs: processMonitor.allActiveBundleIDs,
            appNames:        processMonitor.activeAppNames,
            currentTemp:     currentTemp,
            currentRPM:      fans.first?.actualRPM ?? 0,
            minRPM:          fans.first?.minimumRPM ?? 0,
            maxRPM:          fans.first?.maximumRPM ?? 0,
            isOnBattery:     powerState.isOnBattery,
            isControllerActive: hasSmartOrGamerFans && canControlFans && isControlAttemptAllowed,
            cpuTemperature: currentCPUTemperature,
            gpuTemperature: currentGPUTemperature,
            thermalSlopePerSecond: reliableThermalSlopePerSecond,
            workloadCPUFraction: processMonitor.activeWorkloadCPUFraction,
            maxProcessRSSMB: processMonitor.maximumProcessRSSMB,
            gpuWorkloadEvidence: processMonitor.gpuWorkloadEvidence
        )

        // Learning and workload classification remain useful in read-only or
        // Automatic mode. Hardware decisions below still require every control
        // authorization and freshness gate.
        guard canControlFans && isControlAttemptAllowed else { return }

        // ════════════════════════════════════════════════════════════════
        // v2.1 — PRESUPUESTO TÉRMICO Y COMPENSACIÓN AMBIENTAL
        // ════════════════════════════════════════════════════════════════
        let budget: ThermalBudget
        if isUnderSystemThermalPressure {
            budget = ThermalBudget(
                comfortTempOffset: -3.0,
                maxRPMFraction: 1.0,
                preRampFraction: 1.0,
                description: "Presión térmica del sistema — enfriamiento prioritario",
                icon: "thermometer.high"
            )
        } else if powerState.isOnBattery || powerState.isLowPowerModeEnabled {
            budget = ThermalBudgetManager.calculate(
                batteryLevel: Double(powerState.batteryLevel ?? 100) / 100.0,
                isOnExternalPower: powerState.isPowerSourceKnown && !powerState.isOnBattery && !powerState.isLowPowerModeEnabled,
                currentTemp:  currentTemp
            )
        } else {
            if currentTemp >= 88.0 {
                budget = ThermalBudgetManager.calculate(
                    batteryLevel: Double(powerState.batteryLevel ?? 100) / 100.0,
                    isOnExternalPower: powerState.isPowerSourceKnown && !powerState.isOnBattery,
                    currentTemp:  currentTemp
                )
            } else {
                budget = ThermalBudget(
                    comfortTempOffset: 0.0,
                    maxRPMFraction:    1.00,
                    preRampFraction:   1.00,
                    description:       "Corriente alterna — total",
                    icon:              "bolt.fill"
                )
            }
        }

        for i in 0..<fans.count {
            guard FanControlModePolicy.usesAdaptiveTarget(fans[i].mode) else { continue }
            let fanID = fans[i].id

            let fanRawTemp: Double
            switch fans[i].thermalSourceBinding {
            case .hotspot:
                fanRawTemp = currentTemp
            case .cpu:
                fanRawTemp = currentCPUTemperature ?? currentTemp
            case .gpu:
                fanRawTemp = currentGPUTemperature ?? currentTemp
            case .composite:
                fanRawTemp = compositeTemperature > 0 ? compositeTemperature : currentTemp
            }

            var hysteresis = thermalHysteresisFilters[fanID] ?? ThermalHysteresisFilter()
            let fanControlTemp = hysteresis.update(rawTemperature: fanRawTemp)
            thermalHysteresisFilters[fanID] = hysteresis

            let controller = aiControllers[fanID] ?? {
                let c = ThermalAIController()
                aiControllers[fanID] = c
                return c
            }()
            let effectiveMax = max(
                fans[i].minimumRPM,
                fans[i].maximumRPM * budget.maxRPMFraction
            )

            // ── Aplicar ganancias PID adaptativas aprendidas ──────────────
            controller.kpBias = isAdaptiveSafetyFallbackActive ? 0 : learningEngine.kpAdjustment
            controller.kdBias = isAdaptiveSafetyFallbackActive ? 0 : learningEngine.kdAdjustment

            // ── Aplicar pre-ramp predictivo con escala de presupuesto ───
            if !isAdaptiveSafetyFallbackActive,
               let prediction = learningEngine.activePrediction,
               (prediction.shouldActNow || isGamerModeActive) {
                controller.predictedPreRampRPM = PredictiveCoolingPolicy.budgetedRPM(
                    prediction.recommendedPreRampRPM,
                    minimumRPM: fans[i].minimumRPM,
                    maximumRPM: effectiveMax,
                    budgetFraction: budget.preRampFraction
                )
                controller.predictionConfidence = max(prediction.confidence, isGamerModeActive ? 0.75 : 0.0)
            } else {
                controller.predictedPreRampRPM  = 0.0
                controller.predictionConfidence = 0.0
            }

            // ── Calcular RPM objetivo con Fuzzy-PID adaptativo y offsets ──
            let adaptiveTarget = controller.computeTargetSpeed(
                currentTemp:            fanControlTemp,
                minRPM:                 fans[i].minimumRPM,
                maxRPM:                 effectiveMax,
                isHeavyWorkloadActive:  isHeavy,
                isGamerModeActive:      isGamerModeActive,
                isOnBattery:            onBattery,
                ambientOffset:          ambientCalibrator.ambientOffset,
                comfortTempOffset:      budget.comfortTempOffset,
                coolingPreference:      coolingPreference,
                trajectoryFloorFraction: isAdaptiveSafetyFallbackActive ? 0 : trajectory.anticipatoryFloorFraction,
                trajectorySlopePerSecond: isAdaptiveSafetyFallbackActive ? 0 : reliableThermalSlopePerSecond,
                trajectoryConfidence: isAdaptiveSafetyFallbackActive ? 0 : trajectory.confidence,
                now: now
            )

            let targetRPMWithoutHistory: Double
            let effectiveProfileFraction: Double?
            if fans[i].thermalSourceBinding == .hotspot {
                effectiveProfileFraction = profileFraction
            } else if let profile = profileStore.selectedProfile,
                      let boundFraction = profile.targetFraction(for: fanControlTemp) {
                effectiveProfileFraction = boundFraction
            } else {
                effectiveProfileFraction = profileFraction
            }

            if let effectiveProfileFraction {
                let curveTarget = fans[i].minimumRPM +
                    (effectiveMax - fans[i].minimumRPM) * effectiveProfileFraction
                let isCustomProfile = profileStore.selectedProfile?.isBuiltIn == false
                let blended = isCustomProfile ? curveTarget : (curveTarget * 0.65 + adaptiveTarget * 0.35)
                let safetyFloor = ThermalHeadroom.guaranteedMinRPM(
                    temp: currentTemp,
                    minRPM: fans[i].minimumRPM,
                    maxRPM: effectiveMax
                )
                let predictiveFloor: Double
                if !isAdaptiveSafetyFallbackActive,
                   let prediction = learningEngine.activePrediction,
                   (prediction.shouldActNow || isGamerModeActive) {
                    let predictionRPM = PredictiveCoolingPolicy.clampedRPM(
                        prediction.recommendedPreRampRPM,
                        minimumRPM: fans[i].minimumRPM,
                        maximumRPM: effectiveMax
                    )
                    predictiveFloor = fans[i].minimumRPM +
                        max(0, predictionRPM - fans[i].minimumRPM) * max(prediction.confidence, isGamerModeActive ? 0.75 : 0.0)
                } else {
                    predictiveFloor = fans[i].minimumRPM
                }
                targetRPMWithoutHistory = min(max(blended, safetyFloor, predictiveFloor), effectiveMax)
            } else {
                targetRPMWithoutHistory = adaptiveTarget
            }
            let historicalFloor = (isHeavy || isGamerModeActive)
                ? fans[i].minimumRPM +
                    (effectiveMax - fans[i].minimumRPM) *
                    (0.15 * max(historicalThermalContext.riskScore, isGamerModeActive ? 0.5 : 0))
                : fans[i].minimumRPM
            let gamerFloor = isGamerModeActive
                ? min(effectiveMax, max(fans[i].minimumRPM + (effectiveMax - fans[i].minimumRPM) * 0.35, 3000.0))
                : fans[i].minimumRPM
            let uncalibratedTargetRPM = min(
                max(targetRPMWithoutHistory, historicalFloor, gamerFloor),
                effectiveMax
            )
            let rawTargetRPM = min(
                MacModelThermalCalibrationPolicy.adjustedTargetRPM(
                    uncalibratedTargetRPM,
                    fan: fans[i],
                    calibration: hardwareCalibration,
                    controlTemperature: currentTemp
                ),
                effectiveMax
            )

            // Anti-hunting governor: deadband (120 RPM) + minimum dwell time (25 s hold on decrease)
            var stabilizer = targetStabilizers[fanID] ?? TargetRPMStabilizer(deadbandRPM: 120.0, minimumDwellTime: 25.0)
            let isEmergency = currentTemp >= 90.0 || isUnderSystemThermalPressure
            let targetRPM = stabilizer.update(
                rawTarget: rawTargetRPM,
                emergencyOverride: isEmergency,
                now: now
            )
            targetStabilizers[fanID] = stabilizer

            if fans[i].targetRPM.map({ abs($0 - targetRPM) >= 30 }) ?? true {
                fans[i].targetRPM = targetRPM
            }
            let effectiveTargetRPM = fans[i].targetRPM ?? targetRPM

            if fanID == primarySmartFanID {
                let preferenceName = coolingPreference < 0.35
                    ? "silencio".localized
                    : (coolingPreference > 0.65 ? "más frío".localized : "equilibrio".localized)
                var factors = [
                    "Punto más caliente %@ °C".localized(String(format: "%.1f", currentTemp)),
                    "Perfil %@".localized("Inteligente".localized),
                    "Preferencia: %@".localized(preferenceName)
                ]
                if let workload = learningEngine.neuralBrain.currentWorkload, workload.category != .idle {
                    factors.append("🧠 IA: %@".localized(workload.category.rawValue))
                }
                if isGamerModeActive {
                    factors.append("🎮 Respuesta gaming integrada".localized)
                }
                if processMonitor.isShaderCompilerActive {
                    factors.append("⚡ Shaders Metal activos".localized)
                } else if isHeavy {
                    factors.append("Carga demandante detectada".localized)
                }
                if (isHeavy || isGamerModeActive) && historicalThermalContext.riskScore >= 0.25 {
                    factors.append("Ajuste preventivo según el historial térmico".localized)
                }
                if !isAdaptiveSafetyFallbackActive,
                   let prediction = learningEngine.activePrediction,
                   (prediction.shouldActNow || isGamerModeActive) {
                    factors.append("Predicción Neuronal %d %%".localized(Int(max(prediction.confidence, isGamerModeActive ? 0.75 : 0) * 100)))
                }
                if trajectory.isActivelyAnticipating,
                   !isAdaptiveSafetyFallbackActive,
                   let predictedTemperature = trajectory.predictedTemperature30s {
                    factors.append(
                        "Anticipación: %@ °C en 30 s (%@ °C/min)".localized(
                            String(format: "%.1f", predictedTemperature),
                            String(format: "%+.1f", trajectory.slopePerMinute)
                        )
                    )
                }
                factors.append(hardwareCalibration.explanation.localized)
                if isAdaptiveSafetyFallbackActive {
                    factors.append("Respaldo conservador: modelo predictivo temporalmente aislado".localized)
                }
                let decisionConfidence = max(
                    isAdaptiveSafetyFallbackActive ? 0.50 : (learningEngine.activePrediction?.confidence ?? 0.50),
                    trajectory.isActivelyAnticipating ? trajectory.confidence : 0.50,
                    isGamerModeActive ? 0.75 : 0.50
                )
                let updatedDecision = ThermalDecision(
                    timestamp: now,
                    summary: "Objetivo %d RPM para mantener margen térmico".localized(effectiveTargetRPM.safeInt),
                    factors: factors,
                    targetRPM: effectiveTargetRPM,
                    confidence: decisionConfidence,
                    profileName: "Inteligente"
                )
                if shouldPublishDecision(updatedDecision) {
                    activeDecision = updatedDecision
                    learningEngine.recordAppliedControl(
                        appName: learningEngine.activePrediction?.appName,
                        profileName: updatedDecision.profileName,
                        targetRPM: effectiveTargetRPM,
                        temperature: currentTemp,
                        confidence: updatedDecision.confidence
                    )
                }
            }
        }

        let adaptiveFans = fans.filter { FanControlModePolicy.usesAdaptiveTarget($0.mode) }
        let requestedTargets = Dictionary(uniqueKeysWithValues: adaptiveFans.compactMap { fan in
            fan.targetRPM.map { (fan.id, $0) }
        })
        let coordinated = MultiFanCoordinationPolicy.coordinatedTargets(
            fans: adaptiveFans,
            requestedTargets: requestedTargets,
            strength: hardwareCalibration.coordinationStrength
        )
        for (fanID, target) in coordinated {
            guard let index = fans.firstIndex(where: { $0.id == fanID }),
                  fans[index].targetRPM.map({ abs($0 - target) >= 25 }) ?? true else { continue }
            fans[index].targetRPM = target
        }
        if let primarySmartFanID,
           let coordinatedTarget = coordinated[primarySmartFanID],
           let decision = activeDecision,
           abs(decision.targetRPM - coordinatedTarget) >= 25 {
            activeDecision = ThermalDecision(
                timestamp: decision.timestamp,
                summary: "Objetivo %d RPM para mantener margen térmico".localized(coordinatedTarget.safeInt),
                factors: decision.factors,
                targetRPM: coordinatedTarget,
                confidence: decision.confidence,
                profileName: decision.profileName
            )
        }
    }

    private func shouldPublishDecision(_ updated: ThermalDecision) -> Bool {
        guard let current = activeDecision else { return true }
        let contextChanged = current.profileName != updated.profileName ||
            Array(current.factors.dropFirst()) != Array(updated.factors.dropFirst())
        return contextChanged ||
            abs(current.targetRPM - updated.targetRPM) >= 25 ||
            abs(current.confidence - updated.confidence) >= 0.05
    }

    private func applyFanRamping() async {
        guard canControlFans && isControlAttemptAllowed else { return }
        let generation = controlLifecycle.generation

        let fanIDs = fans.map(\.id)
        for fanID in fanIDs {
            guard isCurrentControlOperation(generation) else { return }
            guard let i = fans.firstIndex(where: { $0.id == fanID }) else { continue }
            guard !pendingFanControls.contains(fanID) else { continue }
            let mode = fans[i].mode

            // Explicit manual edits apply immediately. After a hand-off, resume
            // toward the retained target with the same temperature-aware ramp.
            if mode == .manual, let requestedTarget = fans[i].targetRPM {
                let protectedTarget = FanTargetSafetyPolicy.protectedManualTarget(
                    requestedRPM: requestedTarget,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: compositeTemperature,
                        maximum: maxTemperature
                    ),
                    minimumRPM: fans[i].minimumRPM,
                    maximumRPM: fans[i].maximumRPM
                )
                let rampedTarget = FanRampPolicy.nextRPM(
                    current: lastWrittenSMCTargets[fanID] ?? fans[i].controlBaselineRPM,
                    target: protectedTarget,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: compositeTemperature,
                        maximum: maxTemperature
                    ),
                    normalStepUp: maxRPMStepUp,
                    normalStepDown: maxRPMStepDown,
                    interval: activeTimerInterval
                )
                // A thermal minimum is a hard floor, including intermediate
                // steps while recovering an earlier manual target.
                let target = FanTargetSafetyPolicy.protectedManualTarget(
                    requestedRPM: rampedTarget,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: compositeTemperature,
                        maximum: maxTemperature
                    ),
                    minimumRPM: fans[i].minimumRPM,
                    maximumRPM: fans[i].maximumRPM
                )
                if lastWrittenSMCTargets[fanID] != target {
                    let success = await writeSMCSpeed(fanIndex: fanID, rpm: target)
                    guard isCurrentControlOperation(generation) else { return }
                    guard fans.first(where: { $0.id == fanID })?.mode == mode else { continue }
                    if !success {
                        reportControlFailure()
                        continue
                    }
                    lastWrittenSMCTargets[fanID] = target
                    reportControlSuccess()
                    AppLogger.monitor.debug("Manual fan \(i) target: \(target.safeInt) RPM")
                }
                continue
            }

            // 2. Determine desired target RPM for transition in Smart/Auto mode
            let desiredTarget: Double?
            if FanControlModePolicy.usesAdaptiveTarget(mode) {
                desiredTarget = fans[i].targetRPM
            } else {
                desiredTarget = nil
            }

            guard let target = desiredTarget else {
                continue
            }

            // Current ramp baseline
            let currentRamp = lastWrittenSMCTargets[fanID] ?? fans[i].actualRPM

            if abs(currentRamp - target) < 10.0 {
                // We are already at or extremely close to target
                // Set it exactly to target if we have not already written it.
                if lastWrittenSMCTargets[fanID] != target {
                    let success = await writeSMCSpeed(fanIndex: fanID, rpm: target)
                    guard isCurrentControlOperation(generation) else { return }
                    guard fans.first(where: { $0.id == fanID })?.mode == mode else { continue }
                    if !success {
                        reportControlFailure()
                        continue
                    }
                    lastWrittenSMCTargets[fanID] = target
                    reportControlSuccess()
                    AppLogger.monitor.debug("Fan \(fanID) target verified: \(target.safeInt) RPM")
                }
            } else {
                // Acoustic ramping is appropriate at normal temperatures. At
                // 95 °C or more cooling takes priority and the target is written
                // immediately; 88–95 °C uses an accelerated ramp.
                let nextRamp = FanRampPolicy.nextRPM(
                    current: currentRamp,
                    target: target,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: compositeTemperature,
                        maximum: maxTemperature
                    ),
                    normalStepUp: maxRPMStepUp,
                    normalStepDown: maxRPMStepDown,
                    interval: activeTimerInterval
                )

                // Write intermediate step to SMC
                let success = await writeSMCSpeed(fanIndex: fanID, rpm: nextRamp)
                guard isCurrentControlOperation(generation) else { return }
                guard fans.first(where: { $0.id == fanID })?.mode == mode else { continue }
                if !success {
                    reportControlFailure()
                    continue
                }

                lastWrittenSMCTargets[fanID] = nextRamp
                reportControlSuccess()
                AppLogger.monitor.debug("Ramping fan \(i) toward \(target.safeInt) RPM; wrote \(nextRamp.safeInt) RPM")
            }
        }
    }

    // MARK: - Fan Control

    @discardableResult
    private func requireFanControlAccess() -> Bool {
        guard !isAutomaticRecoveryPending else {
            controlErrorMessage = Self.automaticRecoveryPendingMessage
            return false
        }
        guard !hasUnavailableFanLimits else {
            controlErrorMessage = "Límites de RPM no disponibles".localized
            return false
        }
        guard previewMode || (!isSystemThermalSafetyActive && !isSystemThermalHandoffInProgress) else {
            controlErrorMessage = Self.criticalThermalStateMessage
            return false
        }
        guard controlLifecycle.allowsActiveControl, !isPowerTransitionSafetyActive else {
            controlErrorMessage = "Pausa de seguridad".localized
            return false
        }
        guard hasAcceptedCurrentAgreement else {
            controlErrorMessage = "Revisa y acepta el acuerdo de usuario antes de habilitar el control activo. Puedes continuar en modo de solo monitoreo."
            return false
        }
        guard isConnected else {
            controlErrorMessage = "No hay conexión con el controlador SMC. Espera unos segundos y vuelve a intentarlo."
            return false
        }
        guard isThermalTelemetryFresh else {
            controlErrorMessage = Self.staleThermalTelemetryMessage
            return false
        }
        guard helperAvailable else {
            isWriteRestricted = true
            controlErrorMessage = "Para cambiar las RPM, Ventilador necesita instalar su componente de control con autorización de administrador."
            return false
        }
        return true
    }

    private var isControlAttemptAllowed: Bool {
        Date() >= nextControlRetry
    }

    private func reportControlFailure() {
        consecutiveControlFailures += 1
        AppLogger.monitor.error("Fan control failed (consecutive failures: \(self.consecutiveControlFailures))")
        nextControlRetry = Date().addingTimeInterval(
            ControlRetryPolicy.delay(afterConsecutiveFailures: consecutiveControlFailures)
        )
        isWriteRestricted = ControlRetryPolicy.shouldShowRestrictedState(
            afterConsecutiveFailures: consecutiveControlFailures
        )
        forceControlReconciliation = true
        if !previewMode { helperAvailable = SMCHelperService.isInstalled }
        controlErrorMessage = helperAvailable
            ? "El control no respondió. Se reintentará automáticamente; mientras tanto macOS conserva el control seguro."
            : "El componente de control no está instalado o necesita actualizarse. Autorízalo y vuelve a intentarlo."
    }

    private func reportControlSuccess() {
        consecutiveControlFailures = 0
        nextControlRetry = .distantPast
        isWriteRestricted = false
        if isThermalTelemetryFresh {
            controlErrorMessage = nil
        } else {
            controlErrorMessage = Self.staleThermalTelemetryMessage
        }
    }

    @discardableResult
    func activateSmartMode() -> Bool {
        let profile = profileStore.selectedProfile.flatMap { $0.fixedSpeedRPM == nil ? $0 : nil }
            ?? profileStore.profiles.first { $0.id == FanControlProfile.unifiedIntelligent.id }
        return activateFanGroup(mode: .smart, profile: profile)
    }

    /// Kept as a compatibility entry point for older shortcuts. Gaming
    /// behavior is now selected by workload evidence inside Intelligent mode.
    @discardableResult
    func activateGamerMode() -> Bool {
        let profile = profileStore.profiles.first { $0.isBuiltIn && $0.name == "Gamer" }
        return activateFanGroup(mode: .gamer, profile: profile)
    }

    @discardableResult
    func activateProfile(_ profile: FanControlProfile) -> Bool {
        guard let stored = profileStore.profiles.first(where: { $0.id == profile.id }) else { return false }
        let mode: FanMode = stored.fixedSpeedRPM != nil ? .manual :
            (stored.isBuiltIn && stored.name == "Gamer" ? .gamer : .smart)
        return activateFanGroup(mode: mode, profile: stored)
    }

    private func canBeginFanGroupActivation() -> Bool {
        guard !isFanTestRunning, !fans.isEmpty, pendingFanControls.isEmpty,
              fanGroupActivationID == nil else { return false }
        return requireFanControlAccess() && canControlFans
    }

    /// Validate the entire group before changing any desired state. Profile,
    /// preference and preset are committed only after every helper reply.
    @discardableResult
    private func activateFanGroup(mode: FanMode, profile: FanControlProfile?,
                                  preference: Double? = nil, preset: QuickCoolingPreset? = nil,
                                  powerSelection: PowerProfileSelection? = nil,
                                  forceMaximumRPM: Bool = false) -> Bool {
        guard canBeginFanGroupActivation() else { return false }
        let generation = controlLifecycle.generation
        let operationID = UUID()
        let requestedFans = fans
        let temperature = ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature)
        let requestedTargets = Dictionary(uniqueKeysWithValues: requestedFans.map { fan in
            let profileRPM = (profile?.fixedSpeedRPM).map { Double($0) }
            let requested = forceMaximumRPM ? fan.maximumRPM : (profileRPM ?? fan.controlBaselineRPM)
            return (fan.id, min(max(requested, fan.minimumRPM), fan.maximumRPM))
        })
        let targets = Dictionary(uniqueKeysWithValues: requestedFans.map { fan in
            return (fan.id, FanTargetSafetyPolicy.protectedManualTarget(
                requestedRPM: requestedTargets[fan.id] ?? fan.controlBaselineRPM, controlTemperature: temperature,
                minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM))
        })
        func commitSelection() {
            if let profile { profileStore.selectedProfileID = profile.id }
            if let preference { coolingPreference = preference }
            if let powerSelection { lastAppliedPowerProfile = powerSelection }
            currentQuickPreset = preset
        }
        if usesImmediateControlPreview {
            for index in fans.indices {
                fans[index].mode = mode
                fans[index].targetRPM = requestedTargets[fans[index].id]
                if mode == .manual, let target = targets[fans[index].id] { fans[index].actualRPM = target }
            }
            commitSelection()
            return true
        }
        fanGroupActivationID = operationID
        for index in fans.indices {
            let id = fans[index].id
            pendingFanControls.insert(id)
            fanControlOperationIDs[id] = operationID
            fans[index].mode = mode
            fans[index].targetRPM = requestedTargets[id]
        }
        currentQuickPreset = nil
        updateTimerInterval()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                for fan in requestedFans where self.fanControlOperationIDs[fan.id] == operationID {
                    self.pendingFanControls.remove(fan.id)
                    self.fanControlTasks[fan.id] = nil
                    self.fanControlOperationIDs[fan.id] = nil
                }
                if self.fanGroupActivationID == operationID { self.fanGroupActivationID = nil }
                self.updateTimerInterval()
            }
            var allApplied = true
            for fan in requestedFans {
                guard self.isCurrentControlOperation(generation),
                      self.fanGroupActivationID == operationID,
                      Set(self.fans.map(\.id)) == Set(requestedFans.map(\.id)),
                      profile.map({ self.profileStore.profiles.contains($0) }) ?? true else { allApplied = false; break }
                let currentTarget = FanTargetSafetyPolicy.protectedManualTarget(
                    requestedRPM: requestedTargets[fan.id] ?? fan.controlBaselineRPM,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: self.compositeTemperature, maximum: self.maxTemperature),
                    minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM)
                let success = await self.writeSMCFanState(fanIndex: fan.id, manual: true, targetRPM: currentTarget)
                guard self.isCurrentControlOperation(generation),
                      self.fanGroupActivationID == operationID else { allApplied = false; break }
                guard success else { self.reportControlFailure(); allApplied = false; break }
                self.lastWrittenSMCTargets[fan.id] = currentTarget
            }
            // A newer explicit Auto request owns its own release transaction.
            guard self.fanGroupActivationID == operationID else { return }
            if allApplied && (profile.map({ self.profileStore.profiles.contains($0) }) ?? true) {
                if let profile { self.profileStore.selectedProfileID = profile.id }
                if let preference { self.coolingPreference = preference }
                if let powerSelection { self.lastAppliedPowerProfile = powerSelection }
                self.currentQuickPreset = preset
                self.reportControlSuccess()
            } else {
                for index in self.fans.indices {
                    self.fans[index].mode = .auto
                    self.fans[index].targetRPM = nil
                }
                self.lastWrittenSMCTargets.removeAll()
                let released = await self.releaseFanTestControl()
                self.currentQuickPreset = released && !self.fans.isEmpty ? .macOSAuto : nil
                self.forceControlReconciliation = true
            }
        }
        for fan in requestedFans { fanControlTasks[fan.id] = task }
        return true
    }

    func setThermalBinding(for fanID: Int, binding: FanThermalSourceBinding) {
        guard let idx = fans.firstIndex(where: { $0.id == fanID }) else { return }
        fans[idx].thermalSourceBinding = binding
        UserDefaults.standard.set(binding.rawValue, forKey: "fan_thermal_binding_\(fanID)")
        thermalHysteresisFilters[fanID] = ThermalHysteresisFilter()
    }

    private func reconcileQuickPresetAfterModeChange() {
        guard !fans.isEmpty else {
            currentQuickPreset = nil
            return
        }
        if fans.allSatisfy({ $0.mode == .auto }) {
            currentQuickPreset = !isAutomaticRecoveryPending && pendingFanControls.isEmpty ? .macOSAuto : nil
        } else if fans.contains(where: { $0.mode == .manual }) {
            currentQuickPreset = nil
        }
    }

    @discardableResult
    func activateQuickPreset(_ preset: QuickCoolingPreset) -> Bool {
        guard !fans.isEmpty else {
            currentQuickPreset = nil
            return false
        }
        switch preset {
        case .macOSAuto:
            return requestAutomaticControl(fanIDs: fans.map(\.id))
        case .silent:
            if let profile = profileStore.profiles.first(where: { $0.name == "Silencioso" }) {
                return activateFanGroup(mode: .smart, profile: profile, preset: .silent)
            } else {
                return activateFanGroup(mode: .smart, profile: nil, preference: 0.2, preset: .silent)
            }
        case .balanced:
            if let profile = profileStore.profiles.first(where: { $0.name == "Equilibrado" }) {
                return activateFanGroup(mode: .smart, profile: profile, preset: .balanced)
            } else {
                return activateFanGroup(mode: .smart, profile: nil, preference: 0.5, preset: .balanced)
            }
        case .maxPerformance:
            if let profile = profileStore.profiles.first(where: { $0.name == "Máximo Rendimiento" }) ??
                             profileStore.profiles.first(where: { $0.name == "Gamer" }) {
                return activateFanGroup(mode: profile.name == "Gamer" ? .gamer : .smart,
                                        profile: profile, preset: .maxPerformance)
            } else {
                return activateFanGroup(mode: .smart, profile: nil, preference: 1, preset: .maxPerformance)
            }
        }
    }

    /// Releasing control must remain possible with stale sensors, missing
    /// limits or a revoked authorization. Wait out an older in-flight write
    /// before asking the helper to release, and retain uncertainty on failure.
    @discardableResult
    private func requestAutomaticControl(fanIDs: [Int]) -> Bool {
        if isFanTestRunning { cancelFanTest(); return true }
        let ids = Set(fanIDs).intersection(fans.map(\.id))
        guard !ids.isEmpty else { return false }
        let previousTasks = ids.compactMap { fanControlTasks[$0] }
        let operationID = UUID()
        if fanGroupActivationID != nil {
            // A group cannot be split while only some hardware replies exist.
            fanGroupActivationID = nil
            return requestAutomaticControl(fanIDs: fans.map(\.id))
        }
        for id in ids {
            fanControlTasks[id]?.cancel()
            fanControlOperationIDs[id] = operationID
            pendingFanControls.insert(id)
            if let index = fans.firstIndex(where: { $0.id == id }) {
                fans[index].mode = .auto
                fans[index].targetRPM = nil
            }
            lastWrittenSMCTargets[id] = nil
        }
        currentQuickPreset = nil
        if usesImmediateControlPreview {
            for id in ids {
                pendingFanControls.remove(id)
                fanControlOperationIDs[id] = nil
            }
            reconcileQuickPresetAfterModeChange()
            return true
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                for id in ids where self.fanControlOperationIDs[id] == operationID {
                    self.pendingFanControls.remove(id)
                    self.fanControlTasks[id] = nil
                    self.fanControlOperationIDs[id] = nil
                }
                self.updateTimerInterval()
            }
            for previous in previousTasks { await previous.value }
            guard ids.allSatisfy({ self.fanControlOperationIDs[$0] == operationID }) else { return }
            var released = true
            if ids.count == self.fans.count {
                released = await self.releaseHardwareFanControl()
            } else {
                for id in ids {
                    let success = await self.writeSMCFanState(fanIndex: id, manual: false, targetRPM: nil)
                    released = released && success
                }
            }
            guard ids.allSatisfy({ self.fanControlOperationIDs[$0] == operationID }) else { return }
            self.isAutomaticRecoveryPending = !released
            self.currentQuickPreset = released && self.fans.allSatisfy({ $0.mode == .auto }) ? .macOSAuto : nil
            self.forceControlReconciliation = true
            if !released { self.controlErrorMessage = Self.automaticRecoveryPendingMessage }
            else if self.controlErrorMessage == Self.automaticRecoveryPendingMessage {
                self.controlErrorMessage = nil
            }
        }
        for id in ids { fanControlTasks[id] = task }
        return true
    }

    func setFanMode(_ fanID: Int, mode: FanMode, syncAdaptiveToAll: Bool = true) {
        guard !isFanTestRunning else {
            if mode == .auto { cancelFanTest() }
            return
        }
        guard fans.contains(where: { $0.id == fanID }) else { return }
        if mode == .auto {
            requestAutomaticControl(fanIDs: [fanID])
            return
        }
        if FanControlModePolicy.usesAdaptiveTarget(mode) {
            if mode == .gamer { activateGamerMode() }
            else { activateSmartMode() }
            return
        }
        guard let fanIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
        guard canControlFans, requireFanControlAccess(), fanGroupActivationID == nil,
              !pendingFanControls.contains(fanID) else { return }
        targetStabilizers[fanID]?.reset()
        if mode == .smart {
            profileStore.selectAdaptiveProfileIfNeeded()
        } else if mode == .gamer,
                  let gamerProfile = profileStore.profiles.first(where: { $0.name == "Gamer" }) {
            profileStore.selectedProfileID = gamerProfile.id
        }
        let controlBaselineRPM = min(fans[fanIndex].controlBaselineRPM, fans[fanIndex].maximumRPM)
        if usesImmediateControlPreview {
            fans[fanIndex].mode = mode
            fans[fanIndex].targetRPM = controlBaselineRPM
            fans[fanIndex].actualRPM = FanTargetSafetyPolicy.protectedManualTarget(
                requestedRPM: controlBaselineRPM,
                controlTemperature: ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature),
                minimumRPM: fans[fanIndex].minimumRPM, maximumRPM: fans[fanIndex].maximumRPM
            )
            reconcileQuickPresetAfterModeChange()
            return
        }
        pendingFanControls.insert(fanID)
        let operationID = UUID()
        fanControlOperationIDs[fanID] = operationID
        controlErrorMessage = nil
        // Apple Silicon may report 0 RPM while Auto has physically stopped the
        // fan. Manual/Smart control must ramp from the hardware minimum, never
        // from zero (which the privileged validator correctly rejects).
        let previousMode = fans[fanIndex].mode
        let previousTarget = fans[fanIndex].targetRPM
        let previousWrittenTarget = lastWrittenSMCTargets[fanID]
        let initialProtectedTarget = FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: controlBaselineRPM,
            controlTemperature: ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature),
            minimumRPM: fans[fanIndex].minimumRPM, maximumRPM: fans[fanIndex].maximumRPM)
        let generation = controlLifecycle.generation

        // Publish the desired mode before starting XPC. This keeps the lease
        // heartbeat from reporting zero controlled fans while a multi-fan
        // preset is still being installed by the helper.
        fans[fanIndex].mode = mode
        fans[fanIndex].targetRPM = controlBaselineRPM
        reconcileQuickPresetAfterModeChange()
        updateTimerInterval()

        fanControlTasks[fanID] = Task {
            defer {
                if fanControlOperationIDs[fanID] == operationID {
                    pendingFanControls.remove(fanID)
                    fanControlTasks[fanID] = nil
                    fanControlOperationIDs[fanID] = nil
                }
            }
            guard isCurrentControlOperation(generation) else { return }
            let success = await writeSMCFanState(
                fanIndex: fanID,
                manual: mode != .auto,
                targetRPM: initialProtectedTarget
            )
            guard isCurrentControlOperation(generation) else { return }
            guard let currentIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
            guard success else {
                fans[currentIndex].mode = previousMode
                fans[currentIndex].targetRPM = previousTarget
                lastWrittenSMCTargets[fanID] = previousWrittenTarget
                reconcileQuickPresetAfterModeChange()
                reportControlFailure()
                updateTimerInterval()
                return
            }

            reportControlSuccess()
            if mode == .auto {
                fans[currentIndex].targetRPM = nil
                lastWrittenSMCTargets[fanID] = nil
            } else {
                // Preserve the request separately from the protective command
                // so cooling can resume toward it when the thermal floor falls.
                fans[currentIndex].targetRPM = fans[currentIndex].targetRPM ?? controlBaselineRPM
                lastWrittenSMCTargets[fanID] = initialProtectedTarget
            }
            reconcileQuickPresetAfterModeChange()
            updateTimerInterval()
        }
    }

    func setFanTargetRPM(_ fanID: Int, rpm: Double) {
        guard !isFanTestRunning else { return }
        guard let fanIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
        guard canControlFans, requireFanControlAccess(), fanGroupActivationID == nil,
              !pendingFanControls.contains(fanID) else { return }
        guard let clampedRPM = FanRPMRangePolicy.clamped(
            rpm,
            minimumRPM: fans[fanIndex].minimumRPM,
            maximumRPM: fans[fanIndex].maximumRPM
        ) else { return }
        if usesImmediateControlPreview {
            fans[fanIndex].actualRPM = FanTargetSafetyPolicy.protectedManualTarget(
                requestedRPM: clampedRPM,
                controlTemperature: ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature),
                minimumRPM: fans[fanIndex].minimumRPM, maximumRPM: fans[fanIndex].maximumRPM
            )
            fans[fanIndex].targetRPM = clampedRPM
            fans[fanIndex].mode = .manual
            reconcileQuickPresetAfterModeChange()
            return
        }
        let generation = controlLifecycle.generation

        pendingFanControls.insert(fanID)
        let operationID = UUID()
        fanControlOperationIDs[fanID] = operationID
        controlErrorMessage = nil
        let previousMode = fans[fanIndex].mode
        let previousTarget = fans[fanIndex].targetRPM
        let previousWrittenTarget = lastWrittenSMCTargets[fanID]
        let appliedRPM = FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: clampedRPM,
            controlTemperature: ThermalSignalPolicy.controlTemperature(
                composite: compositeTemperature,
                maximum: maxTemperature
            ),
            minimumRPM: fans[fanIndex].minimumRPM,
            maximumRPM: fans[fanIndex].maximumRPM
        )
        fans[fanIndex].targetRPM = clampedRPM
        fans[fanIndex].mode = .manual
        updateTimerInterval()

        fanControlTasks[fanID] = Task {
            defer {
                if fanControlOperationIDs[fanID] == operationID {
                    pendingFanControls.remove(fanID)
                    fanControlTasks[fanID] = nil
                    fanControlOperationIDs[fanID] = nil
                }
            }
            guard isCurrentControlOperation(generation) else { return }
            let stateSuccess = await writeSMCFanState(
                fanIndex: fanID,
                manual: true,
                targetRPM: appliedRPM
            )
            guard isCurrentControlOperation(generation) else { return }
            if stateSuccess {
                reportControlSuccess()
                lastWrittenSMCTargets[fanID] = appliedRPM
                updateTimerInterval()
            } else {
                guard let currentIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
                fans[currentIndex].mode = previousMode
                fans[currentIndex].targetRPM = previousTarget
                lastWrittenSMCTargets[fanID] = previousWrittenTarget
                reportControlFailure()
                updateTimerInterval()
            }
        }
    }

    /// Keeps requested, protected and acknowledged speeds separate from actual RPM.
    func manualTargetStatus(for fanID: Int) -> ManualFanTargetStatus? {
        guard canControlFans, !isFanTestRunning,
              let fan = fans.first(where: { $0.id == fanID }) else { return nil }
        return ManualFanTargetPolicy.status(
            for: fan,
            controlTemperature: ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature),
            commandedRPM: pendingFanControls.contains(fanID) ? nil : lastWrittenSMCTargets[fanID]
        )
    }

    /// Current temperature to show in the menu bar based on the user's selected sensor
    var menuBarTemperature: Double {
        if let sensor = sensors.first(where: {
            $0.id == selectedMenuBarSensorId && !staleSensorIDs.contains($0.id)
        }) {
            return sensor.temperature
        }
        // Default to the hottest valid CPU channel, never a synthetic average.
        return cpuTemperature
    }

    func notifyMenuBarPreferenceChanged() {
        objectWillChange.send()
    }

    var menuBarSensorName: String {
        if selectedMenuBarSensorId.isEmpty {
            return "CPU · pico".localized
        }
        if let sensor = sensors.first(where: { $0.id == selectedMenuBarSensorId }) {
            return sensor.name
        }
        return "CPU · pico".localized
    }

    /// Aggregates fresh hardware channels once when sensor data changes.
    func recalculateDerivedThermalMetrics() {
        let metrics = DerivedThermalMetrics.calculate(sensors: sensors, staleSensorIDs: staleSensorIDs)
        if metrics.cpuTemperature == 0 || TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: cpuTemperature, next: metrics.cpuTemperature
        ) {
            cpuTemperature = metrics.cpuTemperature
        }
        if metrics.maximumTemperature == 0 || TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: maxTemperature, next: metrics.maximumTemperature
        ) {
            maxTemperature = metrics.maximumTemperature
        }
        if categoryTemperatureAverages != metrics.categoryAverages {
            categoryTemperatureAverages = metrics.categoryAverages
        }
        if categoryTemperatureRepresentatives != metrics.categoryRepresentatives {
            categoryTemperatureRepresentatives = metrics.categoryRepresentatives
        }
        if metrics.compositeTemperature == 0 || TelemetryPublicationPolicy.shouldPublishTemperature(
            previous: compositeTemperature, next: metrics.compositeTemperature
        ) {
            compositeTemperature = metrics.compositeTemperature
        }
        // Preserve the existing no-component fallback's early return.
        if !previewMode && metrics.hasCompositeComponents {
            refreshBatteryHealth()
        }
    }

    func representativeTemperature(for category: SensorCategory) -> Double? {
        categoryTemperatureRepresentatives[category]
    }

    func exportHistoryCSV() {
        let panel = NSSavePanel()
        panel.title = "Exportar historial térmico"
        panel.nameFieldStringValue = "Ventilador-Historial-\(Date().formatted(.iso8601.year().month().day())).csv"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                try await persistentHistory.export(to: destination)
                historyExportMessage = "Historial exportado correctamente."
            } catch {
                historyExportMessage = "No se pudo exportar: \(error.localizedDescription)"
            }
        }
    }

    func generateSupportPackage() {
        let panel = NSSavePanel()
        panel.title = "Guardar paquete de soporte"
        panel.nameFieldStringValue = "Ventilador-Soporte-\(compatibility.modelIdentifier).zip"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        supportPackageMessage = "Generando diagnóstico…"

        let fanReports = fans.map {
            SupportDiagnosticReport.FanReport(
                id: $0.id,
                actualRPM: $0.actualRPM,
                minimumRPM: $0.minimumRPM,
                maximumRPM: $0.maximumRPM,
                targetRPM: $0.targetRPM,
                mode: $0.mode.rawValue
            )
        }
        let sensorReports = sensors.map {
            SupportDiagnosticReport.SensorReport(
                key: $0.id,
                category: $0.category.rawValue,
                temperature: $0.temperature,
                isFresh: isSensorFresh($0.id)
            )
        }
        let appVersion = AppMetadata.version
        let buildNumber = AppMetadata.build
        let helperStatus = SMCHelperService.statusDescription

        Task {
            let helperData = await SMCHelperService.diagnostics()
            let helperJSON = helperData.flatMap { String(data: $0, encoding: .utf8) }
            let historyDiagnostics = await persistentHistory.diagnostics()
            let report = SupportDiagnosticReport(
                schemaVersion: 2,
                generatedAt: Date(),
                appVersion: appVersion,
                buildNumber: buildNumber,
                compatibility: compatibility,
                smcConnected: isConnected,
                fanControlAuthorized: canControlFans,
                helperStatus: helperStatus,
                helperDiagnostics: helperJSON,
                fans: fanReports,
                sensors: sensorReports,
                selectedProfile: profileStore.selectedProfile?.name ?? "Ninguno",
                profileCount: profileStore.profiles.count,
                predictiveSamples: learningEngine.modelSampleCount,
                predictiveConfidence: learningEngine.modelConfidence,
                predictiveRMSECelsius: learningEngine.modelRMSECelsius,
                predictiveMAECelsius: learningEngine.modelMAECelsius,
                predictiveBiasCelsius: learningEngine.modelBiasCelsius,
                predictiveValidatedConfidence: learningEngine.modelValidatedConfidence,
                hardwareCalibration: hardwareCalibration,
                controlEvaluation: controlEvaluationSummary,
                adaptiveSafetyFallbackActive: isAdaptiveSafetyFallbackActive,
                maximumProcessRSSMB: processMonitor.maximumProcessRSSMB,
                activeWorkloadCPUFraction: processMonitor.activeWorkloadCPUFraction,
                gpuWorkloadEvidence: processMonitor.gpuWorkloadEvidence,
                history: historyDiagnostics
            )
            do {
                try await SupportPackageBuilder.shared.build(
                    report: report,
                    historyStore: persistentHistory,
                    destination: destination
                )
                supportPackageMessage = "Paquete de soporte guardado."
            } catch {
                supportPackageMessage = "No se pudo generar: \(error.localizedDescription)"
            }
        }
    }



    private var isUnderSystemThermalPressure: Bool {
        switch powerState.systemThermalState {
        case .serious, .critical:
            return true
        case .nominal, .fair:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Mac Model Detection

    private func getMacModelIdentifier() -> String {
        SystemHardware.sysctlString("hw.model") ?? "Apple Silicon"
    }

    // MARK: - Privileged Helper Management

    /// Registers the bundled root daemon with SMAppService. macOS may open
    /// System Settings so the user can explicitly approve it under Login Items.
    func installPrivilegedHelper() {
        if previewMode {
            helperAvailable = true
            isWriteRestricted = false
            return
        }
        guard hasAcceptedCurrentAgreement else {
            controlErrorMessage = "Primero debes aceptar el acuerdo de usuario y privacidad para instalar el componente de control."
            return
        }
        guard !isInstallingHelper, !isRemovingHelper else { return }
        isInstallingHelper = true
        controlErrorMessage = nil

        Task {
            let installed = await SMCHelperService.installHelper()
            helperAvailable = installed
            isInstallingHelper = false
            if installed {
                isWriteRestricted = false
            } else {
                controlErrorMessage = SMCHelperService.requiresApproval
                    ? "Activa Ventilador macOS en Ajustes del Sistema › General › Ítems de inicio y vuelve a la app."
                    : (SMCHelperService.userFacingFailureDescription
                       ?? "macOS no pudo registrar o iniciar el servicio XPC de control.")
            }
        }
    }

    func acceptCurrentAgreement() {
        UserAgreementStore.acceptCurrent()
        hasAcceptedCurrentAgreement = true
        controlErrorMessage = nil
    }

    func removePrivilegedHelper() {
        guard !isRemovingHelper else { return }
        isRemovingHelper = true
        invalidateControlSession()
        controlErrorMessage = nil

        Task {
            if helperAvailable && isConnected {
                await resetAllFansToAuto()
            }
            let removed = await SMCHelperService.uninstallHelper()
            isRemovingHelper = false
            if removed {
                helperAvailable = false
                isWriteRestricted = true
            } else {
                controlErrorMessage = "No se pudo eliminar el componente de control o la autorización fue cancelada."
            }
        }
    }

    // MARK: - SMC Write Routing

    /// Routes fan speed writes through the only privileged component.
    private func writeSMCSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        guard !Task.isCancelled, canControlFans,
              fans.contains(where: { $0.id == fanIndex && FanControlModePolicy.requiresActiveControl($0.mode) }) else {
            return false
        }
        return await privilegedWriter.setFanSpeed(fanIndex: fanIndex, rpm: rpm)
    }

    /// Routes fan mode writes through the only privileged component.
    private func writeSMCMode(fanIndex: Int, manual: Bool) async -> Bool {
        guard helperAvailable else { return false }
        return await privilegedWriter.setFanMode(fanIndex: fanIndex, manual: manual)
    }

    /// Applies a complete fan state in one helper transaction.
    private func writeSMCFanState(
        fanIndex: Int,
        manual: Bool,
        targetRPM: Double?
    ) async -> Bool {
        if previewMode {
            guard let simulatedFanStateWriter else { return false }
            return await simulatedFanStateWriter(fanIndex, manual, targetRPM)
        }
        guard helperAvailable else { return false }
        if manual {
            guard !Task.isCancelled, canControlFans,
                  fans.contains(where: { $0.id == fanIndex && FanControlModePolicy.requiresActiveControl($0.mode) }) else {
                return false
            }
        }
        return await privilegedWriter.applyFanState(
            fanIndex: fanIndex,
            manual: manual,
            targetRPM: targetRPM
        )
    }

    @discardableResult
    func resetAllFansToAuto(preserveRequestedModes: Bool = false) async -> Bool {
        if !preserveRequestedModes && !fans.isEmpty {
            if isFanTestRunning {
                cancelFanTest()
                await fanTestTask?.value
            } else {
                requestAutomaticControl(fanIDs: fans.map(\.id))
                let tasks = Array(fanControlTasks.values)
                for task in tasks { await task.value }
            }
            return !isAutomaticRecoveryPending && pendingFanControls.isEmpty &&
                fans.allSatisfy { $0.mode == .auto }
        }
        // Sleep hands hardware to macOS while retaining the user's requested
        // mode for wake. It must not falsely change the visible preset to Auto.
        let tasks = Array(fanControlTasks.values)
        for task in tasks { await task.value }
        let released = await releaseHardwareFanControl()
        isAutomaticRecoveryPending = !released
        if !released {
            currentQuickPreset = nil
            controlErrorMessage = Self.automaticRecoveryPendingMessage
        } else if !fans.isEmpty && fans.allSatisfy({ $0.mode == .auto }) {
            currentQuickPreset = .macOSAuto
        }
        if released && controlErrorMessage == Self.automaticRecoveryPendingMessage {
            controlErrorMessage = nil
        }
        forceControlReconciliation = true
        return released
    }

    // MARK: - Wake from sleep handler

    private func handleWakeFromSleep() {
        AppLogger.monitor.info("System awake; reopening SMC and reconciling the control lease")
        isSystemSleeping = false
        startOpportunisticMaintenance()
        processMonitor.isSuspended = isScreenAsleep
        forceControlReconciliation = true
        isConnected = false
        isReadOnlyTelemetryConnected = false
        reportedFanCount = nil
        lastConnectionAttempt = .distantPast

        systemLifecycleGeneration &+= 1
        let generation = systemLifecycleGeneration
        systemLifecycleTask?.cancel()
        systemLifecycleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // An older cancelled discovery may still be inside IOKit. Wait
            // for it to leave before closing/reopening the new wake session.
            while self.connectionSetupInProgress {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled,
                      generation == self.systemLifecycleGeneration else { return }
            }
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  !self.isSystemSleeping else { return }
            await self.smc.close()
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  !self.isSystemSleeping else { return }
            await self.setupConnection(preserveControlState: true)
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  !self.isSystemSleeping else { return }

            if self.processMonitor.heavyProcessDetected && self.isThermalTelemetryFresh {
                self.learningEngine.forceRegeneratePrediction(
                    activeBundleIDs: self.processMonitor.allActiveBundleIDs,
                    appNames: self.processMonitor.activeAppNames,
                    currentTemp: self.compositeTemperature > 0 ? self.compositeTemperature : 40.0,
                    minRPM: self.fans.first?.minimumRPM ?? 0,
                    maxRPM: self.fans.first?.maximumRPM ?? 0,
                    isOnBattery: self.powerState.isOnBattery
                )

                if let prediction = self.learningEngine.activePrediction, prediction.shouldActNow {
                    for fan in self.fans where FanControlModePolicy.usesAdaptiveTarget(fan.mode) {
                        self.aiControllers[fan.id]?.predictedPreRampRPM = PredictiveCoolingPolicy.clampedRPM(
                            prediction.recommendedPreRampRPM,
                            minimumRPM: fan.minimumRPM,
                            maximumRPM: fan.maximumRPM
                        )
                        self.aiControllers[fan.id]?.predictionConfidence = prediction.confidence
                    }
                }
            }

            self.requestPoll()
            self.updateTimerInterval()
        }
    }

    private func handleSystemWillSleep() {
        guard !isSystemSleeping else { return }
        AppLogger.monitor.info("System sleeping; handing all fans back to macOS")
        isSystemSleeping = true
        maintenanceCoordinator?.stop()
        processMonitor.isSuspended = true
        learningEngine.finishActiveObservations()
        learningEngine.flushPendingSave()
        forceControlReconciliation = true
        pollTask?.cancel()

        systemLifecycleGeneration &+= 1
        let generation = systemLifecycleGeneration
        systemLifecycleTask?.cancel()
        systemLifecycleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Fan Sleep Safe Reset"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  self.isSystemSleeping else { return }
            await self.resetAllFansToAuto(preserveRequestedModes: true)
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  self.isSystemSleeping else { return }
            await self.smc.close()
            guard !Task.isCancelled,
                  generation == self.systemLifecycleGeneration,
                  self.isSystemSleeping else { return }
            self.isConnected = false
            self.isReadOnlyTelemetryConnected = false
            self.reportedFanCount = nil
        }
    }

    // MARK: - Screen Sleep & Wake Handlers

    private func handleScreenSleep() {
        AppLogger.monitor.info("Screen sleeping; polling reduced to 15 seconds")
        isScreenAsleep = true
        pollTask?.cancel()
        processMonitor.isSuspended = true
        forceControlReconciliation = true
        let generation = controlLifecycle.generation
        screenLifecycleTask?.cancel()
        screenLifecycleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled,
                  self.isScreenAsleep,
                  generation == self.controlLifecycle.generation else { return }
            // A single helper transaction avoids interleaving an old Auto
            // write for a second fan with the newly awake control session.
            await self.resetAllFansToAuto(preserveRequestedModes: true)
        }
        updateTimerInterval()
    }

    private func handleScreenWake() {
        AppLogger.monitor.info("Screen awake; restoring normal polling and smart control")
        isScreenAsleep = false
        screenLifecycleTask?.cancel()
        screenLifecycleTask = nil
        processMonitor.isSuspended = isSystemSleeping
        forceControlReconciliation = true
        requestPoll()
        updateTimerInterval()
    }

    // MARK: - Hardware-isolated UI preview

    private func configurePreviewData() {
        isConnected = true
        reportedFanCount = 2
        helperAvailable = true

        fans = [
            Fan(
                id: 0,
                name: "Izquierdo",
                actualRPM: 3_180,
                minimumRPM: 2_317,
                maximumRPM: 6_800,
                targetRPM: 3_450,
                mode: .smart,
                thermalSourceBinding: .cpu
            ),
            Fan(
                id: 1,
                name: "Derecho",
                actualRPM: 3_360,
                minimumRPM: 2_317,
                maximumRPM: 6_800,
                targetRPM: 3_550,
                mode: .smart,
                thermalSourceBinding: .gpu
            )
        ]

        sensors = [
            TemperatureSensor(id: "COMPOSITE_PEAK", name: "Punto Térmico Crítico", category: .cpu, temperature: 57.1, icon: "flame.fill"),
            TemperatureSensor(id: "Tp0T", name: "Núcleos de Rendimiento (Media)", category: .cpu, temperature: 54.8, icon: "cpu"),
            TemperatureSensor(id: "TC0P", name: "Zona Térmica de Núcleos de Rendimiento", category: .cpu, temperature: 57.1, icon: "cpu"),
            TemperatureSensor(id: "TC0E", name: "Núcleos de Eficiencia", category: .cpu, temperature: 51.9, icon: "cpu"),
            TemperatureSensor(id: "Tg0f", name: "Unidad Gráfica", category: .gpu, temperature: 50.6, icon: "square.stack.3d.up.fill"),
            TemperatureSensor(id: "TG0P", name: "Zona Térmica de Unidad Gráfica", category: .gpu, temperature: 48.7, icon: "square.stack.3d.up.fill"),
            TemperatureSensor(id: "TM0P", name: "Memoria Unificada", category: .memory, temperature: 46.2, icon: "memorychip"),
            TemperatureSensor(id: "TM1P", name: "Controlador de Memoria", category: .memory, temperature: 47.4, icon: "memorychip"),
            TemperatureSensor(id: "TH0A", name: "Almacenamiento del Sistema", category: .ssd, temperature: 42.3, icon: "internaldrive"),
            TemperatureSensor(id: "TB0T", name: "Módulo de Batería", category: .battery, temperature: 33.4, icon: "battery.100"),
            TemperatureSensor(id: "Ta0P", name: "Sensor Ambiental", category: .ambient, temperature: 29.8, icon: "thermometer.medium")
        ]

        let now = Date()
        lastSuccessfulTemperatureReadDate = now
        isThermalTelemetryFresh = true
        for sample in 0..<40 {
            let secondsAgo = Double(39 - sample) * 3
            let timestamp = now.addingTimeInterval(-secondsAgo)
            compositeTempHistoryBuffer.append(
                TemperatureDataPoint(
                    timestamp: timestamp,
                    sensorId: ThermalHistorySeriesID.composite,
                    temperature: 47.8 + Double(sample) * 0.085 + sin(Double(sample) * 0.35) * 0.5
                )
            )
            maximumTempHistoryBuffer.append(
                TemperatureDataPoint(
                    timestamp: timestamp,
                    sensorId: ThermalHistorySeriesID.maximum,
                    temperature: 52.5 + Double(sample) * 0.12 + sin(Double(sample) * 0.31) * 0.8
                )
            )
            persistedActualRPMHistory.append(FanRPMDataPoint(
                timestamp: timestamp,
                seriesID: "rpm.actual",
                rpm: 2_900 + Double(sample) * 13 + sin(Double(sample) * 0.4) * 80
            ))
            persistedTargetRPMHistory.append(FanRPMDataPoint(
                timestamp: timestamp,
                seriesID: "rpm.target",
                rpm: 3_100 + Double(sample) * 16
            ))
        }

        learningEngine.configurePreviewLearningData(now: now)
        batteryHealth = BatteryHealthTelemetry(
            cycleCount: 65,
            designCycleCount: 1000,
            rawMaxCapacity: 5800,
            designCapacity: 6075,
            nominalCapacity: 5850,
            healthPercentage: 95.5,
            healthSource: .rawEstimate,
            temperature: 33.4,
            isAvailable: true,
            aiEstimatedRemainingMonths: 36,
            aiThermalStressRating: "Bajo (Temperatura óptima)"
        )
        recalculateDerivedThermalMetrics()
        publishHistoryForDashboard(force: true)
    }

    private var lastBatteryHealthRefreshDate = Date.distantPast

    private var batteryHealthRefreshTask: Task<Void, Never>?

    public static func queryBatteryHealth(batteryTemperature: Double? = nil) -> BatteryHealthTelemetry {
        BatteryHealthReader.query(batteryTemperature: batteryTemperature)
    }

    public func refreshBatteryHealth(force: Bool = false) {
        guard !previewMode else { return }
        let now = Date()
        let batTemp = sensors.first(where: { $0.category == .battery })?.temperature
            ?? categoryTemperatureRepresentatives[.battery]
        guard force || now.timeIntervalSince(lastBatteryHealthRefreshDate) >= 30.0 else {
            if let batTemp, batteryHealth.isAvailable, batteryHealth.temperature != batTemp {
                batteryHealth = BatteryHealthTelemetry(
                    cycleCount: batteryHealth.cycleCount,
                    designCycleCount: batteryHealth.designCycleCount,
                    rawMaxCapacity: batteryHealth.rawMaxCapacity,
                    designCapacity: batteryHealth.designCapacity,
                    nominalCapacity: batteryHealth.nominalCapacity,
                    healthPercentage: batteryHealth.healthPercentage,
                    healthSource: batteryHealth.healthSource,
                    temperature: batTemp,
                    isAvailable: true
                )
            }
            return
        }
        lastBatteryHealthRefreshDate = now
        batteryHealth = Self.queryBatteryHealth(batteryTemperature: batTemp)
        guard batteryHealthRefreshTask == nil,
              batteryHealth.isAvailable || powerState.batteryLevel != nil else { return }
        batteryHealthRefreshTask = Task { @MainActor [weak self] in
            await BatteryHealthReader.refreshReportedMaximumCapacity()
            guard !Task.isCancelled, let self else { return }
            self.batteryHealthRefreshTask = nil
            let currentTemperature = self.sensors.first(where: { $0.category == .battery })?.temperature
                ?? self.categoryTemperatureRepresentatives[.battery]
            self.batteryHealth = Self.queryBatteryHealth(batteryTemperature: currentTemperature)
        }
    }

    public func evaluateAutoPowerSwitch() {
        guard profileStore.autoPowerSwitchEnabled else { lastAppliedPowerProfile = nil; return }
        // A stored energy profile is a preference for active app control, not
        // permission to take fans back after the user explicitly chose macOS.
        guard fans.contains(where: { FanControlModePolicy.requiresActiveControl($0.mode) }) else {
            lastAppliedPowerProfile = nil
            return
        }
        guard !isFanTestRunning, previewMode || powerState.isPowerSourceKnown else { return }
        let isOnBattery = powerState.isOnBattery
        if let autoProfile = profileStore.powerSourceProfile(isOnBattery: isOnBattery) {
            let selection = PowerProfileSelection(isOnBattery: isOnBattery, profileID: autoProfile.id)
            guard selection != lastAppliedPowerProfile else { return }
            let mode: FanMode = autoProfile.fixedSpeedRPM != nil ? .manual :
                (autoProfile.isBuiltIn && autoProfile.name == "Gamer" ? .gamer : .smart)
            guard activateFanGroup(mode: mode, profile: autoProfile, powerSelection: selection) else { return }
            AppLogger.monitor.notice("Requested power-source profile '\(autoProfile.name)' for \(isOnBattery ? "Battery" : "AC Power")")
        }
    }

    /// Suggests a heuristic two-point range from current temperature and power
    /// source. This is not a learned optimum or a manufacturer calibration.
    public func suggestIntelligentTwoPointRange(sensorID: String?) -> (minTemp: Double, maxTemp: Double) {
        let currentTemp: Double
        if let sensorID, let sensor = sensors.first(where: { $0.id == sensorID }), sensor.temperature > 0 {
            currentTemp = sensor.temperature
        } else {
            let cpuTemp = categoryTemperatureRepresentatives[.cpu] ?? 45.0
            currentTemp = compositeTemperature > 0 ? compositeTemperature : cpuTemp
        }
        let baseline = currentTemp.isFinite && currentTemp > 20 ? currentTemp : 45.0
        let isOnBattery = powerState.isOnBattery
        let minT: Double
        let maxT: Double
        if isOnBattery {
            minT = min(max(baseline + 6.0, 48.0), 65.0)
            maxT = min(max(minT + 30.0, 82.0), 90.0)
        } else {
            minT = min(max(baseline + 3.0, 42.0), 60.0)
            maxT = min(max(minT + 32.0, 78.0), 86.0)
        }
        return (minTemp: minT.rounded(), maxTemp: maxT.rounded())
    }

    public func startFanTest() {
        guard !isFanTestRunning, fanTestTask == nil, !fans.isEmpty else { return }
        guard canControlFans else {
            fanTestStatusMessage = "Se requiere autorización para probar los ventiladores".localized
            return
        }

        let testedFans = fans
        let previousControlTasks = Array(fanControlTasks.values)
        invalidateControlSession()
        let generation = controlLifecycle.generation
        isFanTestRunning = true
        fanTestProgress = 0.0
        fanTestResults = []
        fanTestCancellationMessage = nil
        fanTestStatusMessage = "Preparando prueba de respuesta de RPM…".localized
        prepareAutomaticStateForFanTest()

        fanTestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // A previous XPC transaction may already be in flight. Quiesce it
            // before resetting, and keep Start disabled until final release.
            for task in previousControlTasks { await task.value }
            var completed = false
            var observationInterrupted = false
            do {
                try self.checkFanTestSession(generation)
                let released = await self.releaseFanTestControl()
                try await self.confirmFanTestAutomaticControl(released, generation: generation)
                for (index, fan) in testedFans.enumerated() {
                    try self.checkFanTestSession(generation)
                    let result = try await self.observeFanResponse(fan, index: index,
                                                                   total: testedFans.count,
                                                                   generation: generation)
                    try self.checkFanTestSession(generation)
                    self.fanTestResults.append(result)
                    if result.outcome == .commandRejected { break }
                }
                completed = self.fanTestResults.count == testedFans.count
            } catch {
                // Cancellation, sleep, stale temperatures, power transitions
                // and lost authorization all end with the same hardware release.
                AppLogger.monitor.notice("Fan response test interrupted: \(String(describing: error), privacy: .public)")
                observationInterrupted = true
            }
            let interrupted = observationInterrupted || Task.isCancelled ||
                !self.controlLifecycle.acceptsCompletion(from: generation)
            self.fanTestStatusMessage = "Devolviendo el control de ventiladores a macOS…".localized
            self.invalidateControlSession()
            self.prepareAutomaticStateForFanTest()
            let released = await self.releaseFanTestControl()
            self.isFanTestRunning = false
            self.fanTestTask = nil
            self.fanTestProgress = completed && !interrupted ? 1 : self.fanTestProgress
            if !released {
                self.fanTestStatusMessage = Self.automaticRecoveryPendingMessage.localized
            } else if interrupted {
                self.fanTestStatusMessage = self.fanTestCancellationMessage
                    ?? "Prueba interrumpida por seguridad; control devuelto a macOS".localized
            } else if !completed || self.fanTestResults.contains(where: { !$0.tachometerWorking }) {
                self.fanTestStatusMessage = "Prueba finalizada con resultados inconclusos; control devuelto a macOS".localized
            } else {
                self.fanTestStatusMessage = self.previewMode
                    ? "Simulación completada; no se ha probado el hardware".localized
                    : "Observación de RPM completada; control devuelto a macOS".localized
            }
            self.updateTimerInterval()
        }
    }

    public func cancelFanTest() {
        guard isFanTestRunning else { return }
        fanTestCancellationMessage = "Prueba cancelada por el usuario".localized
        fanTestStatusMessage = "Cancelando prueba y devolviendo el control a macOS…".localized
        fanTestTask?.cancel()
        // The task remains owned until it confirms release. An old completion
        // can never clear the state or reset the fans of a newer test.
    }

    private func checkFanTestSession(
        _ generation: UInt64,
        allowPendingAutomaticRecovery: Bool = false
    ) throws {
        try Task.checkCancellation()
        guard controlLifecycle.acceptsCompletion(from: generation),
              canControlFans(allowPendingAutomaticRecovery: allowPendingAutomaticRecovery)
        else { throw FanDiagnosticPolicy.Interruption.controlUnavailable }
    }

    private func checkFanTestThermalDemand(_ fan: Fan, target: Double) throws {
        guard !previewMode else { return }
        // Do not let controlTemperature's display fallback turn absent values
        // into permission to hold a diagnostic target.
        guard let temperature = [compositeTemperature, maxTemperature].filter({
            $0.isFinite && ThermalSignalPolicy.validTemperatureRange.contains($0)
        }).max() else { throw FanDiagnosticPolicy.Interruption.telemetryUnavailable }
        guard !FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: target, controlTemperature: temperature,
            minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM
        ) else { throw FanDiagnosticPolicy.Interruption.thermalDemand }
    }

    private func prepareAutomaticStateForFanTest() {
        pendingFanControls.removeAll()
        for index in fans.indices {
            fans[index].mode = .auto
            fans[index].targetRPM = nil
        }
        lastWrittenSMCTargets.removeAll()
        activeDecision = nil
        currentQuickPreset = .macOSAuto
        forceControlReconciliation = true
    }

    /// This recovery intentionally runs even when the observation was cancelled.
    private func releaseFanTestControl() async -> Bool {
        let released = await releaseHardwareFanControl()
        updateFanTestReleaseState(released: released)
        return released
    }

    private func updateFanTestReleaseState(released: Bool) {
        isAutomaticRecoveryPending = !released
        if !released { controlErrorMessage = Self.automaticRecoveryPendingMessage }
        else if controlErrorMessage == Self.automaticRecoveryPendingMessage {
            controlErrorMessage = nil
        }
    }

    private func confirmFanTestAutomaticControl(_ released: Bool, generation: UInt64) async throws {
        if !released {
            guard !previewMode || simulatedFanDiagnostics != nil else {
                throw FanDiagnosticPolicy.Interruption.automaticRecoveryUnconfirmed
            }
            updateFanTestReleaseState(released: false)
            fanTestStatusMessage = Self.automaticRecoveryPendingMessage.localized
            // The helper already retries pending recovery every two seconds.
            // Diagnostics verify that handoff without sending another write.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(previewMode ? 0.25 : 4))
            while clock.now < deadline {
                try checkFanTestSession(generation, allowPendingAutomaticRecovery: true)
                try await Task.sleep(for: .milliseconds(previewMode ? 20 : 250))
                try checkFanTestSession(generation, allowPendingAutomaticRecovery: true)
                guard clock.now < deadline else { break }
                let data = previewMode ? await simulatedFanDiagnostics?() : await SMCHelperService.diagnostics()
                try checkFanTestSession(generation, allowPendingAutomaticRecovery: true)
                guard clock.now < deadline else { break }
                if let data, let status = try? JSONDecoder().decode(FanDiagnosticPolicy.AutomaticRecoveryStatus.self, from: data),
                   status.isConfirmed {
                    updateFanTestReleaseState(released: true)
                    try checkFanTestSession(generation)
                    return
                }
            }
            throw FanDiagnosticPolicy.Interruption.automaticRecoveryUnconfirmed
        }
        try checkFanTestSession(generation)
    }

    private func releaseHardwareFanControl() async -> Bool {
        if previewMode {
            if let simulatedFanReset { return await simulatedFanReset() }
            return true
        }
        guard helperAvailable else { return false }
        return await privilegedWriter.resetAllFans()
    }

    private func observeFanResponse(_ fan: Fan, index: Int, total: Int,
                                    generation: UInt64) async throws -> FanTestResult {
        let baseline: Double
        if previewMode {
            baseline = fan.actualRPM
        } else {
            guard await updateRealData(isFanTestRead: true), let rpm = lastFanRPMReadings[fan.id] else {
                try checkFanTestSession(generation)
                return fanObservationResult(fan, baseline: 0, target: 0, samples: [],
                                            outcome: .inconclusive,
                                            message: "Sin lectura actual de RPM; prueba inconclusa".localized)
            }
            baseline = rpm
        }
        try checkFanTestSession(generation)
        guard let requested = FanDiagnosticPolicy.targetRPM(baseline: baseline,
                minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM),
              let fanIndex = fans.firstIndex(where: { $0.id == fan.id }) else { throw CancellationError() }
        let target = previewMode ? requested : FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: requested,
            controlTemperature: ThermalSignalPolicy.controlTemperature(composite: compositeTemperature, maximum: maxTemperature),
            minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM)
        fanTestStatusMessage = "Probando %@ - Tacómetro inicial: %d RPM...".localized(fan.name, baseline.safeInt)
        fans[fanIndex].mode = .manual
        fans[fanIndex].targetRPM = target
        pendingFanControls.insert(fan.id)
        var applied = previewMode
        if !previewMode {
            try checkFanTestSession(generation)
            try checkFanTestThermalDemand(fan, target: target)
            applied = await writeSMCFanState(fanIndex: fan.id, manual: true, targetRPM: target)
        }
        pendingFanControls.remove(fan.id)
        try checkFanTestSession(generation)
        try checkFanTestThermalDemand(fan, target: target)
        guard applied else {
            return fanObservationResult(fan, baseline: baseline, target: target, samples: [],
                                        outcome: .commandRejected,
                                        message: "El controlador no confirmó la orden; prueba inconclusa".localized)
        }
        lastWrittenSMCTargets[fan.id] = target
        let clock = ContinuousClock()
        let start = clock.now
        let sampleCount = previewMode ? 5 : Int(FanDiagnosticPolicy.observationDuration / FanDiagnosticPolicy.sampleInterval)
        var samples: [FanDiagnosticPolicy.Sample] = []
        for sampleIndex in 0..<sampleCount {
            try await Task.sleep(for: .seconds(previewMode ? 0.08 : FanDiagnosticPolicy.sampleInterval))
            try checkFanTestSession(generation)
            try checkFanTestThermalDemand(fan, target: target)
            let rpm: Double?
            if previewMode {
                rpm = target
            } else {
                guard await updateRealData(isFanTestRead: true) else {
                    throw FanDiagnosticPolicy.Interruption.telemetryUnavailable
                }
                try checkFanTestSession(generation)
                try checkFanTestThermalDemand(fan, target: target)
                rpm = lastFanRPMReadings[fan.id]
            }
            let elapsed = start.duration(to: clock.now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            samples.append(.init(elapsed: seconds, rpm: rpm ?? .nan))
            fanTestProgress = min(0.95, (Double(index) + Double(sampleIndex + 1) / Double(sampleCount)) / Double(total))
            if !previewMode, seconds >= FanDiagnosticPolicy.observationDuration { break }
        }
        // Preview observations use synthetic timing and are explicitly labeled.
        if previewMode {
            samples = samples.enumerated().map { .init(elapsed: Double($0.offset + 1) * 0.5, rpm: $0.element.rpm) }
        }
        let result = fanObservationResult(fan, baseline: baseline, target: target, samples: samples)
        if !previewMode {
            let released = await writeSMCFanState(fanIndex: fan.id, manual: false, targetRPM: nil)
            try await confirmFanTestAutomaticControl(released, generation: generation)
        }
        try checkFanTestSession(generation)
        try checkFanTestThermalDemand(fan, target: target)
        if let currentIndex = fans.firstIndex(where: { $0.id == fan.id }) {
            fans[currentIndex].mode = .auto
            fans[currentIndex].targetRPM = nil
        }
        lastWrittenSMCTargets[fan.id] = nil
        return result
    }

    private func fanObservationResult(_ fan: Fan, baseline: Double, target: Double,
                                      samples: [FanDiagnosticPolicy.Sample],
                                      outcome: FanTestOutcome? = nil, message: String? = nil) -> FanTestResult {
        let assessment = FanDiagnosticPolicy.assess(baseline: baseline, target: target,
                                                   maximumRPM: fan.maximumRPM, samples: samples)
        let outcome = outcome ?? assessment.outcome
        let observed = outcome == .responseObserved || outcome == .rotationObserved
        let status: String
        if let message { status = message }
        else if previewMode { status = "Datos simulados; no representan una medición del equipo".localized }
        else if outcome == .rotationObserved { status = "Giro observado cerca del máximo; aceleración no evaluable".localized }
        else if outcome == .responseObserved { status = "Aumento de RPM observado en lecturas recientes".localized }
        else { status = "Respuesta no concluyente en el intervalo observado; no demuestra una avería".localized }
        return FanTestResult(id: fan.id, name: fan.name, baselineRPM: baseline.safeInt,
                             targetRPM: target.safeInt, peakRPM: assessment.peakRPM.safeInt,
                             tachometerWorking: observed, statusMessage: status,
                             accelerationRateRPMPerSec: assessment.observedRiseRPMPerSecond,
                             outcome: outcome, sampleCount: assessment.sampleCount,
                             measurementDuration: assessment.duration, isSimulated: previewMode)
    }
}

// MARK: - ThermalAIController v2.0
// Controlador Fuzzy-PID con ganancias adaptativas y pre-ramp predictivo.
//
// CAMBIOS v2.0 vs v1.0:
//   kpBias / kdBias        → correcciones aprendidas del PIDPerformanceTracker
//   predictedPreRampRPM    → piso de RPM predictivo de AdaptiveLearningEngine
//   predictionConfidence   → escala cuánto peso tiene el piso predictivo
//   computeTargetSpeed()   → incluye paso 7: predictive pre-ramp floor

final class ThermalAIController {

    // ── Estado interno del PID ────────────────────────────────────────
    private var lastTemp: Double?
    private var errorAccumulator: Double = 0.0
    private var lastPollTime: Date?
    private(set) var filteredSlopePerSecond: Double = 0.0

    // ── Parámetros base (Apple Silicon, corriente alterna) ────────────
    private let baseComfortTemp:        Double = 55.0  // Techo de zona confort
    private let baseThermalStressTemp:  Double = 75.0  // Piso de enfriamiento garantizado
    private let baseAcousticSilentTemp: Double = 45.0  // Por debajo → silencio máximo
    private let batteryComfortTemp:     Double = 65.0  // Confort más amplio en batería
    private let batteryAcousticSilent:  Double = 55.0  // Silencio en batería hasta 55°C

    // ── NUEVO v2.0: Bias de ganancias adaptativas ─────────────────────
    //
    // Establecido por FanMonitorService desde learningEngine.kpAdjustment
    // y learningEngine.kdAdjustment en cada ciclo de control.
    //
    // Kp base = 0.03 → con bias típico +0.01 → efectivo = 0.04
    // Kd base = 0.15 → con bias típico +0.02 → efectivo = 0.17
    //
    /// Corrección aprendida para Kp (rango: -0.015 .. +0.020)
    var kpBias: Double = 0.0

    /// Corrección aprendida para Kd (rango: -0.050 .. +0.150)
    var kdBias: Double = 0.0

    // ── NUEVO v2.0: Pre-ramp predictivo ───────────────────────────────
    //
    // Cuando AdaptiveLearningEngine detecta una app conocida, calcula un
    // RPM recomendado basado en su historial térmico. Este valor se pasa
    // aquí y se usa como PISO MÍNIMO de control, antes de que la temp suba.
    //
    /// RPM piso recomendado por el modelo predictivo local (0 = sin predicción activa)
    var predictedPreRampRPM: Double = 0.0

    /// Confianza en la predicción (0..1). Escala el peso del piso predictivo.
    /// Con conf=0.3 → piso suave. Con conf=1.0 → piso completo recomendado.
    var predictionConfidence: Double = 0.0

    func resetForFallback() {
        kpBias = 0.0
        kdBias = 0.0
        predictedPreRampRPM = 0.0
        predictionConfidence = 0.0
        errorAccumulator = 0.0
    }

    // MARK: - Algoritmo principal

    /// Calcula el RPM objetivo óptimo para el estado térmico actual.
    ///
    /// Pipeline:
    ///   1. Calcular derivada de temperatura (dT/dt en °C/s)
    ///   2. Seleccionar umbrales según fuente de energía
    ///   3. Calcular error PID
    ///   4. Fuzzy gain scheduling + bias adaptativo
    ///   5. Integrador con anti-windup
    ///   6. Salida PID base
    ///   7. NUEVO: Piso pre-ramp predictivo (núcleo del cambio v2.0)
    ///   8. Reglas de frontera acústica y seguridad
    ///   9. Mapear fracción 0..1 a RPM absoluto
    func computeTargetSpeed(
        currentTemp: Double,
        minRPM: Double,
        maxRPM: Double,
        isHeavyWorkloadActive: Bool = false,
        isGamerModeActive: Bool = false,
        isOnBattery: Bool = false,
        ambientOffset: Double = 0.0,
        comfortTempOffset: Double = 0.0,
        coolingPreference: Double = 0.5,
        trajectoryFloorFraction: Double = 0.0,
        trajectorySlopePerSecond: Double = 0.0,
        trajectoryConfidence: Double = 0.0,
        now: Date = Date()
    ) -> Double {

        let safeMinRPM = minRPM.isFinite ? max(minRPM, 0) : 0
        let safeMaxRPM = maxRPM.isFinite ? max(maxRPM, safeMinRPM) : safeMinRPM
        guard currentTemp.isFinite,
              ThermalSignalPolicy.validTemperatureRange.contains(currentTemp) else {
            return safeMaxRPM
        }

        // ── 1. Derivada de temperatura ────────────────────────────────
        let elapsed = lastPollTime.map { now.timeIntervalSince($0) }
        let dt: Double
        if let elapsed,
           elapsed.isFinite,
           (0.25...30).contains(elapsed),
           let lastTemp {
            dt = min(max(elapsed, 0.5), 10)
            let rawSlope = min(max((currentTemp - lastTemp) / elapsed, -0.5), 0.5)
            // EWMA suppresses one-key SMC noise without delaying a sustained
            // rise. The first real sample is deliberately derivative-free.
            let alpha = elapsed <= 5 ? 0.35 : 0.40
            filteredSlopePerSecond = alpha * rawSlope +
                (1 - alpha) * filteredSlopePerSecond
        } else {
            dt = 1
            filteredSlopePerSecond = 0
            if elapsed.map({ $0 > 30 }) == true {
                errorAccumulator *= 0.5
            }
        }
        lastPollTime = now
        lastTemp = currentTemp

        let safeTrajectoryConfidence = trajectoryConfidence.isFinite
            ? min(max(trajectoryConfidence, 0), 1)
            : 0
        let forecastSlope = trajectorySlopePerSecond.isFinite
            ? min(max(trajectorySlopePerSecond, -0.5), 0.5) * safeTrajectoryConfidence
            : 0
        // A credible rising forecast may accelerate the reaction; a forecast
        // never fabricates extra cooling decay from a negative trend.
        let dTdt = forecastSlope > 0
            ? max(filteredSlopePerSecond, forecastSlope)
            : filteredSlopePerSecond

        // ── 2. Umbrales según fuente de energía y modo gamer ──────────
        let preference = coolingPreference.isFinite
            ? min(max(coolingPreference, 0), 1)
            : 0.5
        let safeAmbientOffset = ambientOffset.isFinite ? min(max(ambientOffset, 0), 25) : 0
        let safeComfortOffset = comfortTempOffset.isFinite
            ? min(max(comfortTempOffset, -15), 15)
            : 0
        let preferenceOffset = (0.5 - preference) * 10.0
        let gamerOffset = isGamerModeActive ? -6.0 : 0.0
        let comfortTemp  = (isOnBattery ? batteryComfortTemp : baseComfortTemp) + safeAmbientOffset * 0.60 + safeComfortOffset + preferenceOffset + gamerOffset
        let silentTemp   = (isOnBattery ? batteryAcousticSilent : baseAcousticSilentTemp) + safeAmbientOffset * 0.50 + preferenceOffset * 0.7 + gamerOffset
        let stressTemp   = isGamerModeActive ? 68.0 : baseThermalStressTemp
        let battDamp     = isOnBattery ? 0.7 : 1.0

        // ── 3. Error PID ──────────────────────────────────────────────
        let error = currentTemp - comfortTemp

        // ── 4. Fuzzy gain scheduling con bias adaptativo ──────────────
        let safeKpBias = kpBias.isFinite ? min(max(kpBias, -0.015), 0.020) : 0
        let safeKdBias = kdBias.isFinite ? min(max(kdBias, -0.050), 0.150) : 0
        var kp, kd: Double
        let ki: Double = 0.002

        if dTdt > 0.04 {
            kp = (0.05 + safeKpBias) * battDamp
            kd = (0.35 + safeKdBias) * battDamp
        } else if dTdt < -0.025 {
            kp = (0.015 + safeKpBias) * battDamp
            kd = (0.08 + safeKdBias) * battDamp
        } else {
            kp = (0.03 + safeKpBias) * battDamp
            kd = (0.15 + safeKdBias) * battDamp
        }

        if isHeavyWorkloadActive || isGamerModeActive { kp = min(kp * 1.35, 0.18) }

        // ── 5. Integrador con anti-windup ─────────────────────────────
        if error > 0 {
            errorAccumulator = min(errorAccumulator + error * dt, 200.0)
        } else {
            // Do not accumulate a large negative debt while the Mac is cool;
            // that used to delay the next genuine heating response.
            errorAccumulator *= exp(-dt / 15.0)
        }

        // ── 6. Salida PID (fracción 0..1 del rango de RPM) ───────────
        var output = (kp * error) + (ki * errorAccumulator) + (kd * dTdt)

        // ── Desaceleración acústica suave si está enfriando rápido ─────
        if dTdt < -0.15 && currentTemp < 88.0 && output > 0.45 {
            output = max(output * 0.88, 0.40)
        }

        // ── 7. PISO DE PRE-RAMP PREDICTIVO ───────────────────────────
        if predictedPreRampRPM > safeMinRPM && (predictionConfidence >= 0.15 || isGamerModeActive) {
            let rpmRange     = max(safeMaxRPM - safeMinRPM, 1.0)
            let preRampFrac  = (predictedPreRampRPM - safeMinRPM) / rpmRange
            let weightedFloor = preRampFrac * min(max(predictionConfidence, isGamerModeActive ? 0.75 : 0.3), 1.0)
            output = max(output, weightedFloor)
        }

        let effectiveTrajectoryFloor = trajectoryFloorFraction.isFinite &&
            safeTrajectoryConfidence >= 0.50 &&
            forecastSlope > 0
            ? min(max(trajectoryFloorFraction, 0), 0.80)
            : 0
        output = max(output, effectiveTrajectoryFloor)

        // ── 8. Reglas de frontera ────────────────────────────────────
        let headroomFloor = ThermalHeadroom.guaranteedMinRPM(
            temp: currentTemp, minRPM: safeMinRPM, maxRPM: safeMaxRPM
        )
        let headroomFraction = (headroomFloor - safeMinRPM) /
            max(safeMaxRPM - safeMinRPM, 1.0)
        output = max(output, headroomFraction)

        if isGamerModeActive {
            output = max(output, 0.35)
        }

        if currentTemp <= silentTemp && dTdt < 1.0 && !isGamerModeActive {
            if isHeavyWorkloadActive && currentTemp > (silentTemp - 10.0) {
                output = max(output, 0.30)
            } else if predictedPreRampRPM <= safeMinRPM && effectiveTrajectoryFloor < 0.05 {
                output = 0.0
                errorAccumulator = 0.0
            }
        }

        if currentTemp >= stressTemp {
            output = max(output, isGamerModeActive ? 0.75 : 0.65)
        }

        // ── 9. Clamp y mapeo a RPM absoluto ──────────────────────────
        let fraction = max(min(output, 1.0), 0.0)
        return safeMinRPM + (safeMaxRPM - safeMinRPM) * fraction
    }
}
