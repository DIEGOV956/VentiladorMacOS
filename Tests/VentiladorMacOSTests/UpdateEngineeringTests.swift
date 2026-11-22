import Foundation
import XCTest
import CryptoKit
import VentiladorUpdateCore
@testable import VentiladorMacOS

@MainActor
final class UpdateEngineeringTests: XCTestCase {
    func testIdentityManifestRejectsTruncatedBody() async throws {
        let url = makeURL()
        UpdateEngineeringProtocol.scripts.set(.init(chunks: [Data([1, 2, 3])], declaredLength: 8), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.data(from: url, configuration: configuration())
            XCTFail("A successful callback must not hide a truncated identity body")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .contentLengthMismatch)
        }
    }

    func testIdentityInstallerRejectsTruncationAndRemovesPartialFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = makeURL()
        UpdateEngineeringProtocol.scripts.set(.init(chunks: [Data([1, 2, 3])], declaredLength: 8), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.download(
                from: url, temporaryDirectory: directory, configuration: configuration()
            )
            XCTFail("A truncated installer must not be published")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .contentLengthMismatch)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testIdentityBodyMatchingDeclaredLengthIsAccepted() async throws {
        let url = makeURL()
        let payload = Data("complete-body".utf8)
        UpdateEngineeringProtocol.scripts.set(.init(
            chunks: [payload.prefix(4), payload.dropFirst(4)],
            declaredLength: payload.count, encoding: "identity"
        ), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        let result = try await BoundedUpdateTransfer.data(from: url, configuration: configuration())
        XCTAssertEqual(result, payload)
    }

    func testIdentityBodyCannotExceedDeclaredLength() async throws {
        let url = makeURL()
        UpdateEngineeringProtocol.scripts.set(.init(
            chunks: [Data(repeating: 1, count: 4), Data(repeating: 2, count: 4)], declaredLength: 7
        ), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.data(from: url, maximumBytes: 16, configuration: configuration())
            XCTFail("The body must not grow beyond its promised identity length")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .contentLengthMismatch)
        }
    }

    func testDecodedBodyIsNotComparedWithEncodedContentLength() async throws {
        let url = makeURL()
        let decodedPayload = Data("already-decoded-response".utf8)
        // URLProtocol supplies the chunks that the data delegate receives;
        // simulate URLSession's decoded body with a smaller encoded length.
        UpdateEngineeringProtocol.scripts.set(.init(
            chunks: [decodedPayload], declaredLength: 8, encoding: "gzip"
        ), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        let result = try await BoundedUpdateTransfer.data(
            from: url, maximumBytes: 64, configuration: configuration()
        )
        XCTAssertEqual(result, decodedPayload)
    }

    func testDecodedBodyStillRespectsActualByteBudget() async throws {
        let url = makeURL()
        UpdateEngineeringProtocol.scripts.set(.init(
            chunks: [Data(repeating: 1, count: 10), Data(repeating: 2, count: 10)],
            declaredLength: 8, encoding: "gzip"
        ), for: url)
        defer { UpdateEngineeringProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.data(from: url, maximumBytes: 15, configuration: configuration())
            XCTFail("Content encoding must not bypass the decoded-byte limit")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .sizeLimitExceeded)
        }
    }

    func testResourceURLPolicyRejectsHostlessURLsCredentialsAndDowngrades() {
        for raw in [
            "https:installer.dmg", "http://updates.example.test/app.dmg",
            "https://user:password@updates.example.test/app.dmg",
            "https://updates.example.test:0/app.dmg",
            "https://updates.example.test:65536/app.dmg"
        ] {
            if let url = URL(string: raw) {
                XCTAssertFalse(UpdateManifestPolicy.isHTTPSResourceURL(url), raw)
            }
        }
        // Signed downloads may legitimately redirect to another HTTPS CDN.
        XCTAssertTrue(UpdateManifestPolicy.isHTTPSResourceURL(URL(string: "https://updates.example.test/manifest")!))
        XCTAssertTrue(UpdateManifestPolicy.isHTTPSResourceURL(URL(string: "https://cdn.example.test:443/app.dmg?token=release")!))
    }

    func testSignedMalformedManifestsFailStructuralPolicy() throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x37, count: 32))
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let valid = makeManifest()
        var invalid: [SignedUpdateManifest] = []
        var candidate = valid
        candidate.minimumOS = 0
        invalid.append(candidate)
        candidate = valid
        candidate.minimumOS = -1
        invalid.append(candidate)
        candidate = valid
        candidate.build = 0
        invalid.append(candidate)
        candidate = valid
        candidate.version = "1..2"
        invalid.append(candidate)
        candidate = valid
        candidate.sha256 = String(repeating: "Ａ", count: 64)
        invalid.append(candidate)
        candidate = valid
        candidate.sha256 = String(repeating: "g", count: 64)
        invalid.append(candidate)
        for raw in ["https:installer.dmg", "https://user:password@updates.example.test/app.dmg"] {
            candidate = valid
            candidate.downloadURL = raw
            invalid.append(candidate)
        }
        for var manifest in invalid {
            try manifest.sign(privateKeyData: key.rawRepresentation)
            XCTAssertTrue(manifest.verify(publicKeyBase64: publicKey))
            XCTAssertFalse(UpdateManifestPolicy.isStructurallyValid(manifest))
        }
    }

    func testStructuralPolicyDoesNotReplaceCryptographicVerification() throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x51, count: 32))
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        var manifest = makeManifest()
        manifest.sha256 = String(repeating: "A", count: 64)
        try manifest.sign(privateKeyData: key.rawRepresentation)
        XCTAssertTrue(UpdateManifestPolicy.isStructurallyValid(manifest))
        XCTAssertTrue(manifest.verify(publicKeyBase64: publicKey))
        manifest.releaseNotes += " modified"
        XCTAssertTrue(UpdateManifestPolicy.isStructurallyValid(manifest))
        XCTAssertFalse(manifest.verify(publicKeyBase64: publicKey))
    }

    private func makeManifest() -> SignedUpdateManifest {
        SignedUpdateManifest(
            version: "6.8.0", build: 680, minimumOS: 27,
            downloadURL: "https://updates.example.test/app.dmg",
            sha256: String(repeating: "a", count: 64),
            releaseNotes: "Deterministic test release", publishedAt: "2026-10-15T12:00:00Z"
        )
    }

    private func configuration() -> URLSessionConfiguration {
        let result = BoundedUpdateTransfer.configuration()
        result.protocolClasses = [UpdateEngineeringProtocol.self]
        return result
    }

    private func makeURL() -> URL { URL(string: "https://update-engineering.test/\(UUID().uuidString)")! }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateEngineeringTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private struct UpdateEngineeringScript: Sendable {
    let chunks: [Data]
    let declaredLength: Int
    var encoding: String? = nil
}

private final class UpdateEngineeringScripts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL: UpdateEngineeringScript] = [:]
    func set(_ value: UpdateEngineeringScript, for url: URL) { lock.withLock { values[url] = value } }
    func get(_ url: URL) -> UpdateEngineeringScript? { lock.withLock { values[url] } }
    func remove(_ url: URL) { _ = lock.withLock { values.removeValue(forKey: url) } }
}

private final class UpdateEngineeringProtocol: URLProtocol, @unchecked Sendable {
    static let scripts = UpdateEngineeringScripts()
    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "update-engineering.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let script = Self.scripts.get(url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        var headers = ["Content-Length": String(script.declaredLength)]
        if let encoding = script.encoding { headers["Content-Encoding"] = encoding }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in script.chunks {
            guard !lock.withLock({ stopped }) else { return }
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { lock.withLock { stopped = true } }
}
