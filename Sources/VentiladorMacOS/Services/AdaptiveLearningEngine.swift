// AdaptiveLearningEngine.swift
// VentiladorMacOS — motor estadístico de aprendizaje adaptativo local.
//
// Aprende el comportamiento térmico del procesador por cada aplicación,
// calcula pre-rampas predictivas y auto-ajusta las ganancias del controlador PID.

import Foundation
import Combine
import SwiftUI
import UniformTypeIdentifiers
import VentiladorSMCCore

// MARK: - Perfil Térmico por Aplicación

struct AppThermalProfile: Identifiable, Codable {
    var id: String // bundleID
    var displayName: String
    var confidence: Double // 0..1
    var avgPeakTemp: Double
    var recommendedPreRampRPM: Double
    var observationCount: Int
    var avgRPMNeeded: Double
    var avgTimeToHeat: Double // segundos
    var avgHeatingRate: Double // °C / min
    var comboMultipliers: [String: Double] // bundleID -> multiplicador
    var heatingByHourOfDay: [Int: Double] // hora -> tasa promedio
    var lastSeen: Date
    var avgCPUUsage: Double = 0.0          // NUEVO v2.1: carga CPU promedio (0..1)
    var thermalSustainRatio: Double = 0.40 // NUEVO v2.1: ratio de sostenimiento

    var heatCategoryColor: Color {
        switch avgPeakTemp {
        case ..<60: return .green
        case 60..<75: return .orange
        default:      return .red
        }
    }

    /// Inicializador base para un perfil que empezará con observaciones reales.
    init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
        self.confidence = 0.0
        self.avgPeakTemp = 40.0
        self.recommendedPreRampRPM = 2000.0
        self.observationCount = 0
        self.avgRPMNeeded = 2000.0
        self.avgTimeToHeat = 0.0
        self.avgHeatingRate = 0.1
        self.comboMultipliers = [:]
        self.heatingByHourOfDay = [:]
        self.lastSeen = Date()
        self.avgCPUUsage = 0.0
        self.thermalSustainRatio = 0.40
    }
}

// MARK: - Predicción Térmica Activa

struct ThermalPrediction {
    var bundleID: String
    var appName: String
    var recommendedPreRampRPM: Double
    var expectedPeakTemp: Double
    var expectedTimeToHeat: Double
    var confidence: Double
    var isComboEffect: Bool
    var comboPartnerName: String?
    var observationCount: Int
    var modelConfidence: Double
    var explanation: String

    var shouldActNow: Bool {
        confidence >= 0.30 && observationCount >= 3
    }

    var confidenceLabel: String {
        switch confidence {
        case ..<0.30: return "Aprendiendo"
        case 0.30..<0.60: return "Moderado"
        case 0.60..<0.90: return "Alto"
        default:          return "Experto"
        }
    }
}

enum PredictiveCoolingPolicy {
    static func clampedRPM(
        _ requestedRPM: Double,
        minimumRPM: Double,
        maximumRPM: Double
    ) -> Double {
        let safeMinimum = minimumRPM.isFinite ? max(minimumRPM, 0) : 0
        let safeMaximum = maximumRPM.isFinite
            ? max(maximumRPM, safeMinimum)
            : safeMinimum
        guard requestedRPM.isFinite else { return safeMinimum }
        return min(max(requestedRPM, safeMinimum), safeMaximum)
    }

    static func budgetedRPM(
        _ requestedRPM: Double,
        minimumRPM: Double,
        maximumRPM: Double,
        budgetFraction: Double
    ) -> Double {
        let clamped = clampedRPM(
            requestedRPM,
            minimumRPM: minimumRPM,
            maximumRPM: maximumRPM
        )
        let fraction = budgetFraction.isFinite
            ? min(max(budgetFraction, 0), 1)
            : 1
        return minimumRPM + max(0, clamped - minimumRPM) * fraction
    }
}

// MARK: - Rendimiento del Controlador PID

class PIDPerformanceTracker: ObservableObject, Codable {
    static let minimumEvaluatedCycles = 10

