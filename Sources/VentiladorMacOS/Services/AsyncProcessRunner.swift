import Foundation
import Darwin

/// Owns one subprocess until it has exited. Waiting suspends the caller;
/// cancellation and deadlines terminate only the child created by this run.
@MainActor
enum AsyncProcessRunner {
    static func run(
        executableURL: URL,
        arguments: [String],
        timeout: Duration = .seconds(120),
        terminationGrace: Duration = .seconds(1),
        standardOutputURL: URL? = nil
    ) async throws -> Int32 {
        guard timeout > .zero, terminationGrace >= .zero else {
            throw POSIXError(.EINVAL)
        }
        let execution = ProcessExecution(
            executableURL: executableURL,
            arguments: arguments,
            timeout: timeout,
            terminationGrace: terminationGrace,
            standardOutputURL: standardOutputURL
        )
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                execution.start(continuation)
            }
        } onCancel: {
            Task { @MainActor in execution.cancel() }
        }
    }
}

@MainActor
private final class ProcessExecution {
    private let executableURL: URL
    private let arguments: [String]
    private let timeout: Duration
    private let terminationGrace: Duration
    private let standardOutputURL: URL?
    private var childPID: pid_t = 0
    private var exitSource: DispatchSourceProcess?
    private var continuation: CheckedContinuation<Int32, any Error>?
    private var stopError: (any Error)?
    private var deadlineTask: Task<Void, Never>?
    private var terminationTask: Task<Void, Never>?
    private var exitCheckTask: Task<Void, Never>?

    init(executableURL: URL, arguments: [String], timeout: Duration, terminationGrace: Duration, standardOutputURL: URL?) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.timeout = timeout
        self.terminationGrace = terminationGrace
        self.standardOutputURL = standardOutputURL
    }

    func start(_ continuation: CheckedContinuation<Int32, any Error>) {
        self.continuation = continuation
        guard !Task.isCancelled else {
            finish(.failure(CancellationError()))
            return
        }
        do {
            childPID = try spawnChild()
            let source = DispatchSource.makeProcessSource(
                identifier: childPID, eventMask: .exit, queue: .global(qos: .utility)
            )
            source.setEventHandler { @Sendable [weak self] in
                Task { @MainActor in self?.observeExit() }
            }
            exitSource = source
            source.activate()
            deadlineTask = Task { @MainActor [weak self, timeout] in
                do { try await Task.sleep(for: timeout) } catch { return }
                self?.deadlineExpired()
            }
            // Handle children that exited before the dispatch source armed.
            _ = reapIfExited()
        } catch {
            finish(.failure(error))
        }
    }

    func cancel() {
        requestTermination(error: CancellationError())
    }

    private func deadlineExpired() {
        guard continuation != nil else { return }
        guard !reapIfExited() else { return }
        requestTermination(error: POSIXError(.ETIMEDOUT))
    }

    private func requestTermination(error: any Error) {
        guard continuation != nil, stopError == nil else { return }
        stopError = error
        deadlineTask?.cancel()
        guard !reapIfExited() else { return }
        _ = Darwin.kill(childPID, SIGTERM)
        // Archivers normally honor SIGTERM. A stuck child must also have a
        // bounded shutdown; wait for its termination callback before allowing
        // the caller to remove staging files or start another publication.
        terminationTask = Task { @MainActor [weak self, terminationGrace] in
            do { try await Task.sleep(for: terminationGrace) } catch { return }
            guard let self, self.continuation != nil, self.childPID > 0 else { return }
            // This actor alone reaps the child. Its PID cannot be reused
            // between the ownership check and this signal, even if it exited.
            _ = Darwin.kill(self.childPID, SIGKILL)
            self.observeExit()
        }
    }

    private func observeExit() {
        guard !reapIfExited(), exitCheckTask == nil else { return }
        exitCheckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            guard let self else { return }
            self.exitCheckTask = nil
            self.observeExit()
        }
    }

    /// waitpid never blocks the actor. Keeping reaping and signaling on the
    /// same actor prevents the PID-reuse race of an independently reaped child.
    @discardableResult
    private func reapIfExited() -> Bool {
        guard childPID > 0 else { return true }
        var status: Int32 = 0
        let result = Darwin.waitpid(childPID, &status, WNOHANG)
        let errorCode = errno
        if result == 0 || (result == -1 && errorCode == EINTR) { return false }
        childPID = 0
        if result == -1 {
            finish(.failure(POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .ECHILD)))
            return true
        }
        // Darwin's wait status stores the terminating signal in the low seven
        // bits and a normal exit code in the following byte (sys/wait.h).
        let signal = status & 0x7f
        let exitStatus = signal == 0 ? (status >> 8) & 0xff : signal
        if let stopError {
            finish(.failure(stopError))
        } else {
            finish(.success(exitStatus))
        }
        return true
    }

    private func spawnChild() throws -> pid_t {
        let path = executableURL.path
        let strings = [path] + arguments
        guard executableURL.isFileURL, !path.isEmpty,
              strings.allSatisfy({ !$0.utf8.contains(0) }) else { throw POSIXError(.EINVAL) }
        if let standardOutputURL {
            guard standardOutputURL.isFileURL, !standardOutputURL.path.isEmpty,
                  !standardOutputURL.path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        }
        var argv: [UnsafeMutablePointer<CChar>?] = []
        defer { for pointer in argv { free(pointer) } }
        for string in strings {
            guard let pointer = strdup(string) else { throw POSIXError(.ENOMEM) }
            argv.append(pointer)
        }
        argv.append(nil)
        var environment: [UnsafeMutablePointer<CChar>?] = []
        defer { for pointer in environment { free(pointer) } }
        for (key, value) in ProcessInfo.processInfo.environment {
            guard let pointer = strdup("\(key)=\(value)") else { throw POSIXError(.ENOMEM) }
            environment.append(pointer)
        }
        environment.append(nil)
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
        // Do not inherit the app's open files or wait for terminal input.
        // File output avoids a full pipe blocking the child. Callers own its
        // private directory and must bound reads and remove it after exit.
        for descriptor in Int32(0)...Int32(2) {
            if descriptor == STDOUT_FILENO, let standardOutputURL {
                try check(posix_spawn_file_actions_addopen(
                    &actions, descriptor, standardOutputURL.path,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)
                ))
            } else {
                try check(posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0))
            }
        }
        var pid: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return EINVAL }
            return environment.withUnsafeMutableBufferPointer { environmentBuffer in
                guard let environmentBase = environmentBuffer.baseAddress else { return EINVAL }
                return posix_spawn(&pid, path, &actions, &attributes, base, environmentBase)
            }
        }
        try check(result)
        return pid
    }

    private func check(_ status: Int32) throws {
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
    }

    private func finish(_ result: Result<Int32, any Error>) {
        guard let pending = continuation else { return }
        continuation = nil
        deadlineTask?.cancel()
        terminationTask?.cancel()
        exitCheckTask?.cancel()
        deadlineTask = nil
        terminationTask = nil
        exitCheckTask = nil
        exitSource?.cancel()
        exitSource = nil
        pending.resume(with: result)
    }
}
