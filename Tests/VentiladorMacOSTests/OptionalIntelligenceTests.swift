import XCTest
@testable import VentiladorMacOS

final class OptionalIntelligenceTests: XCTestCase {
    func testUnavailableModelReturnsDeterministicFactsWithoutGeneration() async throws {
        let generator = LearningSummaryGenerator(
            availability: { _ in .modelNotReady },
            selectFacts: { _ in
                XCTFail("An unavailable model must not be loaded")
                return []
            })
        let input = LearningSummaryInput(
            observationCount: 123, learnedApplicationCount: 4,
            neuralTrainingCount: 50, cumulativeRMSECelsius: 6.25, language: .english)
        let result = try await LearningSummaryService(generator: generator).summarize(input)
        XCTAssertEqual(result.source, .deterministic)
        XCTAssertEqual(result.availability, .modelNotReady)
        XCTAssertEqual(result.sentences, LearningSummaryService.facts(for: input).map(\.text))
        XCTAssertTrue(result.sentences.joined().contains("6.25"))
    }

    func testGenerativeSelectionCanOnlyReturnOriginalFactsInChosenOrder() async throws {
        let generator = LearningSummaryGenerator(availability: { _ in .available }, selectFacts: { _ in [2, 0] })
        let input = LearningSummaryInput(
            observationCount: 100, learnedApplicationCount: 3,
            neuralTrainingCount: 80, cumulativeRMSECelsius: 5.25)
        let facts = LearningSummaryService.facts(for: input)
        let result = try await LearningSummaryService(generator: generator).summarize(input)
        XCTAssertEqual(result.source, .foundationModels)
        XCTAssertEqual(result.sentences, [facts[2].text, facts[0].text])
    }

    func testUnknownDuplicateEmptyOrExcessiveSelectionsFallBack() async throws {
        let input = LearningSummaryInput(neuralTrainingCount: 10, cumulativeRMSECelsius: 5)
        for selection in [[99], [-1], [0, 0], [], [0, 1, 2, 3, 4]] {
            let generator = LearningSummaryGenerator(availability: { _ in .available }, selectFacts: { _ in selection })
            let result = try await LearningSummaryService(generator: generator).summarize(input)
            XCTAssertEqual(result.source, .deterministic)
            XCTAssertEqual(result.fallbackReason, .invalidSelection)
        }
    }

    func testInvalidMetricsNeverEnterGeneratedFacts() {
        let input = LearningSummaryInput(
            neuralTrainingCount: 50, cumulativeRMSECelsius: .infinity,
            recentRMSECelsius: .nan, validatedConfidence: 7, historicalP95Celsius: -10, observedHours: -1)
        let facts = LearningSummaryService.facts(for: input)
        XCTAssertEqual(facts.count, 2)
        XCTAssertFalse(facts.map(\.text).joined().lowercased().contains("nan"))
    }

    func testGenerationFailureKeepsUsableDeterministicSummary() async throws {
        struct FixtureFailure: Error {}
        let generator = LearningSummaryGenerator(
            availability: { _ in .available }, selectFacts: { _ in throw FixtureFailure() })
        let result = try await LearningSummaryService(generator: generator).summarize(LearningSummaryInput())
        XCTAssertEqual(result.source, .deterministic)
        XCTAssertEqual(result.fallbackReason, .generationFailed)
        XCTAssertFalse(result.sentences.isEmpty)
    }

