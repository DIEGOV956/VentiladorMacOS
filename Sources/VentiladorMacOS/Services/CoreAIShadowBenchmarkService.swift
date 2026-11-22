import Foundation
import CoreAI
import CryptoKit
import Darwin

struct NeuralBenchmarkMeasurement: Equatable, Sendable {
    let inferenceCount: Int
    let medianMicrosecondsPerInference: Double
    let processCPUMilliseconds: Double
    /// Neither latency nor available accelerators establish energy use.
    let energyNanojoules: UInt64? = nil
}

struct CoreAIShadowBenchmarkReport: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case noVerifiedArtifact
        case invalidArtifact
        case weightsMismatch
        case incompatibleFunction
        case parityFailed
        case compared
        case runtimeFailed
    }

    let status: Status
    let availableComputeUnits: [String]
    let networkSHA256: String
    let baseline: NeuralBenchmarkMeasurement
    let candidate: NeuralBenchmarkMeasurement?
    let maximumAbsoluteErrorCelsius: Double?
    // Specialization preferences do not prove which unit executed a graph.
    let executionDeviceVerified = false
}

enum CoreAIShadowBenchmarkError: Error { case invalidSnapshot, invalidOutput, busy }

/// Explicit, bounded, read-only comparison. It receives an immutable copy of
/// the current network and never replaces, trains or persists that network.
/// The bundled graph contains no personal weights. Its 321 parameters are
/// supplied in memory for each comparison and are never exported or trained.
actor CoreAIShadowBenchmarkService {
    private var isRunning = false
    static let metadataFingerprintKey = "ventiladorNetworkSHA256"
    static let inputContract = "features10-parameters321-float32-v1"

    static var bundledArtifactURL: URL? {
        Bundle.main.url(forResource: "ThermalShadow", withExtension: "aimodel", subdirectory: "CoreAI")
    }

    func benchmark(
        network: ThermalNeuralNetwork,
        features: [[Double]] = CoreAIShadowBenchmarkService.fixtureFeatures,
        rounds requestedRounds: Int = 20,
        artifactURL: URL? = nil
    ) async throws -> CoreAIShadowBenchmarkReport {
        guard !isRunning else { throw CoreAIShadowBenchmarkError.busy }
        guard network.isHealthy, !features.isEmpty, features.count <= 64,
            features.allSatisfy({ $0.count == 10 && $0.allSatisfy { $0.isFinite && abs($0) <= 2 } })
        else {
            throw CoreAIShadowBenchmarkError.invalidSnapshot
        }
        let parameters = Self.parameters(network)
        guard parameters.count == 321, parameters.allSatisfy(\.isFinite) else {
            throw CoreAIShadowBenchmarkError.invalidSnapshot
        }
        isRunning = true
        defer { isRunning = false }
        let rounds = min(max(requestedRounds, 1), 200)
        try Task.checkCancellation()
        let fingerprint = Self.fingerprint(network)
        let devices = ComputeUnitKind.availableKinds.map { unit in
            switch unit {
            case .cpu: return "CPU"
            case .gpu: return "GPU"
            case .neuralEngine: return "Neural Engine"
            @unknown default: return "Unknown"
            }
        }.sorted()
        let expected = features.map { network.predictReadOnly(features: $0) }
        let baseline = try Self.measureBaseline(network: network, features: features, rounds: rounds)
        func report(
            _ status: CoreAIShadowBenchmarkReport.Status,
            candidate: NeuralBenchmarkMeasurement? = nil,
            error: Double? = nil
        ) -> CoreAIShadowBenchmarkReport {
            CoreAIShadowBenchmarkReport(
                status: status, availableComputeUnits: devices,
                networkSHA256: fingerprint, baseline: baseline, candidate: candidate,
                maximumAbsoluteErrorCelsius: error)
        }
        guard let artifactURL = artifactURL ?? Self.bundledArtifactURL else { return report(.noVerifiedArtifact) }
        guard Self.isBoundedLocalArtifact(artifactURL), AIModelAsset.isValid(at: artifactURL),
            let asset = try? AIModelAsset(contentsOf: artifactURL)
        else { return report(.invalidArtifact) }
        let dynamicParameters = asset.metadata["ventiladorInputContract"] == Self.inputContract
        guard dynamicParameters || asset.metadata[Self.metadataFingerprintKey] == fingerprint else {
            return report(.weightsMismatch)
        }
        do {
            try Task.checkCancellation()
            let model = try await AIModel(contentsOf: artifactURL)
            try Task.checkCancellation()
            guard let descriptor = model.functionDescriptor(for: "predict"),
                descriptor.inputNames == (dynamicParameters ? ["features", "parameters"] : ["features"]),
                descriptor.outputNames == ["temperatureCelsius"],
                descriptor.stateNames.isEmpty,
                let function = try model.loadFunction(named: "predict")
            else { return report(.incompatibleFunction) }
            let parameterInput = dynamicParameters ? NDArray(scalars: parameters, shape: [321]) : nil
            var maximumError = 0.0
            for (index, vector) in features.enumerated() {
                let value = try await Self.predict(function: function, features: vector, parameters: parameterInput)
                maximumError = max(maximumError, abs(value - expected[index]))
            }
            guard maximumError <= 0.05 else { return report(.parityFailed, error: maximumError) }
            // The model is warmed by the parity pass; baseline is warmed too.
            let cpuStart = Self.processCPUSeconds()
            var timings: [Double] = []
            let clock = ContinuousClock()
            for _ in 0..<rounds {
                try Task.checkCancellation()
                let start = clock.now
                for vector in features {
                    let value = try await Self.predict(function: function, features: vector, parameters: parameterInput)
                    guard value.isFinite else { throw CoreAIShadowBenchmarkError.invalidOutput }
                }
                timings.append(Self.seconds(start.duration(to: clock.now)) * 1_000_000 / Double(features.count))
            }
            let candidate = NeuralBenchmarkMeasurement(
                inferenceCount: rounds * features.count,
                medianMicrosecondsPerInference: Self.median(timings),
                processCPUMilliseconds: max(0, Self.processCPUSeconds() - cpuStart) * 1_000)
            return report(.compared, candidate: candidate, error: maximumError)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return report(.runtimeFailed)
        }
    }

    static func fingerprint(_ network: ThermalNeuralNetwork) -> String {
        var bytes = Data("Ventilador/schema2/10-16-8-1/clipped-tanh-GELU/Celsius30-115".utf8)
        for layer in [network.layer1, network.layer2, network.layer3] {
            for value in layer.weights.flatMap({ $0 }) + layer.biases {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
            }
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func parameters(_ network: ThermalNeuralNetwork) -> [Float] {
        [network.layer1, network.layer2, network.layer3].flatMap { layer in
            (layer.weights.flatMap { $0 } + layer.biases).map(Float.init)
        }
    }

    static var fixtureFeatures: [[Double]] {
        (0..<16).map { index in
            let step = Double(index)
            return ThermalNeuralNetwork.extractFeatures(
                startTemp: 35 + step * 3,
                cpuTemp: 40 + step * 4, gpuTemp: 38 + step * 3,
                cpuUsage: step / 15, durationSeconds: step * 40,
                hourOfDay: index, isOnBattery: index.isMultiple(of: 2), workloadFraction: step / 15)
        }
    }

    private static func measureBaseline(
        network: ThermalNeuralNetwork, features: [[Double]], rounds: Int
    ) throws -> NeuralBenchmarkMeasurement {
        // Warm the exact nonmutating path used for the parity reference.
        for vector in features { _ = network.predictReadOnly(features: vector) }
        let cpuStart = processCPUSeconds()
        let clock = ContinuousClock()
        var timings: [Double] = []
        var checksum = 0.0
        for _ in 0..<rounds {
            try Task.checkCancellation()
            let start = clock.now
            for vector in features { checksum += network.predictReadOnly(features: vector) }
            timings.append(seconds(start.duration(to: clock.now)) * 1_000_000 / Double(features.count))
        }
        guard checksum.isFinite else { throw CoreAIShadowBenchmarkError.invalidOutput }
        return NeuralBenchmarkMeasurement(
            inferenceCount: rounds * features.count,
            medianMicrosecondsPerInference: median(timings),
            processCPUMilliseconds: max(0, processCPUSeconds() - cpuStart) * 1_000)
    }

    private static func predict(
        function: InferenceFunction, features: [Double], parameters: NDArray?
    ) async throws -> Double {
        try Task.checkCancellation()
        let input = NDArray(scalars: features.map(Float.init), shape: [1, 10])
        var inputs = ["features": input]
        if let parameters { inputs["parameters"] = parameters }
        var outputs = try await function.run(inputs: inputs)
        try Task.checkCancellation()
        guard let value = outputs.remove("temperatureCelsius"), let array = value.ndArray,
            array.scalarType == .float32, array.shape == [1] || array.shape == [1, 1]
        else {
            throw CoreAIShadowBenchmarkError.invalidOutput
        }
        let output = array.view(as: Float.self).withUnsafePointer { pointer, _, _ in Double(pointer.pointee) }
        guard output.isFinite, (30...115).contains(output) else { throw CoreAIShadowBenchmarkError.invalidOutput }
        return output
    }

    private static func isBoundedLocalArtifact(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension == "aimodel",
            let root = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            root.isDirectory == true, root.isSymbolicLink != true,
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey],
                options: [])
        else { return false }
        var total = 0
        var count = 0
        for case let child as URL in enumerator {
            guard
                let values = try? child.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]),
                values.isSymbolicLink != true
            else { return false }
            count += 1
            guard count <= 256 else { return false }
            if values.isRegularFile == true { total += values.fileSize ?? 0 }
            guard total <= 8 * 1024 * 1024 else { return false }
        }
        return count > 0
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(
            usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}
