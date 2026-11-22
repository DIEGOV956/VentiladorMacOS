import XCTest
import CryptoKit
@testable import VentiladorMacOS

@MainActor
final class UpdateTransferTests: XCTestCase {
    func testUnknownLengthManifestStopsBeforeAcceptingOversizedChunk() async throws {
        let url = makeURL()
        UpdateTestURLProtocol.scripts.set(
            .init(chunks: [Data(repeating: 1, count: 8), Data(repeating: 2, count: 8)]),
            for: url
        )
        defer { UpdateTestURLProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.data(from: url, maximumBytes: 12, configuration: configuration())
            XCTFail("A response without Content-Length must still respect the limit")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .sizeLimitExceeded)
        }
    }

    func testDeclaredOversizedResponseIsRejectedBeforeBody() async throws {
        let url = makeURL()
        UpdateTestURLProtocol.scripts.set(
            .init(chunks: [Data([1])], declaredLength: 100),
            for: url
        )
        defer { UpdateTestURLProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.data(from: url, maximumBytes: 12, configuration: configuration())
            XCTFail("A declared size exceeding the limit must fail")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .sizeLimitExceeded)
        }
    }

    func testDownloadHashesAllChunksAndKeepsPrivateFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let chunks = [Data("first-".utf8), Data(repeating: 0xa5, count: 4_097), Data("-last".utf8)]
        let payload = chunks.reduce(into: Data()) { $0.append($1) }
        let url = makeURL()
        UpdateTestURLProtocol.scripts.set(.init(chunks: chunks), for: url)
        defer { UpdateTestURLProtocol.scripts.remove(url) }

        let downloaded = try await BoundedUpdateTransfer.download(
            from: url,
            maximumBytes: Int64(payload.count),
            temporaryDirectory: directory,
            configuration: configuration()
        )
        XCTAssertEqual(downloaded.byteCount, Int64(payload.count))
        XCTAssertEqual(downloaded.sha256, SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(try Data(contentsOf: downloaded.url), payload)
        let attributes = try FileManager.default.attributesOfItem(atPath: downloaded.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testUnknownLengthOversizedDownloadRemovesPartialFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = makeURL()
        UpdateTestURLProtocol.scripts.set(
            .init(chunks: [Data(repeating: 1, count: 8), Data(repeating: 2, count: 8)]),
            for: url
        )
        defer { UpdateTestURLProtocol.scripts.remove(url) }
        do {
            _ = try await BoundedUpdateTransfer.download(
                from: url,
                maximumBytes: 12,
                temporaryDirectory: directory,
                configuration: configuration()
            )
            XCTFail("An unknown-length installer must stop at its byte budget")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .sizeLimitExceeded)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testCancellationStopsNetworkAndRemovesPartialDownload() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = makeURL()
        let chunkSent = expectation(description: "Received the first chunk")
        let stopped = expectation(description: "Cancelled network task")
        UpdateTestURLProtocol.scripts.set(
            .init(
                chunks: [Data(repeating: 0x7f, count: 4_096)],
                finish: false,
                onChunk: { chunkSent.fulfill() },
                onStop: { stopped.fulfill() }
            ),
            for: url
        )
        defer { UpdateTestURLProtocol.scripts.remove(url) }
        let configuration = configuration()
        let task = Task {
            try await BoundedUpdateTransfer.download(
                from: url,
                maximumBytes: 8_192,
                temporaryDirectory: directory,
                configuration: configuration
            )
        }
        await fulfillment(of: [chunkSent], timeout: 3)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("The cancelled transfer must not produce an installer")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testCancellationBeforeTransferCreatesNoFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = configuration()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await BoundedUpdateTransfer.download(
                from: makeURL(),
                temporaryDirectory: directory,
                configuration: configuration
            )
        }
        do {
            _ = try await task.value
            XCTFail("A pre-cancelled transfer must not start")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testTransferRejectsPlainHTTPBeforeNetwork() async throws {
        do {
            _ = try await BoundedUpdateTransfer.data(
                from: URL(string: "http://update.test/manifest")!,
                configuration: configuration()
            )
            XCTFail("The channel must stay HTTPS")
        } catch {
            XCTAssertEqual(error as? UpdateTransferError, .invalidResponse)
        }
    }

    private func configuration() -> URLSessionConfiguration {
        let configuration = BoundedUpdateTransfer.configuration()
        configuration.protocolClasses = [UpdateTestURLProtocol.self]
        return configuration
    }

    private func makeURL() -> URL { URL(string: "https://update.test/\(UUID().uuidString)")! }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateTransferTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private struct UpdateTestScript: Sendable {
    let chunks: [Data]
    var declaredLength: Int? = nil
    var finish = true
    var onChunk: (@Sendable () -> Void)? = nil
    var onStop: (@Sendable () -> Void)? = nil
}

private final class UpdateTestScripts: @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [URL: UpdateTestScript] = [:]

    func set(_ script: UpdateTestScript, for url: URL) { lock.withLock { scripts[url] = script } }
    func get(_ url: URL) -> UpdateTestScript? { lock.withLock { scripts[url] } }
    func remove(_ url: URL) { _ = lock.withLock { scripts.removeValue(forKey: url) } }
}

private final class UpdateTestURLProtocol: URLProtocol, @unchecked Sendable {
    static let scripts = UpdateTestScripts()
    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "update.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let script = Self.scripts.get(url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let headers = script.declaredLength.map { ["Content-Length": String($0)] }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in script.chunks {
            guard !lock.withLock({ stopped }) else { return }
            client?.urlProtocol(self, didLoad: chunk)
            script.onChunk?()
        }
        if script.finish { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        let first = lock.withLock {
            let first = !stopped
            stopped = true
            return first
        }
        if first, let url = request.url { Self.scripts.get(url)?.onStop?() }
    }
}
