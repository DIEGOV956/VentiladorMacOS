// FanMonitorService.swift
// Real-time SMC polling and fan-control service.

import Foundation
import Combine
import AppKit
import VentiladorSMCCore
import VentiladorXPCProtocol

/// Serializes XPC writes so multi-fan presets cannot race the SMC
/// read/modify/write operation used by the global fan-mode bitmask.
private actor PrivilegedSMCWriter {
    func setFanSpeed(fanIndex: Int, rpm: Double) async -> Bool {
        await SMCHelperService.setFanSpeed(fanIndex: fanIndex, rpm: rpm)
    }

    func setFanMode(fanIndex: Int, manual: Bool) async -> Bool {
        await SMCHelperService.enableManualMode(fanIndex: fanIndex, manual: manual)
    }

    func applyFanState(fanIndex: Int, manual: Bool, targetRPM: Double?) async -> Bool {
        await SMCHelperService.applyFanState(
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
    private var timer: Timer?
    private var pollTask: Task<Void, Never>?
    private var pollGate = SingleFlightGate()

    @Published var fans: [Fan] = []
    @Published var sensors: [TemperatureSensor] = []
    @Published private(set) var temperatureHistory: [TemperatureDataPoint] = []
    @Published var isConnected = false
    @Published var isWriteRestricted = false
    /// True when the SMAppService XPC daemon is approved and ready for writes.
    @Published var helperAvailable = false
    @Published private(set) var isInstallingHelper = false
    @Published private(set) var isRemovingHelper = false
    @Published private(set) var pendingFanControls: Set<Int> = []
    @Published private(set) var isPowerTransitionSafetyActive = false
    @Published var controlErrorMessage: String?
    @Published private(set) var hasAcceptedCurrentAgreement: Bool
    @Published var isDashboardVisible = false {
        didSet {
            // A visual preview must remain fully synthetic. Activating the
            // process monitor here would eventually publish the user's real
            // running applications into screenshots made with `--ui-preview`.
            if !previewMode {
                processMonitor.isPresentationActive = isDashboardVisible
            }
            if isDashboardVisible && !oldValue {
                publishHistoryForDashboard(force: true)
            }
            updateTimerInterval()
        }
    }
    @Published var isMenuBarVisible = false {
        didSet {
            updateTimerInterval()
        }
    }
    private var helperInstalledObserver: AnyCancellable?
    private var helperRemovedObserver: AnyCancellable?
    private var willTerminateObserver: AnyCancellable?

    // Sub-services for advanced awareness
    let processMonitor: ProcessMonitorService
    let powerState = PowerStateService()
    let learningEngine: AdaptiveLearningEngine
    let forecast = ThermalForecastService()
    let ambientCalibrator = AmbientBaselineCalibrator()
    let profileStore = CoolingProfileStore()
    let alertService: ThermalAlertService
    let updateService = SignedUpdateService()
    let compatibility = SystemCompatibilityReport.current()
    private let persistentHistory = PersistentThermalHistory.shared

    @Published private(set) var activeDecision: ThermalDecision?
    @Published private(set) var historyExportMessage: String?
    @Published private(set) var supportPackageMessage: String?
    @Published var coolingPreference: Double {
        didSet {
            coolingPreference = min(max(coolingPreference, 0), 1)
            UserDefaults.standard.set(coolingPreference, forKey: "coolingPreference")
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
    private var lastHistoryPublication = Date.distantPast
    private var persistentHistoryLoadTask: Task<Void, Never>?
    private var forecastUpdateCounter = 0

    private(set) var cpuTemperature: Double = 0.0
    private(set) var maxTemperature: Double = 0.0
    private(set) var compositeTemperature: Double = 0.0
    private(set) var categoryTemperatureAverages: [SensorCategory: Double] = [:]
    private(set) var categoryTemperatureRepresentatives: [SensorCategory: Double] = [:]
    @Published private(set) var historicalThermalContext: HistoricalThermalContext = .empty
    private var wakeObserver: AnyCancellable?
    private var willSleepObserver: AnyCancellable?
    private var screenSleepObserver: AnyCancellable?
    private var screenWakeObserver: AnyCancellable?
    private var systemConditionsObserver: AnyCancellable?
    private var powerSourceObserver: AnyCancellable?
    private var lastPowerStateTransitionDate = Date.distantPast
    private let powerTransitionSettlingWindow = PowerTransitionSafetyPolicy.defaultWindow
    private var powerTransitionTask: Task<Void, Never>?
    private var powerTransitionGeneration: UInt64 = 0
    private var isScreenAsleep = false
    private var isSystemSleeping = false
    private var lastConnectionAttempt = Date.distantPast
    private var lastPersistentHistorySample = Date.distantPast
    private var lastFullSensorRead = Date.distantPast
    private var consecutiveSMCReadFailures = 0
    private var consecutiveControlFailures = 0
    private var nextControlRetry = Date.distantPast
    private var lastHelperControlGeneration: UInt64?
    private var forceControlReconciliation = true
    private var connectionSetupInProgress = false

    @Published var selectedMenuBarSensorId: String {
        didSet {
            UserDefaults.standard.set(selectedMenuBarSensorId, forKey: "selectedMenuBarSensorId")
        }
    }

    @Published var equipmentTypeOverride: String {
        didSet {
            UserDefaults.standard.set(equipmentTypeOverride, forKey: "equipmentTypeOverride")
            Task {
                await setupConnection()
            }
        }
    }

    private var lastWrittenSMCTargets: [Int: Double] = [:]
    // Asymmetric ramp: accelerate gently (300 RPM/cycle), decelerate faster (400 RPM/cycle)
    private let maxRPMStepUp: Double = 300.0
    private let maxRPMStepDown: Double = 400.0
    private var aiControllers: [Int: ThermalAIController] = [:]

    var canControlFans: Bool {
        previewMode || (
            hasAcceptedCurrentAgreement &&
            isConnected &&
            helperAvailable &&
            !isPowerTransitionSafetyActive
        )
    }

    init(previewMode: Bool = false) {
        self.previewMode = previewMode
        self.processMonitor = ProcessMonitorService(automaticallyStarts: !previewMode)
        self.alertService = ThermalAlertService(previewMode: previewMode)
        self.learningEngine = AdaptiveLearningEngine(persistenceEnabled: !previewMode)
        self.hasAcceptedCurrentAgreement = previewMode || UserAgreementStore.hasAcceptedCurrent
        self.selectedMenuBarSensorId = UserDefaults.standard.string(forKey: "selectedMenuBarSensorId") ?? ""
        self.equipmentTypeOverride = UserDefaults.standard.string(forKey: "equipmentTypeOverride") ?? "auto"
        let savedPreference = UserDefaults.standard.object(forKey: "coolingPreference") as? Double ?? 0.5
        self.coolingPreference = min(max(savedPreference, 0), 1)
        self.processMonitor.isBatteryPowered = powerState.isOnBattery
        AppDataLocations.removeLegacyHelperArtifacts()

        // Opt-in launch mode for visual regression testing. It never opens or
        // writes the SMC, so UI work cannot affect a production app instance.
        if previewMode {
            configurePreviewData()
            return
        }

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

        // Listen for helper installation notifications
        helperInstalledObserver = NotificationCenter.default
            .publisher(for: .smcHelperInstalled)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.helperAvailable = true
                self?.isWriteRestricted = false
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

        willTerminateObserver = NotificationCenter.default
            .publisher(for: NSApplication.willTerminateNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.learningEngine.finishActiveObservations()
                self?.learningEngine.flushPendingSave()
            }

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
            .sink { [weak self] _ in
                self?.updateTimerInterval()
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
        }
        persistentHistoryLoadTask = Task { @MainActor [weak self] in
            await self?.loadPersistentHistory()
        }
    }

    /// Makes the power-source transition a hardware hand-off instead of only
    /// slowing the UI timer. The helper returns every fan to Automatic and
    /// independently rejects manual SMC writes for the same safety window.
    private func handlePowerSourceTransition(isOnBattery: Bool) {
        processMonitor.isBatteryPowered = isOnBattery
        let transitionDate = Date()
        lastPowerStateTransitionDate = transitionDate
        isPowerTransitionSafetyActive = true
        forceControlReconciliation = true
        lastWrittenSMCTargets.removeAll()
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
        timer?.invalidate()
        pollTask?.cancel()
        powerTransitionTask?.cancel()
        persistentHistoryLoadTask?.cancel()
    }

    private var activeTimerInterval = Polling.defaultInterval

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else {
            updateTimerInterval()
            return
        }

        scheduleTimer(interval: currentDynamicInterval(), pollImmediately: true)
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
        let hasControlled = fans.contains { $0.mode == .smart || $0.mode == .manual }
        return PollingPolicy.dynamicInterval(
            isScreenAsleep: isScreenAsleep,
            isUnderSystemThermalPressure: isUnderSystemThermalPressure,
            isDashboardVisible: isDashboardVisible,
            isMenuBarVisible: isMenuBarVisible,
            hasControlledFans: hasControlled,
            isLowPowerModeEnabled: powerState.isLowPowerModeEnabled,
            isBatteryPowered: powerState.isOnBattery,
            isCharging: !powerState.isOnBattery,
            heavyProcessDetected: processMonitor.heavyProcessDetected,
            configuredForegroundInterval: configured
        )
    }

    func stop() {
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
        let previousFans = Dictionary(uniqueKeysWithValues: fans.map { ($0.id, $0) })
        let discovery = await smc.discoverSystem()
        isConnected = discovery.isConnected

        if isConnected {
            let model = getMacModelIdentifier()
            let isFanless: Bool
            switch equipmentTypeOverride {
            case "fanless":
                isFanless = true
            case "withFans":
                isFanless = false
            default:
                isFanless = model.lowercased().contains("air") || discovery.fans.isEmpty
            }

            if isFanless {
                AppLogger.monitor.info("Fanless device or no fans detected; model: \(model, privacy: .public)")
                fans = []
            } else {
                AppLogger.monitor.info("Detected \(discovery.fans.count) fan(s)")
                fans = discovery.fans.map { f in
                    let previous = preserveControlState ? previousFans[f.id] : nil
                    return Fan(
                        id: f.id,
                        name: f.name,
                        actualRPM: f.actualRPM,
                        minimumRPM: f.minimumRPM,
                        // Never invent or raise a hardware limit. The privileged
                        // helper independently validates this value against SMC.
                        maximumRPM: f.maximumRPM,
                        targetRPM: previous?.targetRPM,
                        mode: previous?.mode ?? .auto
                    )
                }

                // Explicitly disable manual mode on startup for all auto fans
                if !preserveControlState {
                    for fan in fans {
                        _ = await writeSMCMode(fanIndex: fan.id, manual: false)
                    }
                }
            }

            AppLogger.monitor.info("Detected \(discovery.sensors.count) temperature sensor(s)")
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
            recalculateDerivedThermalMetrics()
            consecutiveSMCReadFailures = 0
            forceControlReconciliation = true
        } else {
            AppLogger.monitor.error("SMC unavailable; connection will be retried")
            if !preserveControlState {
                fans = []
                sensors = []
            }
        }
    }

    // MARK: - Polling

    private func poll() async {
        let interval = AppLogger.monitorSignposter.beginInterval("ThermalPoll")
        defer { AppLogger.monitorSignposter.endInterval("ThermalPoll", interval) }

        if !isConnected,
           Date().timeIntervalSince(lastConnectionAttempt) >= Polling.reconnectionInterval {
            await setupConnection(preserveControlState: true)
        }
        guard isConnected else { return }

        applyPendingShortcutAction()

        await updateRealData()
        guard isConnected, !isSystemSleeping, !Task.isCancelled else { return }

        if !isScreenAsleep {
            await renewAndReconcileControlLease()
            await applySmartControlIfNeeded()
            await applyFanRamping()
        } else if helperAvailable {
            // The display sleeping is an explicit temporary hand-off to macOS.
            // Renewing an empty lease also reconciles any failed Auto write.
            if await privilegedWriter.heartbeat(controlledFanCount: 0) != nil {
                forceControlReconciliation = true
            }
        }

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
        forecastUpdateCounter += 1
        if forecastUpdateCounter >= 8 {
            forecast.update(history: maximumTempHistoryBuffer.map { ($0.timestamp, $0.temperature) })
            forecastUpdateCounter = 0
        }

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
            hasControlledFans: fans.contains { $0.mode == .smart || $0.mode == .manual },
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
            } catch {
                AppLogger.monitor.error("Could not persist thermal history: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Trim history
        let cutoff = now.addingTimeInterval(-Polling.historyRetention)
        if let idx = compositeTempHistoryBuffer.firstIndex(where: { $0.timestamp >= cutoff }) {
            if idx > 0 { compositeTempHistoryBuffer.removeSubrange(0..<idx) }
        } else if !compositeTempHistoryBuffer.isEmpty {
            compositeTempHistoryBuffer.removeAll()
        }
        if let idx = maximumTempHistoryBuffer.firstIndex(where: { $0.timestamp >= cutoff }) {
            if idx > 0 { maximumTempHistoryBuffer.removeSubrange(0..<idx) }
        } else if !maximumTempHistoryBuffer.isEmpty {
            maximumTempHistoryBuffer.removeAll()
        }

        if isDashboardVisible {
            publishHistoryForDashboard()
        }
    }

    private func publishHistoryForDashboard(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastHistoryPublication) >= 8 else { return }
        lastHistoryPublication = now
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)

        let liveStart = [
            compositeTempHistoryBuffer.first?.timestamp,
            maximumTempHistoryBuffer.first?.timestamp
        ].compactMap { $0 }.min() ?? .distantFuture
        let persistedComposite = persistedCompositeHistory.filter {
            $0.timestamp >= cutoff && $0.timestamp < liveStart
        }
        let persistedMaximum = persistedMaximumHistory.filter {
            $0.timestamp >= cutoff && $0.timestamp < liveStart
        }
        let composite = ThermalHistoryDownsampler.preservingExtrema(
            persistedComposite + compositeTempHistoryBuffer.filter { $0.timestamp >= cutoff }
        )
        let maximum = ThermalHistoryDownsampler.preservingExtrema(
            persistedMaximum + maximumTempHistoryBuffer.filter { $0.timestamp >= cutoff }
        )
        compositeTempHistory = composite
        maximumTempHistory = maximum
        peakHistoricalTemperature = maximum.map(\.temperature).max() ?? maxTemperature
        temperatureHistory = ThermalHistoryDownsampler.preservingExtrema(composite + maximum)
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
                since: Date().addingTimeInterval(-7 * 24 * 60 * 60)
            )
            guard !Task.isCancelled else { return }
            let loadedComposite = records.map {
                TemperatureDataPoint(
                    timestamp: $0.timestamp,
                    sensorId: ThermalHistorySeriesID.composite,
                    temperature: $0.composite
                )
            }
            let loadedMaximum = records.map {
                TemperatureDataPoint(
                    timestamp: $0.timestamp,
                    sensorId: ThermalHistorySeriesID.maximum,
                    temperature: $0.maximum
                )
            }
            let loadedActualRPM = records.compactMap { record -> FanRPMDataPoint? in
                guard let rpm = record.averageActualRPM else { return nil }
                return FanRPMDataPoint(timestamp: record.timestamp, seriesID: "rpm.actual", rpm: rpm)
            }
            let loadedTargetRPM = records.compactMap { record -> FanRPMDataPoint? in
                guard let rpm = record.averageTargetRPM else { return nil }
                return FanRPMDataPoint(timestamp: record.timestamp, seriesID: "rpm.target", rpm: rpm)
            }
            historicalThermalContext = ThermalHistoryIntelligencePolicy.analyze(
                maximumTemperatures: loadedMaximum.map(\.temperature)
            )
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
            AppLogger.monitor.error("Could not load thermal history: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func updateRealData() async {
        let fanIndices = fans.map(\.id)
        let targetSensorIds = sensorIDsForCurrentPoll(now: Date())

        let state = await smc.readSystemState(fanIndices: fanIndices, sensorIds: targetSensorIds)
        let fanRPMs = state.fanRPMs
        let sensorTemps = state.sensorTemps
        let attemptedReads = fanIndices.count + targetSensorIds.count
        if attemptedReads > 0 && state.successfulReads == 0 {
            consecutiveSMCReadFailures += 1
            AppLogger.smc.error("SMC batch returned no values (failure \(self.consecutiveSMCReadFailures))")
            if consecutiveSMCReadFailures >= 3 {
                await smc.close()
                isConnected = false
                lastConnectionAttempt = Date.distantPast
                forceControlReconciliation = true
                AppLogger.smc.fault("SMC connection invalidated after repeated empty reads")
            }
            return
        }
        consecutiveSMCReadFailures = 0

        var updatedFans = fans
        var didUpdateFans = false
        for i in updatedFans.indices {
            if i < fanRPMs.count,
               let rpm = fanRPMs[i],
               rpm.isFinite,
               rpm >= 0,
               TelemetryPublicationPolicy.shouldPublishFanRPM(
                   previous: updatedFans[i].actualRPM,
                   next: rpm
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
               (5.0..<115.0).contains(temp),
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
            recalculateDerivedThermalMetrics()
        }
    }

    private func sensorIDsForCurrentPoll(now: Date) -> [String] {
        let hasControlledFans = fans.contains { $0.mode == .smart || $0.mode == .manual || $0.mode == .gamer }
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
        let hottestSensorID = sensors.max(by: { $0.temperature < $1.temperature })?.id
        let selectedSensorID = selectedMenuBarSensorId
        return sensors.sorted { lhs, rhs in
            func priority(_ sensor: TemperatureSensor) -> Double {
                var value = sensor.temperature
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
                return value
            }
            return priority(lhs) > priority(rhs)
        }
        .prefix(budget)
        .map(\.id)
    }

    private func renewAndReconcileControlLease() async {
        guard helperAvailable else { return }
        let desiredManualIndices = Set(fans.filter { $0.mode != .auto }.map(\.id))
        AppLogger.monitor.debug("Renewing control lease for \(desiredManualIndices.count) manual fan(s)")

        guard let status = await privilegedWriter.heartbeat(
            controlledFanCount: desiredManualIndices.count
        ) else {
            // When all fans are in auto mode, a heartbeat timeout is harmless:
            // macOS already owns fan control. Only surface the error to the
            // user when they actually have fans under manual/smart control.
            if desiredManualIndices.isEmpty {
                AppLogger.monitor.debug("Ignoring an idle control heartbeat timeout")
            } else {
                AppLogger.monitor.error("Control heartbeat timed out while manual control was active")
                reportControlFailure()
            }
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

        let helperIndices = Set(status.manualFanIndices)
        if lastHelperControlGeneration != status.controlGeneration ||
            helperIndices != desiredManualIndices {
            forceControlReconciliation = true
        }
        lastHelperControlGeneration = status.controlGeneration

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
            let manual = fan.mode != .auto
            let target = manual ? (fan.targetRPM ?? fan.controlBaselineRPM) : nil
            let success = await privilegedWriter.applyFanState(
                fanIndex: fan.id,
                manual: manual,
                targetRPM: target
            )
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

    private func applyPendingShortcutAction() {
        guard let raw = UserDefaults.standard.string(forKey: FanAutomationBridge.pendingActionKey),
              let action = FanAutomationAction(rawValue: raw) else { return }
        UserDefaults.standard.removeObject(forKey: FanAutomationBridge.pendingActionKey)

        switch action {
        case .automatic:
            for fan in fans { setFanMode(fan.id, mode: .auto) }
        case .intelligent:
            activateSmartMode()
        case .silent, .balanced:
            let profileName = action == .silent ? "Silencioso" : "Equilibrado"
            if let profile = profileStore.profiles.first(where: { $0.name == profileName }) {
                activateProfile(profile)
            } else {
                activateSmartMode()
            }
        case .maximum:
            for fan in fans { setFanTargetRPM(fan.id, rpm: fan.maximumRPM) }
        }
    }

    private func applySmartControlIfNeeded() async {
        guard canControlFans && isControlAttemptAllowed else { return }

        let hasSmartOrGamerFans = fans.contains(where: { $0.mode == .smart || $0.mode == .gamer })
        if !hasSmartOrGamerFans, activeDecision != nil {
            activeDecision = nil
        }

        let currentTemp = ThermalSignalPolicy.controlTemperature(
            composite: compositeTemperature,
            maximum: maxTemperature
        )
        let isHeavy    = processMonitor.heavyProcessDetected
        let onBattery  = powerState.shouldOptimizeForBattery
        let profileFraction = profileStore.targetFraction(
            sensors: sensors,
            compositeTemperature: compositeTemperature > 0 ? compositeTemperature : currentTemp
        )
        let primarySmartFanID = fans.first(where: { $0.mode == .smart || $0.mode == .gamer })?.id
        let isGamerProfile = profileStore.selectedProfile?.name == "Gamer"
        let isGamerModeActive = fans.contains(where: { $0.mode == .gamer }) ||
            (fans.contains(where: { $0.mode == .smart }) && (isGamerProfile || processMonitor.isGamingProcessActive || processMonitor.isShaderCompilerActive || learningEngine.neuralBrain.currentWorkload?.category == .gaming3D))

        if processMonitor.isShaderCompilerActive {
            learningEngine.forceShaderPreRamp(
                minRPM: fans.first?.minimumRPM ?? 0,
                maxRPM: fans.first?.maximumRPM ?? 6000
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
            maxRPM:          fans.first?.maximumRPM ?? 6000,
            isOnBattery:     powerState.isOnBattery,
            isControllerActive: hasSmartOrGamerFans
        )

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
        } else if powerState.isOptimizeForBatteryEnabled {
            budget = ThermalBudgetManager.calculate(
                batteryLevel: Double(powerState.batteryLevel ?? 100) / 100.0,
                isCharging:   !powerState.isOnBattery && !powerState.isLowPowerModeEnabled,
                currentTemp:  currentTemp
            )
        } else {
            if currentTemp >= 88.0 {
                budget = ThermalBudgetManager.calculate(
                    batteryLevel: Double(powerState.batteryLevel ?? 100) / 100.0,
                    isCharging:   !powerState.isOnBattery,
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
            guard fans[i].mode == .smart || fans[i].mode == .gamer else { continue }
            let fanID = fans[i].id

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
            controller.kpBias = learningEngine.kpAdjustment
            controller.kdBias = learningEngine.kdAdjustment

            // ── Aplicar pre-ramp predictivo con escala de presupuesto ───
            if let prediction = learningEngine.activePrediction,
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
                currentTemp:            currentTemp,
                minRPM:                 fans[i].minimumRPM,
                maxRPM:                 effectiveMax,
                isHeavyWorkloadActive:  isHeavy,
                isGamerModeActive:      isGamerModeActive,
                isOnBattery:            onBattery,
                ambientOffset:          ambientCalibrator.ambientOffset,
                comfortTempOffset:      budget.comfortTempOffset,
                coolingPreference:      coolingPreference
            )

            let targetRPMWithoutHistory: Double
            if let profileFraction, fans[i].mode != .gamer {
                let curveTarget = fans[i].minimumRPM +
                    (effectiveMax - fans[i].minimumRPM) * profileFraction
                let blended = curveTarget * 0.65 + adaptiveTarget * 0.35
                let safetyFloor = ThermalHeadroom.guaranteedMinRPM(
                    temp: currentTemp,
                    minRPM: fans[i].minimumRPM,
                    maxRPM: effectiveMax
                )
                let predictiveFloor: Double
                if let prediction = learningEngine.activePrediction, (prediction.shouldActNow || isGamerModeActive) {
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
            let targetRPM = min(max(targetRPMWithoutHistory, historicalFloor, gamerFloor), effectiveMax)

            if fans[i].targetRPM.map({ abs($0 - targetRPM) >= 10 }) ?? true {
                fans[i].targetRPM = targetRPM
            }
            let effectiveTargetRPM = fans[i].targetRPM ?? targetRPM

            if fanID == primarySmartFanID {
                let preferenceName = coolingPreference < 0.35
                    ? "silencio".localized
                    : (coolingPreference > 0.65 ? "más frío".localized : "equilibrio".localized)
                var factors = [
                    "Punto más caliente %@ °C".localized(String(format: "%.1f", currentTemp)),
                    "Perfil %@".localized(fans.contains(where: { $0.mode == .gamer }) ? "Gamer".localized : (profileStore.selectedProfile?.name.localized ?? "Adaptativo".localized)),
                    "Preferencia: %@".localized(preferenceName)
                ]
                if let workload = learningEngine.neuralBrain.currentWorkload, workload.category != .idle {
                    factors.append("🧠 IA: %@".localized(workload.category.rawValue))
                }
                if fans.contains(where: { $0.mode == .gamer }) {
                    factors.append("🎮 Modo Gamer Activo".localized)
                } else if processMonitor.isGamingProcessActive {
                    factors.append("🎮 Auto-Gamer (Juego: %@)".localized(processMonitor.detectedGameName ?? "Detectado".localized))
                }
                if processMonitor.isShaderCompilerActive {
                    factors.append("⚡ Shaders Metal activos".localized)
                } else if isHeavy {
                    factors.append("Carga demandante detectada".localized)
                }
                if (isHeavy || isGamerModeActive) && historicalThermalContext.riskScore >= 0.25 {
                    factors.append("Ajuste preventivo según el historial térmico".localized)
                }
                if let prediction = learningEngine.activePrediction, (prediction.shouldActNow || isGamerModeActive) {
                    factors.append("Predicción Neuronal %d %%".localized(Int(max(prediction.confidence, isGamerModeActive ? 0.75 : 0) * 100)))
                }
                let updatedDecision = ThermalDecision(
                    timestamp: Date(),
                    summary: "Objetivo %d RPM para mantener margen térmico".localized(effectiveTargetRPM.safeInt),
                    factors: factors,
                    targetRPM: effectiveTargetRPM,
                    confidence: max(learningEngine.activePrediction?.confidence ?? 0.5, isGamerModeActive ? 0.75 : 0.5),
                    profileName: fans.contains(where: { $0.mode == .gamer }) ? "Gamer" : (profileStore.selectedProfile?.name ?? "Adaptativo")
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

        let fanIDs = fans.map(\.id)
        for fanID in fanIDs {
            guard let i = fans.firstIndex(where: { $0.id == fanID }) else { continue }
            guard !pendingFanControls.contains(fanID) else { continue }
            let mode = fans[i].mode

            // 1. Immediate manual mode response (bypasses acoustic ramping)
            if mode == .manual, let requestedTarget = fans[i].targetRPM {
                let target = FanTargetSafetyPolicy.protectedManualTarget(
                    requestedRPM: requestedTarget,
                    controlTemperature: ThermalSignalPolicy.controlTemperature(
                        composite: compositeTemperature,
                        maximum: maxTemperature
                    ),
                    minimumRPM: fans[i].minimumRPM,
                    maximumRPM: fans[i].maximumRPM
                )
                if lastWrittenSMCTargets[fanID] != target {
                    let success = await writeSMCSpeed(fanIndex: fanID, rpm: target)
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
            if mode == .smart {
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
        guard hasAcceptedCurrentAgreement else {
            controlErrorMessage = "Revisa y acepta el acuerdo de usuario antes de habilitar el control activo. Puedes continuar en modo de solo monitoreo."
            return false
        }
        guard isConnected else {
            controlErrorMessage = "No hay conexión con el controlador SMC. Espera unos segundos y vuelve a intentarlo."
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
        helperAvailable = SMCHelperService.isInstalled
        controlErrorMessage = helperAvailable
            ? "El control no respondió. Se reintentará automáticamente; mientras tanto macOS conserva el control seguro."
            : "El componente de control no está instalado o necesita actualizarse. Autorízalo y vuelve a intentarlo."
    }

    private func reportControlSuccess() {
        consecutiveControlFailures = 0
        nextControlRetry = .distantPast
        isWriteRestricted = false
        controlErrorMessage = nil
    }

    func activateSmartMode() {
        profileStore.selectAdaptiveProfileIfNeeded()
        for fan in fans {
            setFanMode(fan.id, mode: .smart)
        }
    }

    func activateGamerMode() {
        for fan in fans {
            setFanMode(fan.id, mode: .gamer)
        }
    }

    func activateProfile(_ profile: FanControlProfile) {
        profileStore.selectedProfileID = profile.id
        if let fixedRPM = profile.fixedSpeedRPM {
            for fan in fans {
                setFanTargetRPM(fan.id, rpm: Double(fixedRPM))
            }
        } else {
            activateSmartMode()
        }
    }

    func setFanMode(_ fanID: Int, mode: FanMode, syncSmartToAll: Bool = true) {
        if mode == .smart && syncSmartToAll && fans.count > 1 {
            profileStore.selectAdaptiveProfileIfNeeded()
            for otherFan in fans {
                setFanMode(otherFan.id, mode: .smart, syncSmartToAll: false)
            }
            return
        }
        guard let fanIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
        if mode == .smart {
            profileStore.selectAdaptiveProfileIfNeeded()
        }
        if previewMode {
            fans[fanIndex].mode = mode
            fans[fanIndex].targetRPM = mode == .auto ? nil : fans[fanIndex].actualRPM
            return
        }
        guard requireFanControlAccess(), !pendingFanControls.contains(fanID) else { return }

        pendingFanControls.insert(fanID)
        controlErrorMessage = nil
        // Apple Silicon may report 0 RPM while Auto has physically stopped the
        // fan. Manual/Smart control must ramp from the hardware minimum, never
        // from zero (which the privileged validator correctly rejects).
        let controlBaselineRPM = fans[fanIndex].controlBaselineRPM
        let previousMode = fans[fanIndex].mode
        let previousTarget = fans[fanIndex].targetRPM
        let previousWrittenTarget = lastWrittenSMCTargets[fanID]
        let requestedTarget = mode == .auto ? nil : controlBaselineRPM

        // Publish the desired mode before starting XPC. This keeps the lease
        // heartbeat from reporting zero controlled fans while a multi-fan
        // preset is still being installed by the helper.
        fans[fanIndex].mode = mode
        fans[fanIndex].targetRPM = requestedTarget
        updateTimerInterval()

        Task {
            defer { pendingFanControls.remove(fanID) }
            let success = await writeSMCFanState(
                fanIndex: fanID,
                manual: mode != .auto,
                targetRPM: requestedTarget
            )
            guard let currentIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
            guard success else {
                fans[currentIndex].mode = previousMode
                fans[currentIndex].targetRPM = previousTarget
                lastWrittenSMCTargets[fanID] = previousWrittenTarget
                reportControlFailure()
                updateTimerInterval()
                return
            }

            reportControlSuccess()
            if mode == .auto {
                fans[currentIndex].targetRPM = nil
                lastWrittenSMCTargets[fanID] = nil
            } else {
                // Smart control may have calculated a newer desired target
                // while XPC was applying the safe baseline. Preserve it and
                // ramp from the value that was actually written.
                fans[currentIndex].targetRPM = fans[currentIndex].targetRPM ?? controlBaselineRPM
                lastWrittenSMCTargets[fanID] = controlBaselineRPM
            }
            updateTimerInterval()
        }
    }

    func setFanTargetRPM(_ fanID: Int, rpm: Double) {
        guard let fanIndex = fans.firstIndex(where: { $0.id == fanID }) else { return }
        if previewMode {
            let clampedRPM = max(min(rpm, fans[fanIndex].maximumRPM), fans[fanIndex].minimumRPM)
            fans[fanIndex].actualRPM = clampedRPM
            fans[fanIndex].targetRPM = clampedRPM
            fans[fanIndex].mode = .manual
            return
        }
        guard requireFanControlAccess(), !pendingFanControls.contains(fanID) else { return }
        let clampedRPM = max(min(rpm, fans[fanIndex].maximumRPM), fans[fanIndex].minimumRPM)

        pendingFanControls.insert(fanID)
        controlErrorMessage = nil
        let previousMode = fans[fanIndex].mode
        let previousTarget = fans[fanIndex].targetRPM
        let previousWrittenTarget = lastWrittenSMCTargets[fanID]
        fans[fanIndex].targetRPM = clampedRPM
        fans[fanIndex].mode = .manual
        updateTimerInterval()

        Task {
            defer { pendingFanControls.remove(fanID) }
            let stateSuccess = await writeSMCFanState(
                fanIndex: fanID,
                manual: true,
                targetRPM: clampedRPM
            )
            if stateSuccess {
                reportControlSuccess()
                lastWrittenSMCTargets[fanID] = clampedRPM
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

    /// Current temperature to show in the menu bar based on the user's selected sensor
    var menuBarTemperature: Double {
        if let sensor = sensors.first(where: { $0.id == selectedMenuBarSensorId }) {
            return sensor.temperature
        }
        // Fallback to CPU Average
        return cpuTemperature
    }

    var menuBarSensorName: String {
        if selectedMenuBarSensorId.isEmpty {
            return "CPU Avg"
        }
        if let sensor = sensors.first(where: { $0.id == selectedMenuBarSensorId }) {
            return sensor.name
        }
        return "CPU Avg"
    }

    /// Recalculates all derived thermal metrics (averages, maximum, composite)
    /// exactly once when sensor data changes, preventing redundant O(N) evaluations.
    private func recalculateDerivedThermalMetrics() {
        let cpuTemps = sensors.filter { $0.category == .cpu }.map(\.temperature).filter { $0 >= 30.0 }
        let gpuTemps = sensors.filter { $0.category == .gpu }.map(\.temperature).filter { $0 >= 30.0 }
        let ssdTemps = sensors.filter { $0.category == .ssd }.map(\.temperature).filter { $0 >= 30.0 }
        let batTemps = sensors.filter { $0.category == .battery }.map(\.temperature).filter { $0 >= 30.0 }

        let cpuAvg = cpuTemps.isEmpty ? 0.0 : cpuTemps.reduce(0, +) / Double(cpuTemps.count)
        let gpuAvg = gpuTemps.isEmpty ? 0.0 : gpuTemps.reduce(0, +) / Double(gpuTemps.count)
        let ssdAvg = ssdTemps.isEmpty ? 0.0 : ssdTemps.reduce(0, +) / Double(ssdTemps.count)
        let batAvg = batTemps.isEmpty ? 0.0 : batTemps.reduce(0, +) / Double(batTemps.count)

        // Store the hottest valid CPU reading. Averages remain available for
        // the composite metric but are unsafe as the primary CPU indicator.
        let allCPUTemps = sensors.filter { $0.category == .cpu }.map(\.temperature)
        let newCPUTemp = ThermalSignalPolicy.representativeTemperature(
            category: .cpu,
            values: allCPUTemps
        ) ?? 0.0
        if TelemetryPublicationPolicy.shouldPublishTemperature(previous: self.cpuTemperature, next: newCPUTemp) {
            self.cpuTemperature = newCPUTemp
        }

        // Store maximum temperature
        let newMaxTemp = sensors.map(\.temperature)
            .filter { ThermalSignalPolicy.validTemperatureRange.contains($0) }
            .max() ?? 0.0
        if TelemetryPublicationPolicy.shouldPublishTemperature(previous: self.maxTemperature, next: newMaxTemp) {
            self.maxTemperature = newMaxTemp
        }

        // Store category averages
        let newCategoryAverages = Dictionary(uniqueKeysWithValues: SensorCategory.allCases.compactMap { (category: SensorCategory) -> (SensorCategory, Double)? in
            let values = sensors
                .filter { $0.category == category && $0.temperature.isFinite && $0.temperature >= 5 }
                .map(\.temperature)
            guard !values.isEmpty else { return nil }
            return (category, values.reduce(0, +) / Double(values.count))
        })
        if self.categoryTemperatureAverages != newCategoryAverages {
            self.categoryTemperatureAverages = newCategoryAverages
        }
        let newCategoryRepresentatives = Dictionary(
            uniqueKeysWithValues: SensorCategory.allCases.compactMap {
                (category: SensorCategory) -> (SensorCategory, Double)? in
                let values = sensors
                    .filter { $0.category == category }
                    .map(\.temperature)
                guard let value = ThermalSignalPolicy.representativeTemperature(
                    category: category,
                    values: values
                ) else { return nil }
                return (category, value)
            }
        )
        if categoryTemperatureRepresentatives != newCategoryRepresentatives {
            categoryTemperatureRepresentatives = newCategoryRepresentatives
        }

        // Compute Composite weighted temperature (Dynamic Weight Boosting)
        var components: [(avg: Double, baseWeight: Double)] = []
        if cpuAvg > 0 { components.append((cpuAvg, 0.40)) }
        if gpuAvg > 0 { components.append((gpuAvg, 0.35)) }
        if ssdAvg > 0 { components.append((ssdAvg, 0.15)) }
        if batAvg > 0 { components.append((batAvg, 0.10)) }

        let calculatedComposite: Double
        guard !components.isEmpty else {
            calculatedComposite = newMaxTemp
            if TelemetryPublicationPolicy.shouldPublishTemperature(previous: self.compositeTemperature, next: calculatedComposite) {
                self.compositeTemperature = calculatedComposite
            }
            return
        }

        let hottestTemp = components.map(\.avg).max() ?? 0.0
        let boostAmount = 0.15

        var totalWeight = 0.0
        var weightedSum = 0.0

        for comp in components {
            let boost = (comp.avg == hottestTemp) ? boostAmount : 0.0
            let weight = comp.baseWeight + boost
            weightedSum += comp.avg * weight
            totalWeight += weight
        }

        calculatedComposite = totalWeight > 0 ? weightedSum / totalWeight : newMaxTemp
        if TelemetryPublicationPolicy.shouldPublishTemperature(previous: self.compositeTemperature, next: calculatedComposite) {
            self.compositeTemperature = calculatedComposite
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
                temperature: $0.temperature
            )
        }
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Desarrollo"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let helperStatus = SMCHelperService.statusDescription

        Task {
            let helperData = await SMCHelperService.diagnostics()
            let helperJSON = helperData.flatMap { String(data: $0, encoding: .utf8) }
            let historyDiagnostics = await persistentHistory.diagnostics()
            let report = SupportDiagnosticReport(
                schemaVersion: 1,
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
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let bytes = model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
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
        guard !isInstallingHelper else { return }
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
                    : "macOS no pudo registrar o iniciar el servicio XPC de control."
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
        guard helperAvailable else { return false }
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
        guard helperAvailable else { return false }
        return await privilegedWriter.applyFanState(
            fanIndex: fanIndex,
            manual: manual,
            targetRPM: targetRPM
        )
    }

    func resetAllFansToAuto() async {
        if previewMode {
            for index in fans.indices {
                fans[index].mode = .auto
                fans[index].targetRPM = nil
            }
            return
        }
        guard helperAvailable else { return }
        _ = await privilegedWriter.resetAllFans()
        forceControlReconciliation = true
    }

    // MARK: - Wake from sleep handler

    private func handleWakeFromSleep() {
        AppLogger.monitor.info("System awake; reopening SMC and reconciling the control lease")
        isSystemSleeping = false
        processMonitor.isSuspended = false
        forceControlReconciliation = true
        isConnected = false
        lastConnectionAttempt = .distantPast

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.smc.close()
            await self.setupConnection(preserveControlState: true)

            if self.processMonitor.heavyProcessDetected {
                self.learningEngine.forceRegeneratePrediction(
                    activeBundleIDs: self.processMonitor.allActiveBundleIDs,
                    appNames: self.processMonitor.activeAppNames,
                    currentTemp: self.compositeTemperature > 0 ? self.compositeTemperature : 40.0,
                    minRPM: self.fans.first?.minimumRPM ?? 0,
                    maxRPM: self.fans.first?.maximumRPM ?? 6000
                )

                if let prediction = self.learningEngine.activePrediction, prediction.shouldActNow {
                    for fan in self.fans where fan.mode == .smart {
                        self.aiControllers[fan.id]?.predictedPreRampRPM = PredictiveCoolingPolicy.clampedRPM(
                            prediction.recommendedPreRampRPM,
                            minimumRPM: fan.minimumRPM,
                            maximumRPM: fan.maximumRPM
                        )
                        self.aiControllers[fan.id]?.predictionConfidence = 1.0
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
        processMonitor.isSuspended = true
        learningEngine.finishActiveObservations()
        learningEngine.flushPendingSave()
        forceControlReconciliation = true
        pollTask?.cancel()

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.resetAllFansToAuto()
            await self.smc.close()
            self.isConnected = false
        }
    }

    // MARK: - Screen Sleep & Wake Handlers

    private func handleScreenSleep() {
        AppLogger.monitor.info("Screen sleeping; polling reduced to 15 seconds")
        isScreenAsleep = true
        processMonitor.isSuspended = true
        forceControlReconciliation = true
        let fanIDs = fans.map(\.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            for fanID in fanIDs {
                _ = await self.writeSMCFanState(
                    fanIndex: fanID,
                    manual: false,
                    targetRPM: nil
                )
            }
        }
        updateTimerInterval()
    }

    private func handleScreenWake() {
        AppLogger.monitor.info("Screen awake; restoring normal polling and smart control")
        isScreenAsleep = false
        processMonitor.isSuspended = false
        forceControlReconciliation = true
        requestPoll()
        updateTimerInterval()
    }

    // MARK: - Hardware-isolated UI preview

    private func configurePreviewData() {
        isConnected = true
        helperAvailable = true

        fans = [
            Fan(
                id: 0,
                name: "Izquierdo",
                actualRPM: 3_180,
                minimumRPM: 2_317,
                maximumRPM: 6_800,
                targetRPM: 3_450,
                mode: .smart
            ),
            Fan(
                id: 1,
                name: "Derecho",
                actualRPM: 3_360,
                minimumRPM: 2_317,
                maximumRPM: 6_800,
                targetRPM: 3_550,
                mode: .smart
            )
        ]

        sensors = [
            TemperatureSensor(id: "Tp0T", name: "CPU Average", category: .cpu, temperature: 54.8, icon: "cpu"),
            TemperatureSensor(id: "TC0P", name: "CPU Performance Core", category: .cpu, temperature: 57.1, icon: "cpu"),
            TemperatureSensor(id: "TC0E", name: "CPU Efficiency Core", category: .cpu, temperature: 51.9, icon: "cpu"),
            TemperatureSensor(id: "Tg0f", name: "GPU", category: .gpu, temperature: 50.6, icon: "personalhotspot"),
            TemperatureSensor(id: "TG0P", name: "GPU Proximity", category: .gpu, temperature: 48.7, icon: "personalhotspot"),
            TemperatureSensor(id: "TM0P", name: "Unified Memory", category: .memory, temperature: 46.2, icon: "memorychip"),
            TemperatureSensor(id: "TM1P", name: "Memory Controller", category: .memory, temperature: 47.4, icon: "memorychip"),
            TemperatureSensor(id: "TH0A", name: "Primary SSD", category: .ssd, temperature: 42.3, icon: "internaldrive"),
            TemperatureSensor(id: "TB0T", name: "Battery", category: .battery, temperature: 33.4, icon: "battery.100"),
            TemperatureSensor(id: "Ta0P", name: "Ambient", category: .ambient, temperature: 29.8, icon: "thermometer.medium")
        ]

        let now = Date()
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
        recalculateDerivedThermalMetrics()
        publishHistoryForDashboard(force: true)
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
    private var lastTemp:           Double = 40.0
    private var errorAccumulator:   Double = 0.0
    private var lastPollTime               = Date()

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
        coolingPreference: Double = 0.5
    ) -> Double {

        // ── 1. Derivada de temperatura ────────────────────────────────
        let now   = Date()
        let dt    = max(now.timeIntervalSince(lastPollTime), 0.1)
        lastPollTime = now
        let dTdt  = (currentTemp - lastTemp) / dt   // °C/s
        lastTemp  = currentTemp

        // ── 2. Umbrales según fuente de energía y modo gamer ──────────
        let preference = min(max(coolingPreference, 0), 1)
        let preferenceOffset = (0.5 - preference) * 10.0
        let gamerOffset = isGamerModeActive ? -6.0 : 0.0
        let comfortTemp  = (isOnBattery ? batteryComfortTemp : baseComfortTemp) + ambientOffset * 0.60 + comfortTempOffset + preferenceOffset + gamerOffset
        let silentTemp   = (isOnBattery ? batteryAcousticSilent : baseAcousticSilentTemp) + ambientOffset * 0.50 + preferenceOffset * 0.7 + gamerOffset
        let stressTemp   = isGamerModeActive ? 68.0 : baseThermalStressTemp
        let battDamp     = isOnBattery ? 0.7 : 1.0

        // ── 3. Error PID ──────────────────────────────────────────────
        let error = currentTemp - comfortTemp

        // ── 4. Fuzzy gain scheduling con bias adaptativo ──────────────
        var kp, kd: Double
        let ki: Double = 0.002

        if dTdt > 1.5 {
            kp = (0.05 + kpBias) * battDamp
            kd = (0.35 + kdBias) * battDamp
        } else if dTdt < -0.8 {
            kp = (0.015 + kpBias) * battDamp
            kd = (0.08 + kdBias) * battDamp
        } else {
            kp = (0.03 + kpBias) * battDamp
            kd = (0.15 + kdBias) * battDamp
        }

        if isHeavyWorkloadActive || isGamerModeActive { kp = min(kp * 1.35, 0.18) }

        // ── 5. Integrador con anti-windup ─────────────────────────────
        errorAccumulator = max(
            min(errorAccumulator + error * dt, 200.0), -200.0
        )

        // ── 6. Salida PID (fracción 0..1 del rango de RPM) ───────────
        var output = (kp * error) + (ki * errorAccumulator) + (kd * dTdt)

        // ── Desaceleración acústica suave si está enfriando rápido ─────
        if dTdt < -0.15 && currentTemp < 88.0 && output > 0.45 {
            output = max(output * 0.88, 0.40)
        }

        // ── 7. PISO DE PRE-RAMP PREDICTIVO ───────────────────────────
        if predictedPreRampRPM > minRPM && (predictionConfidence >= 0.15 || isGamerModeActive) {
            let rpmRange     = max(maxRPM - minRPM, 1.0)
            let preRampFrac  = (predictedPreRampRPM - minRPM) / rpmRange
            let weightedFloor = preRampFrac * min(max(predictionConfidence, isGamerModeActive ? 0.75 : 0.3), 1.0)
            output = max(output, weightedFloor)
        }

        // ── 8. Reglas de frontera ────────────────────────────────────
        let headroomFloor = ThermalHeadroom.guaranteedMinRPM(
            temp: currentTemp, minRPM: minRPM, maxRPM: maxRPM
        )
        let headroomFraction = (headroomFloor - minRPM) / max(maxRPM - minRPM, 1.0)
        output = max(output, headroomFraction)

        if isGamerModeActive {
            output = max(output, 0.35)
        }

        if currentTemp <= silentTemp && dTdt < 1.0 && !isGamerModeActive {
            if isHeavyWorkloadActive && currentTemp > (silentTemp - 10.0) {
                output = max(output, 0.30)
            } else if predictedPreRampRPM <= minRPM {
                output = 0.0
                errorAccumulator = 0.0
            }
        }

        if currentTemp >= stressTemp {
            output = max(output, isGamerModeActive ? 0.75 : 0.65)
        }

        // ── 9. Clamp y mapeo a RPM absoluto ──────────────────────────
        let fraction = max(min(output, 1.0), 0.0)
        return minRPM + (maxRPM - minRPM) * fraction
    }
}