    func testCancellationDiscardsInFlightGeneration() async throws {
        let signal = AsyncStream<Void>.makeStream()
        let generator = LearningSummaryGenerator(
            availability: { _ in .available },
            selectFacts: { _ in
                signal.continuation.yield(())
                try await Task.sleep(for: .seconds(30))
                return [0]
            })
        let service = LearningSummaryService(generator: generator)
        let task = Task { try await service.summarize(LearningSummaryInput()) }
        for await _ in signal.stream { break }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled output must not be published")
        } catch is CancellationError {
            // Expected, including when generation wraps a cancellation error.
        }
    }

    func testConcurrentSummaryRequestFallsBackWithoutStartingAnotherGeneration() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let generator = LearningSummaryGenerator(
            availability: { _ in .available },
            selectFacts: { _ in
                started.continuation.yield(())
                for await _ in release.stream { break }
                return [0]
            })
        let service = LearningSummaryService(generator: generator)
        let first = Task { try await service.summarize(LearningSummaryInput()) }
        for await _ in started.stream { break }
        let second = try await service.summarize(LearningSummaryInput())
        XCTAssertEqual(second.source, .deterministic)
        XCTAssertEqual(second.fallbackReason, .busy)
        release.continuation.yield(())
        let completed = try await first.value
        XCTAssertEqual(completed.source, .foundationModels)
    }

    func testExplicitDeterministicRequestNeverStartsGeneration() async throws {
        let generator = LearningSummaryGenerator(
            availability: { _ in .available },
            selectFacts: { _ in
                XCTFail("The person requested the factual report without generation")
                return []
            })
        let result = try await LearningSummaryService(generator: generator)
            .summarize(LearningSummaryInput(), preferAI: false)
        XCTAssertEqual(result.source, .deterministic)
        XCTAssertEqual(result.fallbackReason, .notRequested)
    }

    func testFingerprintTracksInferenceWeightsWithoutOptimizerOrTrainingMutation() {
        var network = ThermalNeuralNetwork()
        let initial = CoreAIShadowBenchmarkService.fingerprint(network)
        network.trainingSampleCount = 80
        network.layer1.weightMomentum[0][0] += 1
        XCTAssertEqual(CoreAIShadowBenchmarkService.fingerprint(network), initial)
        network.layer1.weights[0][0] += 0.125
        XCTAssertNotEqual(CoreAIShadowBenchmarkService.fingerprint(network), initial)
    }

    func testShadowBaselineWithoutArtifactNeverClaimsCoreAIExecutionOrEnergy() async throws {
        let network = ThermalNeuralNetwork()
        let fingerprint = CoreAIShadowBenchmarkService.fingerprint(network)
        let report = try await CoreAIShadowBenchmarkService().benchmark(network: network, rounds: 2)
        XCTAssertEqual(report.status, .noVerifiedArtifact)
        XCTAssertEqual(report.baseline.inferenceCount, 32)
        XCTAssertTrue(report.baseline.medianMicrosecondsPerInference.isFinite)
        XCTAssertNil(report.baseline.energyNanojoules)
        XCTAssertNil(report.candidate)
        XCTAssertFalse(report.executionDeviceVerified)
        XCTAssertEqual(CoreAIShadowBenchmarkService.fingerprint(network), fingerprint)
    }

    func testShadowBenchmarkRejectsMalformedInputBeforeInference() async throws {
        do {
            _ = try await CoreAIShadowBenchmarkService().benchmark(network: ThermalNeuralNetwork(), features: [[.nan]])
            XCTFail("Malformed features must be rejected")
        } catch CoreAIShadowBenchmarkError.invalidSnapshot {
            // No driver, artifact or persistence access is required.
        }
    }

    func testDynamicGraphParametersFollowTheExported321ValueContract() {
        var network = ThermalNeuralNetwork()
        network.layer1.weights[0][0] = 11
        network.layer1.biases[0] = 12
        network.layer2.weights[0][0] = 21
        network.layer2.biases[0] = 22
        network.layer3.weights[0][0] = 31
        network.layer3.biases[0] = 32
        let parameters = CoreAIShadowBenchmarkService.parameters(network)
        XCTAssertEqual(parameters.count, 321)
        for (index, value) in [(0, 11), (160, 12), (176, 21), (304, 22), (312, 31), (320, 32)] {
            XCTAssertEqual(parameters[index], Float(value))
        }
    }

    func testShadowBenchmarkRejectsUnrepresentableFloatParameters() async throws {
        var network = ThermalNeuralNetwork()
        network.layer3.biases[0] = Double.greatestFiniteMagnitude
        XCTAssertTrue(network.isHealthy)
        do {
            _ = try await CoreAIShadowBenchmarkService().benchmark(network: network)
            XCTFail("A finite Double outside Float32 must never reach Core AI")
        } catch CoreAIShadowBenchmarkError.invalidSnapshot {
            // Core AI graph inputs are explicitly Float32.
        }
    }
}