    var undershotCycles: Int = 0
    var overshotCycles: Int = 0
    var criticalCycles: Int = 0
    var totalCycles: Int = 0
    var kpBias: Double = 0.0
    var kdBias: Double = 0.0

    var hasSufficientData: Bool {
        totalCycles >= Self.minimumEvaluatedCycles
    }

    var performanceScore: Double {
        guard hasSufficientData else { return 0.0 }
        let penalties = Double(undershotCycles) * 0.05 + Double(overshotCycles) * 0.02 + Double(criticalCycles) * 0.20
        return max(0.0, 1.0 - penalties / Double(totalCycles))
    }

    var statusDescription: String {
        guard hasSufficientData else { return "Datos insuficientes" }
        let score = performanceScore
        if score > 0.85 { return "Excelente" }
        if score > 0.65 { return "Aceptable" }
        return "Bajo Enfriamiento"
    }

    var statusColor: Color {
        guard hasSufficientData else { return .secondary }
        let score = performanceScore
        if score > 0.85 { return .green }
        if score > 0.65 { return .orange }
        return .red
    }

    enum CodingKeys: String, CodingKey {
        case undershotCycles
        case overshotCycles
        case criticalCycles
        case totalCycles
        case kpBias
        case kdBias
    }
}

// MARK: - Motor de aprendizaje local

@MainActor
final class AdaptiveLearningEngine: ObservableObject {

    @Published var isEnabled: Bool = true {
        didSet {
            guard !isLoadingSavedData else { return }
            UserDefaults.standard.set(isEnabled, forKey: "adaptiveLearningEnabled")
            saveToDisk()
        }
    }

    @Published var activePrediction: ThermalPrediction? = nil
    @Published var sortedProfiles: [AppThermalProfile] = []
    @Published var pidTracker = PIDPerformanceTracker()
    @Published private(set) var thermalRegressor = OnlineThermalRegressor()

    var profiledAppCount: Int {
        return sortedProfiles.count
    }

    var totalSessionsLearned: Int {
        return sortedProfiles.reduce(0) { $0 + $1.observationCount }
    }

    var kpAdjustment: Double {
        return isEnabled ? pidTracker.kpBias : 0.0
    }

    var kdAdjustment: Double {
        return isEnabled ? pidTracker.kdBias : 0.0
    }

    var modelSampleCount: Int { thermalRegressor.sampleCount }
    var modelConfidence: Double { thermalRegressor.confidence }
    var modelRMSECelsius: Double? { thermalRegressor.rootMeanSquaredErrorCelsius }
    var modelMAECelsius: Double? { thermalRegressor.meanAbsoluteErrorCelsius }
    var modelBiasCelsius: Double? { thermalRegressor.signedBiasCelsius }
    var modelValidatedConfidence: Double { thermalRegressor.validatedConfidence }

    // Monitoreo temporal de sesiones activas en ejecución
    private struct ActiveSession {
        let bundleID: String
        let displayName: String
        let startTime: Date
        let startTemp: Double
        let minRPM: Double
        let maxRPM: Double
        let hourOfDay: Int
        var peakTemp: Double
        var rpmSum: Double
        var rpmSamplesCount: Int
        var cpuUsageSum: Double
        var cpuUsageSamplesCount: Int
    }

    private var activeSessions: [String: ActiveSession] = [:]
    private var isLoadingSavedData = false

    private var saveURL: URL {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupport = paths[0].appendingPathComponent("VentiladorMacOS", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: appSupport,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appSupport.path)
        return appSupport.appendingPathComponent("learning_profiles.json")
    }

    // MARK: - Init

    init() {
        self.isEnabled = UserDefaults.standard.object(forKey: "adaptiveLearningEnabled") as? Bool ?? true
        isLoadingSavedData = true
        loadFromDisk()
        isLoadingSavedData = false
    }

    // MARK: - API Pública

