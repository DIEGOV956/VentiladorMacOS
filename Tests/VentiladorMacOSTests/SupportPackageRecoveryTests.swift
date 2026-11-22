import Foundation
import XCTest
@testable import VentiladorMacOS

@MainActor
final class SupportPackageRecoveryTests: XCTestCase {
    private func withWorkspace(_ operation: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SupportRecovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await operation(directory)
    }

    private var report: SupportDiagnosticReport {
        SupportDiagnosticReport(
            schemaVersion: 2, generatedAt: Date(), appVersion: "test", buildNumber: "0",
            compatibility: SystemCompatibilityReport(
                modelIdentifier: "TestMac", cpuBrand: "Apple M", chipGeneration: .mSeries,
                osVersion: "test", osMajorVersion: 27, isSupportedOS: true,
                isSupportedArchitecture: true, status: "test"
            ),
            smcConnected: false, fanControlAuthorized: false, helperStatus: "test",
            helperDiagnostics: nil, fans: [], sensors: [], selectedProfile: "test",
            profileCount: 0, predictiveSamples: 0, predictiveConfidence: 0,
            predictiveRMSECelsius: nil, predictiveMAECelsius: nil, predictiveBiasCelsius: nil,
            predictiveValidatedConfidence: 0,
            hardwareCalibration: MacModelThermalCalibrationPolicy.profile(
                modelIdentifier: "TestMac", fanCount: 1, historicalRiskScore: 0, ambientOffset: 0
            ),
            controlEvaluation: .empty, adaptiveSafetyFallbackActive: false,
            maximumProcessRSSMB: 0, activeWorkloadCPUFraction: 0,
            gpuWorkloadEvidence: false, history: [:]
        )
    }

    func testFailedArchivePreservesExistingDestinationAndCleansStaging() async throws {
        try await withWorkspace { directory in
            let destination = directory.appendingPathComponent("support.zip")
            let original = Data("previous support archive".utf8)
            try original.write(to: destination)
            let history = PersistentThermalHistory(fileURL: directory.appendingPathComponent("history.csv"))
            let builder = SupportPackageBuilder(archiveExecutableURL: URL(fileURLWithPath: "/usr/bin/false"))
            do {
                try await builder.build(report: report, historyStore: history, destination: destination)
                XCTFail("A failed archiver must be reported")
            } catch {
                XCTAssertEqual(try Data(contentsOf: destination), original)
            }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertFalse(remaining.contains { $0.hasPrefix(".VentiladorSupport-") })
        }
    }

    func testSuccessfulArchiveReplacesExistingDestinationWithPrivateZIP() async throws {
        try await withWorkspace { directory in
            let destination = directory.appendingPathComponent("support.zip")
            try Data("previous archive".utf8).write(to: destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
            let history = PersistentThermalHistory(fileURL: directory.appendingPathComponent("history.csv"))
            try await SupportPackageBuilder.shared.build(report: report, historyStore: history, destination: destination)
            XCTAssertEqual(Array(try Data(contentsOf: destination).prefix(4)), [0x50, 0x4b, 0x03, 0x04])
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertFalse(remaining.contains { $0.hasPrefix(".VentiladorSupport-") })
        }
    }

    func testFailedPublicationPreservesExistingDirectory() async throws {
        try await withWorkspace { directory in
            let destination = directory.appendingPathComponent("support.zip", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let existingFile = destination.appendingPathComponent("keep.txt")
            let original = Data("keep this file".utf8)
            try original.write(to: existingFile)
            let history = PersistentThermalHistory(fileURL: directory.appendingPathComponent("history.csv"))
            do {
                try await SupportPackageBuilder.shared.build(report: report, historyStore: history, destination: destination)
                XCTFail("An archive cannot replace a directory")
            } catch {
                XCTAssertEqual(try Data(contentsOf: existingFile), original)
            }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertFalse(remaining.contains { $0.hasPrefix(".VentiladorSupport-") })
        }
    }

    func testArchiveDeadlinePreservesDestinationAndCleansStaging() async throws {
        try await withWorkspace { directory in
            let destination = directory.appendingPathComponent("support.zip")
            let original = Data("previous support archive".utf8)
            try original.write(to: destination)
            let executable = directory.appendingPathComponent("stuck-archiver")
            try Data("#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 30\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            let history = PersistentThermalHistory(fileURL: directory.appendingPathComponent("history.csv"))
            let builder = SupportPackageBuilder(archiveExecutableURL: executable, archiveTimeout: .milliseconds(200))
            do {
                try await builder.build(report: report, historyStore: history, destination: destination)
                XCTFail("A stuck archiver must time out")
            } catch { XCTAssertEqual((error as? POSIXError)?.code, .ETIMEDOUT) }
            XCTAssertEqual(try Data(contentsOf: destination), original)
            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertFalse(remaining.contains { $0.hasPrefix(".VentiladorSupport-") })
        }
    }
}
