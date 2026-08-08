import Foundation
import CryptoKit
import Darwin
import VentiladorUpdateCore

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("Error: \(message)\n").utf8))
    exit(64)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    fail("use generate, public, sign, or create")
}

switch command {
case "generate":
    guard arguments.count == 2 else { fail("generate requires a private-key path") }
    let destination = URL(fileURLWithPath: arguments[1])
    guard !FileManager.default.fileExists(atPath: destination.path) else {
        fail("refusing to overwrite an existing private key")
    }
    let key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(),
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    try key.rawRepresentation.write(to: destination, options: [.atomic, .completeFileProtection])
    guard chmod(destination.path, 0o600) == 0 else { fail("could not set private-key permissions") }
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard arguments.count == 3 else { fail("sign requires private-key and manifest paths") }
    let keyData = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
    guard keyData.count == 32 else { fail("private key must contain 32 raw bytes") }
    let manifestURL = URL(fileURLWithPath: arguments[2])
    var manifest = try JSONDecoder().decode(
        SignedUpdateManifest.self,
        from: Data(contentsOf: manifestURL)
    )
    try manifest.sign(privateKeyData: keyData)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    print("Signed \(manifest.version) (\(manifest.build))")

case "public":
    guard arguments.count == 2 else { fail("public requires a private-key path") }
    let keyData = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "create":
    guard arguments.count == 10 else {
        fail("create <key> <output> <version> <build> <minimum-os> <download-url> <sha256> <published-at> <notes>")
    }
    let keyData = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
    guard let build = Int(arguments[4]), let minimumOS = Int(arguments[5]) else {
        fail("build and minimum-os must be integers")
    }
    var manifest = SignedUpdateManifest(
        version: arguments[3],
        build: build,
        minimumOS: minimumOS,
        downloadURL: arguments[6],
        sha256: arguments[7],
        releaseNotes: arguments[9],
        publishedAt: arguments[8]
    )
    try manifest.sign(privateKeyData: keyData)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(manifest).write(
        to: URL(fileURLWithPath: arguments[2]),
        options: .atomic
    )
    print("Created signed update manifest for \(manifest.version)")

default:
    fail("unknown command \(command)")
}
