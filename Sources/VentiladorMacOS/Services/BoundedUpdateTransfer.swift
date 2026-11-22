import Foundation
import CryptoKit
import VentiladorUpdateCore

struct BoundedUpdateDownload: Sendable {
    let url: URL
    let sha256: String
    let byteCount: Int64
}

enum UpdateTransferError: LocalizedError, Equatable {
    case invalidResponse
    case sizeLimitExceeded
    case contentLengthMismatch
    case couldNotCreateTemporaryFile

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "respuesta de red inválida".localized
        case .sizeLimitExceeded: "la descarga supera el tamaño permitido".localized
        case .contentLengthMismatch: "el tamaño recibido no coincide con el anunciado".localized
        case .couldNotCreateTemporaryFile: "no se pudo crear el archivo temporal".localized
        }
    }
}

/// Uses a data-task delegate instead of URLSession's unbounded convenience
/// APIs. Both declared and actual byte counts are checked before accepting a
/// chunk, including responses without Content-Length. Each transfer owns a
/// serial delegate queue; its lock also synchronizes cancellation from Swift.
enum BoundedUpdateTransfer {
    static let maximumManifestBytes: Int64 = 256 * 1024
    static let maximumInstallerBytes: Int64 = 2_000_000_000

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static func data(
        from url: URL,
        maximumBytes: Int64 = maximumManifestBytes,
        configuration: URLSessionConfiguration = configuration()
    ) async throws -> Data {
        let transfer = UpdateTransferDelegate(
            url: url,
            maximumBytes: maximumBytes,
            configuration: configuration,
            output: .data
        )
        guard case .data(let data) = try await transfer.run() else {
            throw UpdateTransferError.invalidResponse
        }
        return data
    }

    static func download(
        from url: URL,
        maximumBytes: Int64 = maximumInstallerBytes,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        configuration: URLSessionConfiguration = configuration()
    ) async throws -> BoundedUpdateDownload {
        let transfer = UpdateTransferDelegate(
            url: url,
            maximumBytes: maximumBytes,
            configuration: configuration,
            output: .file(temporaryDirectory)
        )
        guard case .file(let download) = try await transfer.run() else {
            throw UpdateTransferError.invalidResponse
        }
        return download
    }
}