    func resetAll() {
        sortedProfiles = []
        pidTracker = PIDPerformanceTracker()
        thermalRegressor = OnlineThermalRegressor()
        activePrediction = nil
        activeSessions = [:]
        saveToDisk()
    }

    func resetProfile(bundleID: String) {
        sortedProfiles.removeAll { $0.id == bundleID }
        activeSessions.removeValue(forKey: bundleID)
        if activePrediction?.bundleID == bundleID {
            activePrediction = nil
        }
        saveToDisk()
    }

    /// Método principal llamado en cada ciclo del sondeo térmico.
    func update(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        isOnBattery: Bool,
        isControllerActive: Bool
    ) {
        guard isEnabled else { return }

        let now = Date()
        let cpuUsage = SystemLoadReader.cpuUsageDelta()

        // 1. Gestionar sesiones activas
        for bundleID in activeBundleIDs {
            if activeSessions[bundleID] == nil {
                activeSessions[bundleID] = ActiveSession(
                    bundleID: bundleID,
                    displayName: appNames[bundleID] ?? bundleID,
                    startTime: now,
                    startTemp: currentTemp,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    hourOfDay: Calendar.current.component(.hour, from: now),
                    peakTemp: currentTemp,
                    rpmSum: currentRPM,
                    rpmSamplesCount: 1,
                    cpuUsageSum: cpuUsage,
                    cpuUsageSamplesCount: 1
                )
                let displayName = appNames[bundleID] ?? bundleID
                AppLogger.learning.info("Local learning session started: \(displayName, privacy: .private)")
            } else if var session = activeSessions[bundleID] {
                session.peakTemp = max(session.peakTemp, currentTemp)
                session.rpmSum += currentRPM
                session.rpmSamplesCount += 1
                session.cpuUsageSum += cpuUsage
                session.cpuUsageSamplesCount += 1
                activeSessions[bundleID] = session
            }
        }

        // Finalizar sesiones cerradas
        var finishedIDs: [String] = []
        for bundleID in activeSessions.keys {
            if !activeBundleIDs.contains(bundleID) {
                finishedIDs.append(bundleID)
            }
        }

        for bundleID in finishedIDs {
            if let session = activeSessions[bundleID] {
                completeSession(session)
                activeSessions.removeValue(forKey: bundleID)
            }
        }

        // 2. Actualizar predicciones activas
        updatePredictions(
            activeBundleIDs: activeBundleIDs,
            currentTemp: currentTemp,
            currentCPUUsage: cpuUsage,
            minRPM: minRPM,
            maxRPM: maxRPM,
            isOnBattery: isOnBattery
        )

        // 3. Ajustar ganancias únicamente cuando nuestro controlador realmente actúa.
        if isControllerActive {
            trackPIDPerformance(currentTemp: currentTemp, currentRPM: currentRPM, maxRPM: maxRPM)
        }
    }

    /// Permite forzar la regeneración de predicciones al despertar del sueño u otros eventos
    func forceRegeneratePrediction(
        activeBundleIDs: [String],
        appNames: [String: String],
        currentTemp: Double,
        minRPM: Double,
        maxRPM: Double
    ) {
        updatePredictions(
            activeBundleIDs: activeBundleIDs,
            currentTemp: currentTemp,
            currentCPUUsage: 0,
            minRPM: minRPM,
            maxRPM: maxRPM,
            isOnBattery: false
        )
    }

    // MARK: - Privados

