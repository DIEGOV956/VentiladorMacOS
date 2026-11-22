import Foundation
import Darwin

struct SupportDiagnosticReport: Codable, Sendable {
    struct FanReport: Codable, Sendable {
        let id: Int
        let actualRPM: Double
        let minimumRPM: Double
        let maximumRPM: Double
        let targetRPM: Double?
        let mode: String
    }

    struct SensorReport: Codable, Sendable {
        let key: String
        let category: String
        let temperature: Double
        let isFresh: Bool
    }

    let schemaVersion: Int
    let generatedAt: Date
    let appVersion: String
    let buildNumber: String
    let compatibility: SystemCompatibilityReport
    let smcConnected: Bool
    let fanControlAuthorized: Bool
    let helperStatus: String
    let helperDiagnostics: String?
    let fans: [FanReport]
    let sensors: [SensorReport]
    let selectedProfile: String
    let profileCount: Int
    let predictiveSamples: Int
    let predictiveConfidence: Double
    let predictiveRMSECelsius: Double?
    let predictiveMAECelsius: Double?
    let predictiveBiasCelsius: Double?
    let predictiveValidatedConfidence: Double
    let hardwareCalibration: MacThermalCalibration
    let controlEvaluation: ThermalControlEvaluationSummary
    let adaptiveSafetyFallbackActive: Bool
    let maximumProcessRSSMB: Double
    let activeWorkloadCPUFraction: Double
    let gpuWorkloadEvidence: Bool
    let history: [String: String]
}

actor SupportPackageBuilder {
    static let shared = SupportPackageBuilder()
    private let archiveExecutableURL: URL
    private let archiveTimeout: Duration

    init(
        archiveExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/ditto"),
        archiveTimeout: Duration = .seconds(120)
    ) {
        self.archiveExecutableURL = archiveExecutableURL
        self.archiveTimeout = archiveTimeout
    }

    func build(
        report: SupportDiagnosticReport,
        historyStore: PersistentThermalHistory,
        destination: URL
    ) async throws {
        try Task.checkCancellation()
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("VentiladorSupport-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let diagnostics = try encoder.encode(report)
        let diagnosticsURL = root.appendingPathComponent("diagnostico.json")
        let historyURL = root.appendingPathComponent("historial-termico.csv")
        let readmeURL = root.appendingPathComponent("LEEME.txt")
        try diagnostics.write(to: diagnosticsURL, options: .atomic)
        try await historyStore.export(to: historyURL)

        let readme = """
        Paquete de soporte de Ventilador macOS

        Contiene diagnóstico de versión, compatibilidad, estado SMC y un historial térmico agregado.
        No contiene documentos, contenido de ventanas, pulsaciones, audio, cámara ni contraseñas.
        Revise los archivos antes de compartirlos.
        """
        try Data(readme.utf8).write(to: readmeURL, options: .atomic)
        for fileURL in [diagnosticsURL, historyURL, readmeURL] {
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }

        // Build beside the destination so the final rename is atomic, even
        // when the user saves to an external volume. A failed archive must
        // leave the previous support package intact.
        let stagingDirectory = destination.deletingLastPathComponent()
            .appendingPathComponent(".VentiladorSupport-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: stagingDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? fileManager.removeItem(at: stagingDirectory) }
        let stagedArchive = stagingDirectory.appendingPathComponent("support.zip")
        let status = try await AsyncProcessRunner.run(
            executableURL: archiveExecutableURL,
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, stagedArchive.path],
            timeout: archiveTimeout
        )
        try Task.checkCancellation()
        guard status == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedArchive.path)
        guard rename(stagedArchive.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