private final class UpdateTransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Output {
        case data
        case file(URL)
    }

    enum Value: Sendable {
        case data(Data)
        case file(BoundedUpdateDownload)
    }

    private let lock = NSLock()
    private let url: URL
    private let maximumBytes: Int64
    private let configuration: URLSessionConfiguration
    private let output: Output
    private var continuation: CheckedContinuation<Value, any Error>?
    private var terminalResult: Result<Value, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var responseAccepted = false
    private var expectedBodyBytes: Int64?
    private var receivedBytes: Int64 = 0
    private var buffer = Data()
    private var hasher = SHA256()
    private var fileHandle: FileHandle?
    private var temporaryURL: URL?

    init(url: URL, maximumBytes: Int64, configuration: URLSessionConfiguration, output: Output) {
        self.url = url
        self.maximumBytes = maximumBytes
        self.configuration = configuration
        self.output = output
    }

    func run() async throws -> Value {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                start(continuation)
            }
        } onCancel: {
            self.complete(.failure(CancellationError()))
        }
    }

    private func start(_ continuation: CheckedContinuation<Value, any Error>) {
        lock.lock()
        if let terminalResult {
            lock.unlock()
            continuation.resume(with: terminalResult)
            return
        }
        self.continuation = continuation
        guard maximumBytes > 0, UpdateManifestPolicy.isHTTPSResourceURL(url) else {
            lock.unlock()
            complete(.failure(UpdateTransferError.invalidResponse))
            return
        }
        do {
            if case .file(let directory) = output {
                let target = directory.appendingPathComponent("VentiladorUpdate-\(UUID().uuidString).dmg")
                guard FileManager.default.createFile(
                    atPath: target.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                ) else { throw UpdateTransferError.couldNotCreateTemporaryFile }
                temporaryURL = target
                fileHandle = try FileHandle(forWritingTo: target)
            }
            let queue = OperationQueue()
            queue.name = "com.teamstat.VentiladorMacOS.update-transfer"
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .utility
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            self.session = session
            let task = session.dataTask(with: url)
            self.task = task
            task.resume()
            lock.unlock()
        } catch {
            lock.unlock()
            complete(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let redirectedURL = request.url,
              UpdateManifestPolicy.isHTTPSResourceURL(redirectedURL) else {
            complete(.failure(UpdateTransferError.invalidResponse))
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let responseURL = http.url,
              UpdateManifestPolicy.isHTTPSResourceURL(responseURL) else {
            complete(.failure(UpdateTransferError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= maximumBytes else {
            complete(.failure(UpdateTransferError.sizeLimitExceeded))
            completionHandler(.cancel)
            return
        }
        // URLSession delivers decoded chunks for compressed responses, while
        // Content-Length describes their encoded bytes. Compare lengths only
        // when the body is delivered without a content encoding.
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasIdentityEncoding = encoding == nil || encoding == "" || encoding == "identity"
        lock.lock()
        let active = terminalResult == nil
        if active {
            responseAccepted = true
            expectedBodyBytes = hasIdentityEncoding && response.expectedContentLength >= 0
                ? response.expectedContentLength : nil
        }
        lock.unlock()
        completionHandler(active ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard terminalResult == nil else { lock.unlock(); return }
        guard responseAccepted else {
            lock.unlock()
            complete(.failure(UpdateTransferError.invalidResponse))
            return
        }
        // Subtraction avoids overflow, and the offending chunk is never
        // appended, hashed, or written to disk.
        guard Int64(data.count) <= maximumBytes - receivedBytes else {
            lock.unlock()
            complete(.failure(UpdateTransferError.sizeLimitExceeded))
            return
        }
        if let expectedBodyBytes, Int64(data.count) > expectedBodyBytes - receivedBytes {
            lock.unlock()
            complete(.failure(UpdateTransferError.contentLengthMismatch))
            return
        }
        do {
            switch output {
            case .data: buffer.append(data)
            case .file: try fileHandle?.write(contentsOf: data)
            }
            hasher.update(data: data)
            receivedBytes += Int64(data.count)
            lock.unlock()
        } catch {
            lock.unlock()
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            complete(.failure(error))
            return
        }
        lock.lock()
        guard terminalResult == nil else { lock.unlock(); return }
        guard responseAccepted, receivedBytes > 0 else {
            lock.unlock()
            complete(.failure(UpdateTransferError.invalidResponse))
            return
        }
        guard expectedBodyBytes == nil || expectedBodyBytes == receivedBytes else {
            lock.unlock()
            complete(.failure(UpdateTransferError.contentLengthMismatch))
            return
        }
        do {
            try fileHandle?.close()
            fileHandle = nil
            let value: Value
            switch output {
            case .data:
                value = .data(buffer)
            case .file:
                guard let temporaryURL else { throw UpdateTransferError.couldNotCreateTemporaryFile }
                value = .file(BoundedUpdateDownload(
                    url: temporaryURL,
                    sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
                    byteCount: receivedBytes
                ))
            }
            lock.unlock()
            complete(.success(value))
        } catch {
            lock.unlock()
            complete(.failure(error))
        }
    }

    private func complete(_ result: Result<Value, any Error>) {
        lock.lock()
        guard terminalResult == nil else { lock.unlock(); return }
        terminalResult = result
        let continuation = continuation
        self.continuation = nil
        let session = session
        self.session = nil
        task = nil
        try? fileHandle?.close()
        fileHandle = nil
        if case .failure = result, let temporaryURL {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
        temporaryURL = nil
        buffer = Data()
        lock.unlock()

        if case .failure = result { session?.invalidateAndCancel() }
        else { session?.finishTasksAndInvalidate() }
        continuation?.resume(with: result)
    }
}