    private func completeSession(_ session: ActiveSession) {
        let now = Date()
        let duration = now.timeIntervalSince(session.startTime)
        // Ignorar sesiones demasiado cortas (menos de 15 segundos)
        guard duration >= 15.0 else { return }

        let peakTemp = session.peakTemp
        let avgRPM = session.rpmSamplesCount > 0 ? (session.rpmSum / Double(session.rpmSamplesCount)) : 0.0
        let heatingRate = (peakTemp - session.startTemp) / (duration / 60.0) // °C/min
        let avgCPU = session.cpuUsageSamplesCount > 0 ? (session.cpuUsageSum / Double(session.cpuUsageSamplesCount)) : 0.0

        let features = OnlineThermalRegressor.features(
            startTemperature: session.startTemp,
            cpuUsage: avgCPU,
            expectedDuration: duration,
            hourOfDay: session.hourOfDay
        )
        thermalRegressor.train(features: features, observedPeakCelsius: peakTemp)

        var profile = sortedProfiles.first(where: { $0.id == session.bundleID }) ?? AppThermalProfile(
            id: session.bundleID,
            displayName: session.displayName
        )

        profile.observationCount += 1
        let count = Double(profile.observationCount)

        profile.avgPeakTemp = ((profile.avgPeakTemp * (count - 1)) + peakTemp) / count
        profile.avgRPMNeeded = ((profile.avgRPMNeeded * (count - 1)) + avgRPM) / count
        profile.avgTimeToHeat = ((profile.avgTimeToHeat * (count - 1)) + duration) / count
        profile.avgHeatingRate = ((profile.avgHeatingRate * (count - 1)) + max(0.1, heatingRate)) / count
        profile.avgCPUUsage = ((profile.avgCPUUsage * (count - 1)) + avgCPU) / count
        profile.lastSeen = now

        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let oldRate = profile.heatingByHourOfDay[hour] ?? heatingRate
        profile.heatingByHourOfDay[hour] = (oldRate + heatingRate) / 2.0

        // Subir nivel de confianza (máximo 10 observaciones para llegar a Experto / 1.0)
        profile.confidence = min(1.0, Double(profile.observationCount) / 10.0)

        // Calcular demanda aprendida a partir del pico y de la velocidad real de
        // calentamiento. El SMC vuelve a limitar el resultado físicamente.
        let temperatureRisk = min(max((peakTemp - 52.0) / 40.0, 0), 1)
        let heatingRisk = min(max(heatingRate / 8.0, 0), 1)
        let inferredDemand = session.maxRPM * (0.22 + 0.53 * temperatureRisk + 0.20 * heatingRisk)
        let observedDemand = avgRPM > 0 ? avgRPM : inferredDemand
        let sessionRecommendation = PredictiveCoolingPolicy.clampedRPM(
            max(observedDemand, inferredDemand),
            minimumRPM: session.minRPM,
            maximumRPM: session.maxRPM
        )
        profile.recommendedPreRampRPM = (
            (profile.recommendedPreRampRPM * (count - 1)) + sessionRecommendation
        ) / count

        // Detectar efectos combinados
        let otherActive = activeSessions.keys.filter { $0 != session.bundleID }
        for otherID in otherActive {
            let currentMult = profile.comboMultipliers[otherID] ?? 1.0
            let multiplierChange = peakTemp > profile.avgPeakTemp ? 1.05 : 0.98
            profile.comboMultipliers[otherID] = max(1.0, min(1.5, currentMult * multiplierChange))
        }

        if let idx = sortedProfiles.firstIndex(where: { $0.id == session.bundleID }) {
            sortedProfiles[idx] = profile
        } else {
            sortedProfiles.append(profile)
        }

        sortedProfiles.sort { $0.avgPeakTemp > $1.avgPeakTemp }
        AppLogger.learning.info(
            "Learned local session for \(session.displayName, privacy: .public): peak=\(profile.avgPeakTemp) confidence=\(profile.confidence)"
        )
        saveToDisk()
    }

