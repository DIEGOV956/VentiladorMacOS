import Foundation
import Darwin
import XCTest
@testable import VentiladorMacOS

@MainActor
final class AsyncProcessRunnerTests: XCTestCase {
    func testReturnsExitStatusWithoutBlockingTheActor() async throws {
        let success = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"), arguments: []
        )
        let failure = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"), arguments: []
        )
        XCTAssertEqual(success, 0)
        XCTAssertEqual(failure, 1)
    }

    func testLaunchFailureAndInvalidDeadlineAreReported() async throws {
        do {
            _ = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/missing-\(UUID().uuidString)"), arguments: []
            )
            XCTFail("Missing executables must fail")
        } catch { XCTAssertFalse(error is CancellationError) }
        do {
            _ = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], timeout: .zero
            )
            XCTFail("Nonpositive deadlines must fail before launch")
        } catch { XCTAssertEqual((error as? POSIXError)?.code, .EINVAL) }
    }

    func testCapturesOutputPrivatelyAndRefusesToOverwriteExistingFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("stdout.txt")
        let status = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["82%%"],
            standardOutputURL: output
        )
        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "82%")
        let permissions = try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual((permissions?.intValue ?? 0) & 0o777, 0o600)
        do {
            _ = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["replacement"],
                standardOutputURL: output
            )
            XCTFail("Captured output must not overwrite an existing path")
        } catch { XCTAssertEqual((error as? POSIXError)?.code, .EEXIST) }
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "82%")
    }

    func testPreCancelledOperationDoesNotLaunchAChild() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task { @MainActor in
            try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/touch"), arguments: [marker.path]
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation must be reported")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testDeadlineReapsAChildThatIgnoresTermination() async throws {
        try await withMarker { marker in
            do {
                _ = try await AsyncProcessRunner.run(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: stubbornChildArguments(marker),
                    timeout: .seconds(2), terminationGrace: .milliseconds(50)
                )
                XCTFail("A stuck subprocess must time out")
            } catch { XCTAssertEqual((error as? POSIXError)?.code, .ETIMEDOUT) }
            try assertChildHasExited(marker)
        }
    }

    func testCancellationReapsChildBeforeReturningToCaller() async throws {
        try await withMarker { marker in
            let task = Task { @MainActor in
                try await AsyncProcessRunner.run(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: stubbornChildArguments(marker),
                    timeout: .seconds(10), terminationGrace: .milliseconds(50)
                )
            }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !FileManager.default.fileExists(atPath: marker.path) {
                    guard ContinuousClock.now < deadline else {
                        throw POSIXError(.ETIMEDOUT)
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
            } catch {
                task.cancel()
                _ = try? await task.value
                throw error
            }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("Cancellation must be reported")
            } catch { XCTAssertTrue(error is CancellationError) }
            try assertChildHasExited(marker)
        }
    }

    private func stubbornChildArguments(_ marker: URL) -> [String] {
        // Ignore TERM before publishing readiness, then exec so the runner's
        // tracked child remains the only process created by this fixture.
        ["-c", "trap '' TERM; printf '%s' \"$$\" > \"$1\"; exec /bin/sleep 30", "fixture", marker.path]
    }

    private func assertChildHasExited(_ marker: URL) throws {
        let text = try String(contentsOf: marker, encoding: .utf8)
        let pid = try XCTUnwrap(Int32(text))
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(Darwin.kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    private func withMarker(_ operation: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProcessRunner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await operation(directory.appendingPathComponent("child.pid"))
    }
}
