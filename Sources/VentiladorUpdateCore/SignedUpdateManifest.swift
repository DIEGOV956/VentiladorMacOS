import Foundation
import CryptoKit

public struct SignedUpdateManifest: Codable, Sendable, Equatable {
    public var version: String
    public var build: Int
    public var minimumOS: Int
    public var downloadURL: String
    public var sha256: String
    public var releaseNotes: String
    public var publishedAt: String
    public var signature: String

    public init(
        version: String,
        build: Int,
        minimumOS: Int,
        downloadURL: String,
        sha256: String,
        releaseNotes: String,
        publishedAt: String,
        signature: String = ""
    ) {
        self.version = version
        self.build = build
        self.minimumOS = minimumOS
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.releaseNotes = releaseNotes
        self.publishedAt = publishedAt
        self.signature = signature
    }

    public var canonicalData: Data {
        let escapedNotes = sanitizeField(releaseNotes)
        let escapedVersion = sanitizeField(version)
        let escapedURL = sanitizeField(downloadURL)
        let escapedHash = sanitizeField(sha256.lowercased())
        let escapedPublishedAt = sanitizeField(publishedAt)
        let payload = [
            "version=\(escapedVersion)",
            "build=\(build)",
            "minimumOS=\(minimumOS)",
            "downloadURL=\(escapedURL)",
            "sha256=\(escapedHash)",
            "releaseNotes=\(escapedNotes)",
            "publishedAt=\(escapedPublishedAt)"
        ].joined(separator: "\n")
        return Data(payload.utf8)
    }

    private func sanitizeField(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    public func verify(publicKeyBase64: String) -> Bool {
        guard let keyData = Data(base64Encoded: publicKeyBase64), keyData.count == 32,
              let signatureData = Data(base64Encoded: signature), signatureData.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return false
        }
        return key.isValidSignature(signatureData, for: canonicalData)
    }

    public mutating func sign(privateKeyData: Data) throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
        signature = try key.signature(for: canonicalData).base64EncodedString()
    }
}

/// Structural checks complement signature verification; neither replaces the
/// other. Keep the URL rules shared with initial requests and redirects.
public enum UpdateManifestPolicy {
    public static func isStructurallyValid(_ manifest: SignedUpdateManifest) -> Bool {
        guard manifest.build > 0,
              manifest.minimumOS > 0,
              manifest.version.utf8.count <= 32,
              UpdateVersionComparator.isValid(manifest.version),
              manifest.sha256.utf8.count == 64,
              manifest.sha256.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
              }),
              let downloadURL = URL(string: manifest.downloadURL),
              isHTTPSResourceURL(downloadURL) else { return false }
        return true
    }

    public static func isHTTPSResourceURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        if let port = url.port, !(1...65535).contains(port) { return false }
        return true
    }
}

public enum UpdateVersionComparator {
    public static func isValid(_ version: String) -> Bool {
        components(version) != nil
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, with: current) == .orderedDescending
    }

    public static func isNewer(
        _ candidate: String,
        build candidateBuild: Int,
        than current: String,
        build currentBuild: Int
    ) -> Bool {
        guard candidateBuild > 0, currentBuild >= 0,
              let ordering = compare(candidate, with: current) else {
            return false
        }
        switch ordering {
        case .orderedDescending:
            return true
        case .orderedSame:
            return candidateBuild > currentBuild
        case .orderedAscending:
            return false
        }
    }

    private static func compare(_ candidate: String, with current: String) -> ComparisonResult? {
        guard let lhs = components(candidate), let rhs = components(current) else {
            return nil
        }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right {
                return left > right ? .orderedDescending : .orderedAscending
            }
        }
        return .orderedSame
    }

    private static func components(_ version: String) -> [Int]? {
        guard !version.isEmpty, version.utf8.count <= 128 else { return nil }
        let rawComponents = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawComponents.isEmpty, rawComponents.count <= 16 else { return nil }

        var result: [Int] = []
        result.reserveCapacity(rawComponents.count)
        for component in rawComponents {
            guard !component.isEmpty,
                  component.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(component) else {
                return nil
            }
            result.append(value)
        }
        return result
    }
}