    private func updatePredictions(
        activeBundleIDs: [String],
        currentTemp: Double,
        currentCPUUsage: Double,
        minRPM: Double,
        maxRPM: Double,
        isOnBattery: Bool
    ) {
        guard !activeBundleIDs.isEmpty else {
            activePrediction = nil
            return
        }

        var mainProfile: AppThermalProfile? = nil
        var comboPartner: AppThermalProfile? = nil
        var comboMultiplier = 1.0

        for bundleID in activeBundleIDs {
            if let profile = sortedProfiles.first(where: { $0.id == bundleID }) {
                if mainProfile == nil || profile.avgPeakTemp > mainProfile!.avgPeakTemp {
                    mainProfile = profile
                }
            }
        }

        guard let profile = mainProfile else {
            activePrediction = nil
            return
        }

        // Buscar socio combo
        for otherID in activeBundleIDs {
            if otherID != profile.id {
                if let mult = profile.comboMultipliers[otherID], mult > 1.02 {
                    if comboPartner == nil || mult > comboMultiplier {
                        comboMultiplier = mult
                        comboPartner = sortedProfiles.first(where: { $0.id == otherID })
                    }
                }
            }
        }

        let features = OnlineThermalRegressor.features(
            startTemperature: currentTemp,
            cpuUsage: currentCPUUsage,
            expectedDuration: max(profile.avgTimeToHeat, 30),
            hourOfDay: Calendar.current.component(.hour, from: Date())
        )
        let regressionPeak = thermalRegressor.predictCelsius(features: features)
        let regressionBlend = min(thermalRegressor.confidence * 0.45, 0.45)
        let learnedPeak = profile.avgPeakTemp * (1 - regressionBlend) + regressionPeak * regressionBlend
        let expectedPeak = min(learnedPeak * comboMultiplier, 110)

        let liveHeatPressure = min(max((currentTemp - 50) / 38, 0), 1)
        let learnedRatePressure = min(max(profile.avgHeatingRate / 8, 0), 1)
        let batteryFactor = isOnBattery ? 0.90 : 1.0
        let adaptiveMultiplier = 0.82 + 0.18 * liveHeatPressure + 0.12 * learnedRatePressure
        let recommendedRPM = PredictiveCoolingPolicy.clampedRPM(
            profile.recommendedPreRampRPM * comboMultiplier * adaptiveMultiplier * batteryFactor,
            minimumRPM: minRPM,
            maximumRPM: maxRPM
        )

        let is3DTranslation = Self.is3DTranslationLayer(bundleID: profile.id, displayName: profile.displayName)

        let explanation: String
        if is3DTranslation {
            explanation = "Traductor 3D / Emulación activa (\(profile.displayName)): Pre-rampa térmica adaptativa para estabilidad Metal en cambios de alimentación."
        } else if thermalRegressor.sampleCount < 3 {
            explanation = "Perfil por aplicación; la regresión global aún está reuniendo muestras."
        } else if comboPartner != nil {
            explanation = "Regresión online + perfil térmico + efecto combinado de aplicaciones."
        } else {
            explanation = "Regresión online combinada con el perfil observado de esta aplicación."
        }

        activePrediction = ThermalPrediction(
            bundleID: profile.id,
            appName: profile.displayName,
            recommendedPreRampRPM: recommendedRPM,
            expectedPeakTemp: expectedPeak,
            expectedTimeToHeat: profile.avgTimeToHeat,
            confidence: profile.confidence,
            isComboEffect: comboPartner != nil,
            comboPartnerName: comboPartner?.displayName,
            observationCount: profile.observationCount,
            modelConfidence: thermalRegressor.confidence,
            explanation: explanation
        )
    }

    static func is3DTranslationLayer(bundleID: String, displayName: String) -> Bool {
        let lowerID = bundleID.lowercased()
        let lowerName = displayName.lowercased()
        return lowerID.contains("crossover") ||
               lowerID.contains("wineloader") ||
               lowerID.contains("parallels") ||
               lowerID.contains("whisky") ||
               lowerID.contains("wine") ||
               lowerName.contains("crossover") ||
               lowerName.contains("wine")
    }

