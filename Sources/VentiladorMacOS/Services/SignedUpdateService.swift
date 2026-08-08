import Foundation
import AppKit
import CryptoKit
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

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private var publicKey: String {
        Bundle.main.object(forInfoDictionaryKey: "UpdateSigningPublicKey") as? String ?? ""
    }
    private var manifestURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "UpdateManifestURL") as? String else { return nil }
        return URL(string: raw)
    }
    private var expectedTeamID: String {
        Bundle.main.object(forInfoDictionaryKey: "DeveloperTeamIdentifier") as? String ?? ""
    }

    func checkForUpdates() {
        guard state != .checking, state != .downloading else { return }
        guard let manifestURL, manifestURL.scheme == "https", !publicKey.isEmpty else {
            state = .disabled("Canal firmado no configurado en esta compilación")
            return
        }
        state = .checking
        operationTask?.cancel()
        operationTask = Task {
            do {
                let (data, response) = try await session.data(from: manifestURL)
                try Task.checkCancellation()
                guard data.count <= 256 * 1024,
                      let http = response as? HTTPURLResponse,
                      http.statusCode == 200 else {
                    throw UpdateError.invalidResponse
                }
                let manifest = try JSONDecoder().decode(SignedUpdateManifest.self, from: data)
                try validate(manifest)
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
                availableManifest = nil
                if error is CancellationError { return }
                state = .failed("Actualización rechazada: \(error.localizedDescription)")
            }
        }
    }

    func downloadVerifiedUpdate() {
        guard state != .checking, state != .downloading else { return }
        guard let manifest = availableManifest, let source = URL(string: manifest.downloadURL) else { return }
        state = .downloading
        operationTask?.cancel()
        operationTask = Task {
            var destination: URL?
            do {
                let (temporaryURL, response) = try await session.download(from: source)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      http.url?.scheme == "https",
                      http.expectedContentLength <= 2_000_000_000 else {
                    throw UpdateError.invalidResponse
                }
                let size = (try FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 && size <= 2_000_000_000 else { throw UpdateError.invalidResponse }
                let digest = try Self.sha256(of: temporaryURL)
                guard digest == manifest.sha256.lowercased() else { throw UpdateError.hashMismatch }

                let updates = AppDataLocations.applicationSupportDirectory
                    .appendingPathComponent("Updates", isDirectory: true)
                try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
                let verifiedDestination = updates.appendingPathComponent("VentiladorMacOS-\(manifest.version).dmg")
                destination = verifiedDestination
                if FileManager.default.fileExists(atPath: verifiedDestination.path) {
                    try FileManager.default.removeItem(at: verifiedDestination)
                }
                try FileManager.default.moveItem(at: temporaryURL, to: verifiedDestination)
                try verifyDeveloperSignature(at: verifiedDestination)
                state = .ready
                NSWorkspace.shared.open(verifiedDestination)
            } catch {
                if let destination {
                    try? FileManager.default.removeItem(at: destination)
                }
                if error is CancellationError { return }
                state = .failed("Instalador rechazado: \(error.localizedDescription)")
            }
        }
    }

    private func validate(_ manifest: SignedUpdateManifest) throws {
        guard manifest.verify(publicKeyBase64: publicKey) else { throw UpdateError.invalidSignature }
        guard manifest.minimumOS <= ProcessInfo.processInfo.operatingSystemVersion.majorVersion else {
            throw UpdateError.unsupportedOS
        }
        guard manifest.build > 0,
              manifest.version.count <= 32,
              UpdateVersionComparator.isValid(manifest.version),
              manifest.sha256.count == 64,
              manifest.sha256.allSatisfy({ $0.isHexDigit }),
              let downloadURL = URL(string: manifest.downloadURL),
              downloadURL.scheme == "https" else {
            throw UpdateError.invalidManifest
        }
    }

    private func verifyDeveloperSignature(at url: URL) throws {
        guard !expectedTeamID.isEmpty else { throw UpdateError.missingTeamIdentity }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.invalidDeveloperSignature
        }
        let escapedTeam = expectedTeamID.replacingOccurrences(of: "\"", with: "")
        let requirementText = "anchor apple generic and certificate leaf[subject.OU] = \"\(escapedTeam)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw UpdateError.invalidDeveloperSignature
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
