import Foundation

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
    let history: [String: String]
}

actor SupportPackageBuilder {
    static let shared = SupportPackageBuilder()

    func build(
        report: SupportDiagnosticReport,
        historyStore: PersistentThermalHistory,
        destination: URL
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VentiladorSupport-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let diagnostics = try encoder.encode(report)
        try diagnostics.write(to: root.appendingPathComponent("diagnostico.json"), options: .atomic)
        try await historyStore.export(to: root.appendingPathComponent("historial-termico.csv"))

        let readme = """
        Paquete de soporte de Ventilador macOS

        Contiene diagnóstico de versión, compatibilidad, estado SMC y un historial térmico agregado.
        No contiene documentos, contenido de ventanas, pulsaciones, audio, cámara ni contraseñas.
        Revise los archivos antes de compartirlos.
        """
        try Data(readme.utf8).write(to: root.appendingPathComponent("LEEME.txt"), options: .atomic)

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