    private func trackPIDPerformance(currentTemp: Double, currentRPM: Double, maxRPM: Double) {
        pidTracker.totalCycles += 1

        // 1. Subenfriamiento: temperatura alta (>85°C) y ventilador por debajo del 90%
        if currentTemp > 85.0 && currentRPM < (maxRPM * 0.9) {
            pidTracker.undershotCycles += 1
            // Subir ganancias
            pidTracker.kpBias = min(0.02, pidTracker.kpBias + 0.0005)
            pidTracker.kdBias = min(0.15, pidTracker.kdBias + 0.002)
        }

        // 2. Sobreenfriamiento: temperatura fría (<45°C) y ventilador muy alto (>3500 RPM)
        if currentTemp < 45.0 && currentRPM > 3500.0 {
            pidTracker.overshotCycles += 1
            // Bajar ganancias
            pidTracker.kpBias = max(-0.015, pidTracker.kpBias - 0.0002)
            pidTracker.kdBias = max(-0.05, pidTracker.kdBias - 0.001)
        }

        // 3. Evento crítico (>92°C)
        if currentTemp > 92.0 {
            pidTracker.criticalCycles += 1
            // Respuesta de choque: subir más kp y kd
            pidTracker.kpBias = min(0.02, pidTracker.kpBias + 0.001)
            pidTracker.kdBias = min(0.15, pidTracker.kdBias + 0.005)
        }

        // Notificar cambios de estado
        objectWillChange.send()

        // Guardado periódico del tracker (cada 30 ciclos para reducir I/O)
        if pidTracker.totalCycles % 30 == 0 {
            saveToDisk()
        }
    }

    // MARK: - Persistencia

    private struct SavedData: Codable {
        let schemaVersion: Int
        let isEnabled: Bool
        let sortedProfiles: [AppThermalProfile]
        let pidTracker: PIDPerformanceTracker
        let thermalRegressor: OnlineThermalRegressor

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, isEnabled, sortedProfiles, pidTracker, thermalRegressor
        }

