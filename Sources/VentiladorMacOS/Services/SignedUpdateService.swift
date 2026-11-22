import Foundation
import AppKit
import Security
import VentiladorUpdateCore

@MainActor
final class SignedUpdateService: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case current
        case available(String)
        case downloading
        case ready
        case disabled(String)
        case failed(String)

        var label: String {
            switch self {
            case .idle: "Listo para comprobar"
            case .checking: "Comprobando firma…"
            case .current: "La aplicación está actualizada"
            case .available(let version): "Versión \(version) disponible"
            case .downloading: "Descargando y verificando…"
            case .ready: "Instalador verificado"
            case .disabled(let reason), .failed(let reason): reason
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableManifest: SignedUpdateManifest?
    private var operationTask: Task<Void, Never>?

    private var publicKey: String {
        Bundle.main.object(forInfoDictionaryKey: "UpdateSigningPublicKey") as? String ?? ""
    }
    private var manifestURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "UpdateManifestURL") as? String else { return nil }
        return URL(string: raw)
    }
    private var expectedTeamID: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "DeveloperTeamIdentifier") as? String else {
            return ""
        }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...16).contains(normalized.count),
              normalized.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value >= 48 && scalar.value <= 57) ||
                  (scalar.value >= 65 && scalar.value <= 90) ||
                  (scalar.value >= 97 && scalar.value <= 122)
              }) else {
            return ""
        }
        return normalized
    }

    func checkForUpdates() {
        guard state != .checking, state != .downloading else { return }
        guard let manifestURL,
              UpdateManifestPolicy.isHTTPSResourceURL(manifestURL),
              !publicKey.isEmpty else {
            state = .disabled("Canal firmado no configurado en esta compilación")
            return
        }
        state = .checking
        operationTask?.cancel()
        let signingKey = publicKey
        operationTask = Task {
            do {
                let manifest = try await VerifiedUpdateWorker.manifest(
                    from: manifestURL,
                    publicKey: signingKey
                )
                try Task.checkCancellation()
                let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                let currentBuild = Int(
                    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
                ) ?? 0
                if UpdateVersionComparator.isNewer(
                    manifest.version,
                    build: manifest.build,
                    than: current,
                    build: currentBuild
                ) {
                    availableManifest = manifest
                    state = .available(manifest.version)
                } else {
                    availableManifest = nil
                    state = .current
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                availableManifest = nil
                state = .failed("Actualización rechazada: \(error.localizedDescription)")
            }
        }
    }

    func downloadVerifiedUpdate() {
        guard state != .checking, state != .downloading else { return }
        guard let manifest = availableManifest,
              let source = URL(string: manifest.downloadURL),
              UpdateManifestPolicy.isHTTPSResourceURL(source) else { return }
        guard !expectedTeamID.isEmpty else {
            state = .failed("Instalador rechazado: la compilación no declara Team ID")
            return
        }
        state = .downloading
        operationTask?.cancel()
        let signingKey = publicKey
        let teamID = expectedTeamID
        operationTask = Task {
            do {
                let destination = try await VerifiedUpdateWorker.installer(
                    manifest: manifest,
                    source: source,
                    publicKey: signingKey,
                    expectedTeamID: teamID
                )
                // Cancellation can arrive after the worker's final check and
                // before this continuation resumes on the main actor.
                if Task.isCancelled {
                    await VerifiedUpdateWorker.removeFile(at: destination)
                    return
                }
                state = .ready
                NSWorkspace.shared.open(destination)
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                state = .failed("Instalador rechazado: \(error.localizedDescription)")
            }
        }
    }

    func cancelOperation() {
        operationTask?.cancel()
        operationTask = nil
        state = availableManifest.map { .available($0.version) } ?? .idle
    }
}

/// File I/O, cryptographic verification, and Security.framework calls run on
/// the generic executor. The main actor only publishes UI state and opens the
/// completely verified installer.
private enum VerifiedUpdateWorker {
    @concurrent
    static func manifest(from url: URL, publicKey: String) async throws -> SignedUpdateManifest {
        let data = try await BoundedUpdateTransfer.data(from: url)
        try Task.checkCancellation()
        let manifest = try JSONDecoder().decode(SignedUpdateManifest.self, from: data)
        try validate(manifest, publicKey: publicKey)
        try Task.checkCancellation()
        return manifest
    }

    @concurrent
    static func installer(
        manifest: SignedUpdateManifest,
        source: URL,
        publicKey: String,
        expectedTeamID: String
    ) async throws -> URL {
        try Task.checkCancellation()
        try validate(manifest, publicKey: publicKey)
        guard !expectedTeamID.isEmpty else { throw UpdateError.missingTeamIdentity }
        let updates = AppDataLocations.applicationSupportDirectory
            .appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(
            at: updates,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: updates.path)
        let download = try await BoundedUpdateTransfer.download(from: source, temporaryDirectory: updates)
        defer { try? FileManager.default.removeItem(at: download.url) }
        try Task.checkCancellation()
        guard download.sha256 == manifest.sha256.lowercased() else { throw UpdateError.hashMismatch }
        try verifyDeveloperSignature(at: download.url, expectedTeamID: expectedTeamID)
        try Task.checkCancellation()

        // A unique verified path prevents the cleanup of a cancelled request
        // from deleting a newer download of the same release.
        let destination = updates.appendingPathComponent("VentiladorMacOS-\(manifest.version)-\(UUID().uuidString).dmg")
        var installed = false
        do {
            // The temporary and verified files share a private directory, so
            // the final publication is a rename instead of another 2 GB copy.
            try FileManager.default.moveItem(at: download.url, to: destination)
            installed = true
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            try Task.checkCancellation()
            return destination
        } catch {
            if installed { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
    }

    @concurrent
    static func removeFile(at url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }

    private static func validate(_ manifest: SignedUpdateManifest, publicKey: String) throws {
        guard manifest.verify(publicKeyBase64: publicKey) else { throw UpdateError.invalidSignature }
        guard UpdateManifestPolicy.isStructurallyValid(manifest) else { throw UpdateError.invalidManifest }
        guard manifest.minimumOS <= ProcessInfo.processInfo.operatingSystemVersion.majorVersion else {
            throw UpdateError.unsupportedOS
        }
    }

    private static func verifyDeveloperSignature(at url: URL, expectedTeamID: String) throws {
        guard !expectedTeamID.isEmpty else { throw UpdateError.missingTeamIdentity }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.invalidDeveloperSignature
        }
        let requirementText = "anchor apple generic and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw UpdateError.invalidDeveloperSignature
        }
    }

}

private enum UpdateError: LocalizedError {
    case invalidResponse, invalidSignature, hashMismatch, unsupportedOS
    case invalidManifest, missingTeamIdentity, invalidDeveloperSignature

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "respuesta de red inválida"
        case .invalidSignature: "firma Ed25519 inválida"
        case .hashMismatch: "el hash SHA-256 no coincide"
        case .unsupportedOS: "la actualización requiere un macOS posterior"
        case .invalidManifest: "manifiesto inválido"
        case .missingTeamIdentity: "la compilación no declara Team ID"
        case .invalidDeveloperSignature: "firma Developer ID inválida"
        }
    }
}
