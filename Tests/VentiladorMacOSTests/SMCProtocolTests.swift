import XCTest
@testable import VentiladorSMCCore
import VentiladorXPCProtocol
@testable import VentiladorMacOS

final class SMCProtocolTests: XCTestCase {
    func testUnreadableManualMechanismDoesNotProveAutomaticRelease() {
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: 0, observedForceBit: nil))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: nil, observedForceBit: false))
        XCTAssertTrue(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: 0, observedForceBit: nil,
            forceKeyConfirmedAbsent: true))
        XCTAssertTrue(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: nil, observedForceBit: false,
            modeKeyConfirmedAbsent: true))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: nil, observedForceBit: nil,
            modeKeyConfirmedAbsent: true, forceKeyConfirmedAbsent: true))
    }

    func testDiagnosticReleaseRequiresReadBackOrConfirmedUnsupportedKey() {
        XCTAssertTrue(SMCDiagnosticReleasePolicy.isVerifiedReleased(observedValue: 0,
            keyConfirmedAbsent: false, overridePreviouslyActive: true))
        for value in [UInt32(1), 2, 255] {
            XCTAssertFalse(SMCDiagnosticReleasePolicy.isVerifiedReleased(observedValue: value,
                keyConfirmedAbsent: true, overridePreviouslyActive: false))
        }
        XCTAssertFalse(SMCDiagnosticReleasePolicy.isVerifiedReleased(observedValue: nil,
            keyConfirmedAbsent: false, overridePreviouslyActive: false))
        XCTAssertFalse(SMCDiagnosticReleasePolicy.isVerifiedReleased(observedValue: nil,
            keyConfirmedAbsent: true, overridePreviouslyActive: true))
        XCTAssertTrue(SMCDiagnosticReleasePolicy.isVerifiedReleased(observedValue: nil,
            keyConfirmedAbsent: true, overridePreviouslyActive: false))
    }

    func testWriteBoundaryRejectsUnexpectedMetadataAndModeValues() {
        XCTAssertTrue(SMCWritePolicy.permits(key: "F0Md", type: "ui8 ", size: 1, bytes: [1]))
        XCTAssertTrue(SMCWritePolicy.permits(key: "Ftst", type: "ui8 ", size: 1, bytes: [0]))
        XCTAssertTrue(SMCWritePolicy.permits(key: "FS! ", type: "ui16", size: 2, bytes: [1, 0]))
        XCTAssertTrue(SMCWritePolicy.permits(key: "F0Tg", type: "flt ", size: 4,
            bytes: [0, 0x80, 0xd4, 0x45]))
        XCTAssertFalse(SMCWritePolicy.permits(key: "F0Md", type: "ch8*", size: 1, bytes: [1]))
        XCTAssertFalse(SMCWritePolicy.permits(key: "Ftst", type: "ui8 ", size: 1, bytes: [3]))
        XCTAssertFalse(SMCWritePolicy.permits(key: "F0Md", type: "ui8 ", size: 0, bytes: []))
        XCTAssertFalse(SMCWritePolicy.permits(key: "FS! ", type: "ui32", size: 4, bytes: [0, 0, 0, 1]))
        XCTAssertFalse(SMCWritePolicy.permits(key: "F0Tg", type: "flt ", size: 4,
            bytes: [0, 0, 0x80, 0x7f]))
    }

    func testObservedM2TemperatureChannelsAreCoveredWithoutWrongCoreIdentity() {
        let observedKeys: Set<String> = ["Tp0D", "Tp0X", "Tp1h", "Tp1l", "Tp1t", "Tp1p"]
        XCTAssertTrue(observedKeys.isSubset(of: Set(SMCKey.scanKeys)))
        for key in observedKeys {
            XCTAssertEqual(SMCKey.getSensorInfo(key: key).category, "cpu")
        }
        XCTAssertFalse(SMCKey.getSensorInfo(key: "Tp09").name.contains("Efficiency"))
        XCTAssertTrue(SMCKey.getSensorInfo(key: "Tp09").name.contains("Tp09"))
    }

    func testAutomaticRecoveryRequiresBothFanAndDiagnosticRelease() {
        XCTAssertFalse(FanAutomaticRecoveryPolicy.isComplete(remainingManualFans: 0, diagnosticOverrideReleased: false))
        XCTAssertFalse(FanAutomaticRecoveryPolicy.isComplete(remainingManualFans: 1, diagnosticOverrideReleased: true))
        XCTAssertFalse(FanAutomaticRecoveryPolicy.isComplete(remainingManualFans: -1, diagnosticOverrideReleased: true))
        XCTAssertTrue(FanAutomaticRecoveryPolicy.isComplete(remainingManualFans: 0, diagnosticOverrideReleased: true))
    }

    func testRecoveryPendingIsExplicitInLeaseReply() throws {
        let status = FanControlLeaseStatus(controlGeneration: 7, manualFanIndices: [], watchdogResetCount: 1,
            automaticRecoveryPending: true)
        let decoded = try JSONDecoder().decode(FanControlLeaseStatus.self, from: JSONEncoder().encode(status))
        XCTAssertTrue(decoded.automaticRecoveryPending)
        XCTAssertTrue(decoded.manualFanIndices.isEmpty)
        let legacy = Data(#"{"schemaVersion":1,"controlGeneration":7,"manualFanIndices":[],"watchdogResetCount":1,"powerTransitionSafetyActive":false,"powerTransitionSafetyRemainingSeconds":0}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FanControlLeaseStatus.self, from: legacy))
    }

    func testUnavailableOrInvalidHardwareLimitsCannotBecomeGuessedRanges() {
        XCTAssertNil(FanHardwareRange(minimum: nil, maximum: 6800))
        XCTAssertNil(FanHardwareRange(minimum: 2317, maximum: nil))
        XCTAssertNil(FanHardwareRange(minimum: 3000, maximum: 2000))
        XCTAssertNil(FanHardwareRange(minimum: 3000, maximum: 3000))
        XCTAssertNil(FanHardwareRange(minimum: .nan, maximum: 6800))
        XCTAssertNil(FanHardwareRange(minimum: 2317, maximum: 20_000))
        XCTAssertEqual(FanHardwareRange(minimum: 2317, maximum: 6800)?.minimum, 2317)
    }

    @MainActor
    func testMissingHardwareLimitsBlockControlAndManualRequests() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.canControlFans)
        let target = monitor.fans[0].targetRPM
        monitor.fans[0].minimumRPM = 0
        monitor.fans[0].maximumRPM = 0
        XCTAssertTrue(monitor.hasUnavailableFanLimits)
        XCTAssertFalse(monitor.canControlFans)
        monitor.setFanTargetRPM(monitor.fans[0].id, rpm: 3000)
        XCTAssertEqual(monitor.fans[0].targetRPM, target)
        XCTAssertNil(ManualRPMEntryPolicy.validatedRPM("0", minimumRPM: 0, maximumRPM: 0))
    }

    func testNativeFanPayloadsObservedInReadOnlyProbe() {
        XCTAssertEqual(SMCValueCodec.fanRPM(type: "flt ", size: 4, bytes: [0x00, 0xd0, 0x10, 0x45]), 2317)
        XCTAssertEqual(SMCValueCodec.fanRPM(type: "flt ", size: 4, bytes: [0x00, 0x80, 0xd4, 0x45]), 6800)
        XCTAssertEqual(SMCValueCodec.unsignedInteger(type: "ui8 ", size: 1, bytes: [2]), 2)
    }

    func testNumericFormatsRejectWrongReportedLengthAndTruncatedPayloads() {
        for size in [0, 1, 2, 3, 5, 32] {
            XCTAssertNil(SMCValueCodec.fanRPM(type: "flt ", size: size, bytes: [0, 0xd0, 0x10, 0x45]))
            XCTAssertNil(SMCValueCodec.temperature(type: "flt ", size: size, bytes: [0, 0, 0x70, 0x42]))
        }
        XCTAssertNil(SMCValueCodec.temperature(type: "flt ", size: 4, bytes: [0, 0, 0x70]))
        XCTAssertNil(SMCValueCodec.temperature(type: "sp78", size: 1, bytes: [0x3c, 0x80]))
        XCTAssertNil(SMCValueCodec.fanRPM(type: "fpe2", size: 2, bytes: [0x2e]))
        XCTAssertNil(SMCValueCodec.unsignedInteger(type: "ui8 ", size: 2, bytes: [0, 1]))
        XCTAssertNil(SMCValueCodec.unsignedInteger(type: "ch8*", size: 1, bytes: [2]))
    }

    func testSignedFixedPointTemperaturesAndLittleEndianFloat() {
        XCTAssertEqual(SMCValueCodec.temperature(type: "sp78", size: 2, bytes: [0x3c, 0x80]), 60.5)
        XCTAssertEqual(SMCValueCodec.temperature(type: "sp78", size: 2, bytes: [0xff, 0x80]), -0.5)
        XCTAssertEqual(SMCValueCodec.temperature(type: "sp87", size: 2, bytes: [0x1e, 0x40]), 60.5)
        XCTAssertEqual(SMCValueCodec.temperature(type: "flt ", size: 4, bytes: [0, 0, 0x70, 0x42]), 60)
        XCTAssertNil(SMCValueCodec.temperature(type: "flt ", size: 4, bytes: [0, 0, 0x80, 0x7f]))
        XCTAssertNil(SMCValueCodec.temperature(type: "unknown", size: 2, bytes: [0x3c, 0x80]))
    }

    func testRPMEncodingRoundTripsBothWireFormats() {
        for (type, size) in [("fpe2", 2), ("flt ", 4)] {
            for rpm in [0.0, 3000.25, 6800, SMCKit.maximumSupportedFanRPM] {
                let bytes = SMCValueCodec.encodedFanRPM(rpm, type: type, size: size)
                XCTAssertNotNil(bytes)
                XCTAssertEqual(SMCValueCodec.fanRPM(type: type, size: size, bytes: bytes!), rpm)
            }
        }
        XCTAssertEqual(SMCValueCodec.encodedFanRPM(3000, type: "fpe2", size: 2), [0x2e, 0xe0])
        XCTAssertNil(SMCValueCodec.encodedFanRPM(3000, type: "flt ", size: 2))
        XCTAssertNil(SMCValueCodec.encodedFanRPM(.nan, type: "flt ", size: 4))
        XCTAssertNil(SMCValueCodec.encodedFanRPM(20_000, type: "fpe2", size: 2))
    }

    func testLegacyForceMaskUsesBigEndianAndPreservesOtherFans() {
        XCTAssertEqual(SMCValueCodec.unsignedInteger(type: "ui16", size: 2, bytes: [1, 2]), 0x0102)
        XCTAssertEqual(SMCValueCodec.updatedFanMask(type: "ui16", size: 2, bytes: [1, 2],
            fanIndex: 1, manual: false), [1, 0])
        XCTAssertEqual(SMCValueCodec.updatedFanMask(type: "ui16", size: 2, bytes: [1, 2],
            fanIndex: 0, manual: true), [1, 3])
        XCTAssertEqual(SMCValueCodec.updatedFanMask(type: "ui16", size: 2, bytes: [0, 1],
            fanIndex: 8, manual: true), [1, 1])
        XCTAssertNil(SMCValueCodec.updatedFanMask(type: "ui8 ", size: 1, bytes: [0], fanIndex: 8, manual: true))
        XCTAssertNil(SMCValueCodec.updatedFanMask(type: "ui16", size: Int.max, bytes: [0], fanIndex: 0, manual: true))
    }

    func testUnknownModeCannotProveAutomaticRecovery() {
        for mode in [UInt8(2), 4, 255] {
            XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: mode, observedForceBit: false))
        }
        XCTAssertTrue(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: nil, observedForceBit: false,
            modeKeyConfirmedAbsent: true))
        XCTAssertFalse(FanAutomaticStatePolicy.isVerifiedAutomatic(observedMode: 3, observedForceBit: true))
    }

    func testRawWriteBoundaryOnlyPermitsExistingFanControlKeys() {
        for key in ["F0Tg", "F9Tg", "F0Md", "F1md", "FS! ", "Ftst"] {
            XCTAssertTrue(SMCWritePolicy.permits(key: key))
        }
        for key in ["F0Mn", "F0Mx", "F0Ac", "FNum", "F10Tg", "PC0C", "VP0R", "BCLM", "CH0B", "F:Tg", ""] {
            XCTAssertFalse(SMCWritePolicy.permits(key: key))
        }
    }

    func testIOHIDThermalSensorDiscoveryAndCompositeCalculation() {
        let kit = SMCKit()
        let sensors = kit.discoverTemperatureSensors()

        #if arch(arm64)
        XCTAssertFalse(sensors.isEmpty, "Dynamic IOHID sensor discovery should detect sensors on Apple Silicon")

        let peak = sensors.first(where: { $0.key == "COMPOSITE_PEAK" })
        XCTAssertNotNil(peak, "COMPOSITE_PEAK virtual sensor must be created")
        if let peak = peak {
            XCTAssertTrue(peak.value >= 5.0 && peak.value <= 115.0)
            XCTAssertEqual(peak.category, "other")
        }

        let cpuAvg = sensors.first(where: { $0.key == "COMPOSITE_CPU_AVG" })
        let hasCPUChannel = sensors.contains { $0.category == "cpu" && !$0.key.hasPrefix("COMPOSITE_") }
        XCTAssertEqual(cpuAvg != nil, hasCPUChannel, "An average requires an actual CPU-classified channel")
        if let cpuAvg = cpuAvg {
            XCTAssertTrue(cpuAvg.value >= 5.0 && cpuAvg.value <= 115.0)
            XCTAssertEqual(cpuAvg.category, "cpu")
        }

        let peakRead = kit.readTemperature("COMPOSITE_PEAK")
        XCTAssertNotNil(peakRead)
        XCTAssertTrue((5.0...115.0).contains(peakRead!))

        let state = kit.readSystemState(fanIndices: [], sensorIds: ["COMPOSITE_PEAK", "COMPOSITE_CPU_AVG"])
        XCTAssertEqual(state.sensorTemps.count, 2)
        XCTAssertNotNil(state.sensorTemps[0])
        XCTAssertEqual(state.sensorTemps[1] != nil, hasCPUChannel)
        XCTAssertEqual(state.successfulReads, hasCPUChannel ? 2 : 1)
        #endif
    }
}