        init(
            schemaVersion: Int = 2,
            isEnabled: Bool,
            sortedProfiles: [AppThermalProfile],
            pidTracker: PIDPerformanceTracker,
            thermalRegressor: OnlineThermalRegressor
        ) {
            self.schemaVersion = schemaVersion
            self.isEnabled = isEnabled
            self.sortedProfiles = sortedProfiles
            self.pidTracker = pidTracker
            self.thermalRegressor = thermalRegressor
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
            sortedProfiles = try container.decodeIfPresent([AppThermalProfile].self, forKey: .sortedProfiles) ?? []
            pidTracker = try container.decodeIfPresent(PIDPerformanceTracker.self, forKey: .pidTracker) ?? PIDPerformanceTracker()
            thermalRegressor = try container.decodeIfPresent(OnlineThermalRegressor.self, forKey: .thermalRegressor) ?? OnlineThermalRegressor()
        }
    }

    private func saveToDisk() {
        let data = SavedData(
            isEnabled: isEnabled,
            sortedProfiles: sortedProfiles,
            pidTracker: pidTracker,
            thermalRegressor: thermalRegressor
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let encoded = try encoder.encode(data)
            try encoded.write(to: saveURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: saveURL.path)
        } catch {
            AppLogger.learning.error("Could not save learning data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: saveURL.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: saveURL.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue <= 5_000_000 else { return }
        do {
            let data = try Data(contentsOf: saveURL)
            let decoded = try JSONDecoder().decode(SavedData.self, from: data)
            self.isEnabled = decoded.isEnabled
            // v1 shipped synthetic bootstrap profiles marked with a distant-past
            // date. They are deliberately removed so only real local sessions
            // can influence control decisions from schema v2 onward.
            self.sortedProfiles = decoded.sortedProfiles.prefix(500).filter {
                $0.lastSeen.timeIntervalSince1970 > 0 && Self.isValidProfile($0)
            }
            self.pidTracker = decoded.pidTracker
            self.thermalRegressor = decoded.thermalRegressor
            if decoded.schemaVersion < 2 {
                saveToDisk()
            }
        } catch {
            AppLogger.learning.error("Could not load learning data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func isValidProfile(_ profile: AppThermalProfile) -> Bool {
        let scalars = [
            profile.confidence,
            profile.avgPeakTemp,
            profile.recommendedPreRampRPM,
            profile.avgRPMNeeded,
            profile.avgTimeToHeat,
            profile.avgHeatingRate,
            profile.avgCPUUsage,
            profile.thermalSustainRatio
        ]
        return !profile.id.isEmpty && profile.id.utf8.count <= 255 &&
            !profile.displayName.isEmpty && profile.displayName.utf8.count <= 200 &&
            profile.observationCount > 0 && profile.observationCount <= 1_000_000 &&
            scalars.allSatisfy(\.isFinite) &&
            (0...1).contains(profile.confidence) &&
            (5...115).contains(profile.avgPeakTemp) &&
            (0...SMCKit.maximumSupportedFanRPM).contains(profile.recommendedPreRampRPM) &&
            profile.comboMultipliers.count <= 100 &&
            profile.heatingByHourOfDay.count <= 24
    }
}

// MARK: - Exportar e importar perfiles locales

extension AdaptiveLearningEngine {

    struct ExportableBundle: Codable {
        let exportDate: Date
        let appVersion: String
        let macModel: String
        let profileCount: Int
        let profiles: [AppThermalProfile]
        let thermalRegressor: OnlineThermalRegressor?
    }

    enum ImportMergeMode {
        case alwaysOverwrite   // Sobreescribe todo lo importado
        case keepMostLearned   // Mantiene el que tenga más observaciones
        case onlyMissingApps   // Solo importa apps sin perfil previo
    }

    func exportAsJSON() -> String? {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let modelBytes = model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let macModel = String(decoding: modelBytes, as: UTF8.self)

        let bundle = ExportableBundle(
            exportDate:   Date(),
            appVersion:   Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1",
            macModel:     macModel,
            profileCount: sortedProfiles.count,
            profiles:     sortedProfiles,
            thermalRegressor: thermalRegressor
        )

        guard let data = try? JSONEncoder().encode(bundle),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    @discardableResult
    func importFromJSON(
        _ json: String,
        mode: ImportMergeMode = .keepMostLearned
    ) -> (imported: Int, skipped: Int) {
        guard let data = json.data(using: .utf8),
              data.count <= 5_000_000,
              let bundle = try? JSONDecoder().decode(ExportableBundle.self, from: data),
              bundle.profiles.count <= 500
        else {
            AppLogger.learning.error("Rejected invalid learning-profile import")
            return (0, 0)
        }

        var imported = 0, skipped = 0

        for incoming in bundle.profiles {
            guard Self.isValidProfile(incoming) else {
                skipped += 1
                continue
            }
            let existing = sortedProfiles.first(where: { $0.id == incoming.id })

            let shouldImport: Bool
            switch mode {
            case .alwaysOverwrite:
                shouldImport = true
            case .keepMostLearned:
                shouldImport = (existing?.observationCount ?? 0) < incoming.observationCount
            case .onlyMissingApps:
                shouldImport = existing == nil
            }

            if shouldImport {
                if let idx = sortedProfiles.firstIndex(where: { $0.id == incoming.id }) {
                    sortedProfiles[idx] = incoming
                } else {
                    sortedProfiles.append(incoming)
                }
                imported += 1
            } else {
                skipped += 1
            }
        }

        if imported > 0 {
            sortedProfiles.sort { $0.avgPeakTemp > $1.avgPeakTemp }
            if let incomingModel = bundle.thermalRegressor,
               incomingModel.sampleCount > thermalRegressor.sampleCount {
                thermalRegressor = incomingModel
            }
            saveToDisk()
        }

        AppLogger.learning.info("Imported \(imported) local profiles; skipped \(skipped)")
        return (imported, skipped)
    }

    func exportToFile() {
        guard let json = exportAsJSON() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "VentiladorMacOS_Profiles.json"
        panel.allowedContentTypes  = [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? json.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.begin { [weak self] response in
            guard response == .OK,
                  let url  = panel.url,
                  let json = try? String(contentsOf: url, encoding: .utf8)
            else { return }
            Task { @MainActor [weak self] in
                self?.importFromJSON(json, mode: .keepMostLearned)
            }
        }
    }
}
