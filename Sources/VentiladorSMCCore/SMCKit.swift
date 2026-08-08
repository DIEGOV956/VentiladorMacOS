// SMCKit.swift
// Low-level wrapper for Apple SMC (System Management Controller) communication.
// Reads temperature sensors and fan data via IOKit / AppleSMC driver.

import Foundation
import IOKit
import CSMCBridge
import os.log

// MARK: - SMC Key Definitions

enum SMCKey {
    // Fan keys - use index substitution: replace '0' with fan index
    static let fanCount          = "FNum"
    static func fanActualSpeed(_ i: Int) -> String { "F\(i)Ac" }
    static func fanMinSpeed(_ i: Int)    -> String { "F\(i)Mn" }
    static func fanMaxSpeed(_ i: Int)    -> String { "F\(i)Mx" }
    static func fanTargetSpeed(_ i: Int) -> String { "F\(i)Tg" }
    static func fanMode(_ i: Int)        -> String { "F\(i)Md" }
    static func fanModeLowercase(_ i: Int) -> String { "F\(i)md" }
    static let fanForce                  = "FS! "

    // Apple Silicon thermal test mode unlock
    static let thermalTestMode           = "Ftst"

    // Predefined naming map for key sensors
    static let staticSensors: [String: (name: String, category: String, icon: String)] = [
        "Tp0T": ("CPU Perf Cluster Max", "cpu", "cpu"),
        "Tp09": ("CPU Efficiency Core 1", "cpu", "cpu"),
        "TC0P": ("CPU Proximity", "cpu", "cpu"),
        "Tc0a": ("CPU Core Max", "cpu", "cpu"),
        "Tg0f": ("GPU Max", "gpu", "gpu"),
        "TG0P": ("GPU Proximity", "gpu", "gpu"),
        "TH0A": ("SSD Primary", "ssd", "internaldrive"),
        "TB0T": ("Battery Main", "battery", "battery.100"),
        "TA0P": ("Ambient Sensor", "ambient", "thermometer.medium"),
        "Tm0P": ("Memory Proximity", "memory", "memorychip"),
        "Ts0S": ("Palm Rest Area", "other", "hand.raised")
    ]

    /// Resolve descriptive label, category, and icon for any SMC key dynamically.
    static func getSensorInfo(key: String) -> (name: String, category: String, icon: String) {
        if let staticInfo = staticSensors[key] {
            return staticInfo
        }

        let category: String
        let icon: String
        let prefix = key.prefix(2)

        switch prefix {
        case "TC", "Tc", "Tp", "TE", "Te":
            category = "cpu"
            icon = "cpu"
        case "TG", "Tg":
            category = "gpu"
            icon = "gpu"
        case "TM", "Tm":
            category = "memory"
            icon = "memorychip"
        case "TB", "Tb":
            category = "battery"
            icon = "battery.100"
        case "TA", "Ta":
            category = "ambient"
            icon = "thermometer.medium"
        case "TH", "Th":
            category = "ssd"
            icon = "internaldrive"
        default:
            category = "other"
            icon = "sensor"
        }

        let suffix = key.suffix(2)
        let name: String
        switch category {
        case "cpu":
            if key.hasSuffix("T") {
                name = "CPU Cluster \(suffix)"
            } else if key.hasPrefix("Te") {
                name = "CPU Efficiency Core \(suffix)"
            } else {
                name = "CPU Core \(suffix)"
            }
        case "gpu":
            if key.hasSuffix("T") {
                name = "GPU Cluster \(suffix)"
            } else {
                name = "GPU Core \(suffix)"
            }
        case "memory":
            name = "RAM \(suffix)"
        case "battery":
            name = "Batería \(suffix)"
        case "ambient":
            name = "Ambiente \(suffix)"
        case "ssd":
            name = "SSD \(suffix)"
        default:
            name = "Sensor \(key)"
        }

        return (name, category, icon)
    }

    /// Dynamic scan list for standard Apple Silicon SMC temperature sensors.
    static let scanKeys: [String] = [
        // CPU performance cores & clusters (Apple Silicon)
        "Tp0T", "Tp01", "Tp02", "Tp03", "Tp04", "Tp05", "Tp06", "Tp07", "Tp08", "Tp09", "Tp0a", "Tp0b", "Tp0c", "Tp0d", "Tp0e", "Tp0f",
        "Tp0h", "Tp0l", "Tp0p", "Tp0s", "Tp0t",

        // CPU efficiency cores & clusters (Apple Silicon)
        "Te0T", "Te01", "Te02", "Te03", "Te04", "Te05", "Te06", "Te07", "Te08",

        // GPU (Apple Silicon)
        "Tg0T", "Tg0f", "Tg0j", "Tg01", "Tg02", "Tg03", "Tg04", "Tg05", "Tg06", "Tg07", "Tg08",

        // Memory (RAM)
        "Tm0P", "Tm0p", "TM0P", "Tm01", "Tm02", "Tm03", "Tm04",

        // SSD / NAND Storage
        "TH0A", "TH0B", "TH0C", "TH0D", "TH00", "TH01", "TH02", "TH03",

        // Battery
        "TB0T", "TB1T", "TB2T", "TB3T",

        // Ambient
        "TA0P", "TA1P", "TA2P", "TA3P",

        // System / Logic Board
        "Ts0S", "Ts0P", "Ts0h", "Ts0f"
    ]
}

// MARK: - SMCKit Helpers

public struct DiscoveredSystem: Sendable {
    public let isConnected: Bool
    public let fans: [FanData]
    public let sensors: [SensorData]
}

public struct FanData: Sendable {
    public let id: Int
    public let name: String
    public let actualRPM: Double
    public let minimumRPM: Double
    public let maximumRPM: Double
}

public struct SensorData: Sendable {
    public let key: String
    public let name: String
    public let category: String
    public let icon: String
    public let value: Double
}

/// A reset is successful only when firmware read-back proves that no known
/// manual-control mechanism still owns the fan.
public enum FanAutomaticStatePolicy {
    public static func isVerifiedAutomatic(
        observedMode: UInt8?,
        observedForceBit: Bool?
    ) -> Bool {
        guard observedMode != nil || observedForceBit != nil else { return false }
        if observedMode == 1 || observedForceBit == true { return false }
        return true
    }
}

// MARK: - SMCKit

public final class SMCKit: @unchecked Sendable {

    // SMC fan keys use a single decimal index character (F0..F9).
    public nonisolated static let maximumFanCount = 10
    public nonisolated static let maximumSupportedFanRPM = Double(UInt16.max) / 4.0
    public nonisolated static let manualModeUnlockTimeout: TimeInterval = 8

    private nonisolated static let manualModeSettleDelay: TimeInterval = 0.5
    private nonisolated static let manualModeRetryDelay: TimeInterval = 0.1

    public nonisolated static func isValidFanIndex(_ fanIndex: Int) -> Bool {
        (0..<maximumFanCount).contains(fanIndex)
    }

    public nonisolated static func isValidFanSpeed(_ rpm: Double) -> Bool {
        rpm.isFinite && (0...maximumSupportedFanRPM).contains(rpm)
    }

    private var connection: io_connect_t = 0
    private var isConnected = false

    /// Cached key metadata (dataSize + dataType) per FourCC key code.
    /// SMC key attributes are static for the lifetime of a connection,
    /// so caching them avoids a redundant SMC_CMD_READ_KEYINFO kernel
    /// call on every read/write cycle.
    private var keyInfoCache: [UInt32: SMCKeyData_keyInfo_t] = [:]

    public init() {
        // Will connect lazily or upon explicit open
    }

    deinit {
        let conn = connection
        if conn != 0 {
            IOServiceClose(conn)
        }
    }

    // MARK: Connection

    @discardableResult
    public func open() -> Bool {
        guard !isConnected else { return true }

        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSMC")
        )
        guard service != 0 else {
            print("[SMCKit] ⚠️ AppleSMC service not found")
            return false
        }
        defer { IOObjectRelease(service) }

        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        isConnected = (result == kIOReturnSuccess)

        if isConnected {
            print("[SMCKit] ✅ Connected to AppleSMC")
        } else {
            print("[SMCKit] ❌ Failed to open AppleSMC (code: \(result))")
        }

        return isConnected
    }

    public func close() {
        if isConnected {
            IOServiceClose(connection)
            connection = 0
            isConnected = false
            keyInfoCache.removeAll()
            print("[SMCKit] 🔌 Disconnected from AppleSMC")
        }
    }

    public var connected: Bool {
        return isConnected
    }

    // MARK: - Batch Operations

    /// Batches connection, fan count reading, fan parameter collection, and temperature sensor discovery.
    public func discoverSystem() -> DiscoveredSystem {
        let isConn = open()
        guard isConn else {
            return DiscoveredSystem(isConnected: false, fans: [], sensors: [])
        }

        let fanCount = getFanCount()
        var fansData: [FanData] = []
        for i in 0..<fanCount {
            let actual = readFanSpeed(SMCKey.fanActualSpeed(i)) ?? 0
            let minRPM = max(readFanSpeed(SMCKey.fanMinSpeed(i)) ?? 1100, 500)
            var maxRPM = readFanSpeed(SMCKey.fanMaxSpeed(i)) ?? 6000
            if maxRPM <= minRPM {
                maxRPM = minRPM + 4000
            }
            let name = fanCount == 1 ? "Ventilador" : (i == 0 ? "Izquierdo" : "Derecho")
            fansData.append(FanData(id: i, name: name, actualRPM: actual, minimumRPM: minRPM, maximumRPM: maxRPM))
        }

        let discoveredSensors = discoverTemperatureSensors()
        var sensorsData: [SensorData] = []
        for s in discoveredSensors {
            sensorsData.append(SensorData(key: s.key, name: s.name, category: s.category, icon: s.icon, value: s.value))
        }

        return DiscoveredSystem(isConnected: true, fans: fansData, sensors: sensorsData)
    }

    /// Batches speed/temperature updates for all fans/sensors in a single call to minimize main actor suspension.
    public func readSystemState(
        fanIndices: [Int],
        sensorIds: [String],
        shouldContinue: @Sendable () -> Bool = { true }
    ) -> (fanRPMs: [Double?], sensorTemps: [Double?], successfulReads: Int) {
        guard isConnected else {
            return (
                Array(repeating: nil, count: fanIndices.count),
                Array(repeating: nil, count: sensorIds.count),
                0
            )
        }

        var fanRPMs: [Double?] = []
        for i in fanIndices {
            fanRPMs.append(shouldContinue() ? readFanSpeed(SMCKey.fanActualSpeed(i)) : nil)
        }

        var sensorTemps: [Double?] = []
        for id in sensorIds {
            sensorTemps.append(shouldContinue() ? readTemperature(id) : nil)
        }

        let successfulReads = fanRPMs.compactMap { $0 }.count + sensorTemps.compactMap { $0 }.count
        return (fanRPMs, sensorTemps, successfulReads)
    }

    // MARK: - Key Info Resolution (cached)

    /// Resolves the static metadata (dataSize, dataType) for an SMC key.
    /// The first call for each key issues a real SMC_CMD_READ_KEYINFO
    /// kernel call; subsequent calls return the cached result.
    private func resolveKeyInfo(keyCode: UInt32) -> SMCKeyData_keyInfo_t? {
        if let cached = keyInfoCache[keyCode] {
            return cached
        }

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.data8 = UInt8(SMC_CMD_READ_KEYINFO)

        guard callSMC(&inputStruct, &outputStruct) else { return nil }

        keyInfoCache[keyCode] = outputStruct.keyInfo
        return outputStruct.keyInfo
    }

    // MARK: - Read Operations

    /// Read raw SMC value for a given FourCC key
    public func readKey(_ key: String) -> SMCVal_t? {
        guard isConnected, key.utf8.count == 4 else { return nil }

        let keyCode = fourCharCode(key)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return nil }

        var val = SMCVal_t()
        val.key = keyCode
        val.dataSize = info.dataSize
        val.dataType = info.dataType

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.keyInfo.dataSize = info.dataSize
        inputStruct.data8 = UInt8(SMC_CMD_READ_BYTES)

        guard callSMC(&inputStruct, &outputStruct) else { return nil }

        // Safe tuple assignment instead of unsafe casting
        val.bytes = outputStruct.bytes

        return val
    }

    /// Read temperature in Celsius from a SMC key
    public func readTemperature(_ key: String) -> Double? {
        guard let val = readKey(key) else { return nil }
        let typeStr = fourCharString(val.dataType)
        guard typeStr == "flt " || typeStr == "sp78" || typeStr == "sp87" else {
            return nil
        }
        let temperature = decodeTemperature(val)
        return temperature.isFinite ? temperature : nil
    }

    /// Read fan speed in RPM from a SMC key
    public func readFanSpeed(_ key: String) -> Double? {
        guard let val = readKey(key) else { return nil }
        let typeStr = fourCharString(val.dataType)
        guard typeStr == "fpe2" || typeStr == "flt " else {
            return nil
        }
        let rpm = decodeFanSpeed(val)
        return Self.isValidFanSpeed(rpm) ? rpm : nil
    }

    /// Get the number of fans in the system
    public func readFanCount() -> Int? {
        guard let val = readKey(SMCKey.fanCount) else { return nil }
        let reportedCount = Int(UInt8(bitPattern: val.bytes.0))
        guard (0...Self.maximumFanCount).contains(reportedCount) else { return nil }
        return reportedCount
    }

    public func getFanCount() -> Int {
        readFanCount() ?? 0
    }

    /// Discover which temperature sensors are available
    public func discoverTemperatureSensors() -> [(key: String, name: String, category: String, icon: String, value: Double)] {
        var found: [(key: String, name: String, category: String, icon: String, value: Double)] = []

        for key in SMCKey.scanKeys {
            if let temp = readTemperature(key), temp > 5 && temp < 115 {
                let info = SMCKey.getSensorInfo(key: key)
                found.append((key, info.name, info.category, info.icon, temp))
            }
        }

        // Return sorted by category, then by key
        return found.sorted { a, b in
            if a.category != b.category {
                return a.category < b.category
            }
            return a.key < b.key
        }
    }

    // MARK: - Write Operations (requires root)

    /// Low-level method to write raw bytes to an SMC key
    @discardableResult
    public func writeKey(_ key: String, bytes: [UInt8]) -> Bool {
        guard isConnected, key.utf8.count == 4 else { return false }

        let keyCode = fourCharCode(key)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return false }

        let size = Int(info.dataSize)
        guard size > 0, size <= 32, bytes.count >= size else { return false }

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.keyInfo.dataSize = info.dataSize
        inputStruct.keyInfo.dataType = info.dataType
        inputStruct.data8 = UInt8(SMC_CMD_WRITE_BYTES)

        // Initialize bytes tuple to 0 and copy data securely using pointer casting
        withUnsafeMutablePointer(to: &inputStruct.bytes) { pointer in
            let rawPtr = UnsafeMutableRawPointer(pointer)
            rawPtr.initializeMemory(as: Int8.self, repeating: 0, count: 32)
            for i in 0..<size {
                rawPtr.storeBytes(of: Int8(bitPattern: bytes[i]), toByteOffset: i, as: Int8.self)
            }
        }

        return callSMC(&inputStruct, &outputStruct)
    }

    /// Enable manual override or restore automatic control for a specific fan
    @discardableResult
    public func enableManualMode(
        fanIndex: Int,
        manual: Bool,
        shouldContinue: @Sendable () -> Bool = { true }
    ) -> Bool {
        guard isConnected, Self.isValidFanIndex(fanIndex) else { return false }

        if !manual {
            _ = writeFanMode(fanIndex: fanIndex, value: 0)
            _ = updateFSBitmask(fanIndex: fanIndex, manual: false)

            // Never treat a target write—or a successful write without
            // read-back—as proof of Automatic. Firmware must confirm that both
            // observable manual mechanisms have released the fan.
            return FanAutomaticStatePolicy.isVerifiedAutomatic(
                observedMode: readFanMode(fanIndex: fanIndex),
                observedForceBit: readFSManualState(fanIndex: fanIndex)
            )
        }

        guard shouldContinue() else { return false }

        // M1 and newer firmware revisions can accept the mode key directly.
        // Intel uses the global FS! bitmask instead.
        if writeFanMode(fanIndex: fanIndex, value: 1) ||
            updateFSBitmask(fanIndex: fanIndex, manual: true) {
            guard shouldContinue() else {
                _ = enableManualMode(fanIndex: fanIndex, manual: false)
                return false
            }
            return true
        }

        // On M2-M4, thermalmonitord can hold the fan in system mode (3).
        // Ftst asks it to yield; that transition is asynchronous, so retry the
        // mode write until firmware accepts it or the bounded timeout expires.
        if shouldContinue(), writeKey(SMCKey.thermalTestMode, bytes: [1]) {
            Thread.sleep(forTimeInterval: Self.manualModeSettleDelay)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(Self.manualModeUnlockTimeout))
            while clock.now < deadline {
                guard shouldContinue() else {
                    _ = writeKey(SMCKey.thermalTestMode, bytes: [0])
                    _ = enableManualMode(fanIndex: fanIndex, manual: false)
                    return false
                }
                if writeFanMode(fanIndex: fanIndex, value: 1) {
                    guard shouldContinue() else {
                        _ = writeKey(SMCKey.thermalTestMode, bytes: [0])
                        _ = enableManualMode(fanIndex: fanIndex, manual: false)
                        return false
                    }
                    return true
                }
                Thread.sleep(forTimeInterval: Self.manualModeRetryDelay)
            }
            _ = writeKey(SMCKey.thermalTestMode, bytes: [0])
            _ = writeFanMode(fanIndex: fanIndex, value: 0)
            _ = updateFSBitmask(fanIndex: fanIndex, manual: false)
        }

        // A small number of firmwares expose only the target key and switch
        // modes implicitly when it is written. The caller always verifies the
        // target through read-back before considering control established.
        return shouldContinue() &&
            readKey(SMCKey.fanTargetSpeed(fanIndex)) != nil &&
            readFanMode(fanIndex: fanIndex) == nil
    }

    /// Releases the global Apple Silicon diagnostic override after the final
    /// manually controlled fan has returned to macOS.
    @discardableResult
    public func endManualControlSession() -> Bool {
        writeKey(SMCKey.thermalTestMode, bytes: [0])
    }

    /// Keeps thermalmonitord yielded while the helper owns at least one fan.
    @discardableResult
    public func maintainManualControlSession() -> Bool {
        writeKey(SMCKey.thermalTestMode, bytes: [1])
    }

    private func writeFanMode(fanIndex: Int, value: UInt8) -> Bool {
        for key in [SMCKey.fanMode(fanIndex), SMCKey.fanModeLowercase(fanIndex)] {
            if writeKey(key, bytes: [value]) {
                return true
            }
        }
        return false
    }

    /// Returns the firmware-observed fan mode (0 = automatic, 1 = manual).
    /// Kept public so the privileged helper can verify that Apple Silicon did
    /// not immediately return control to thermalmonitord after a write.
    public func readFanMode(fanIndex: Int) -> UInt8? {
        guard isConnected, Self.isValidFanIndex(fanIndex) else { return nil }
        for key in [SMCKey.fanMode(fanIndex), SMCKey.fanModeLowercase(fanIndex)] {
            guard let value = readKey(key), value.dataSize == 1 else { continue }
            return UInt8(bitPattern: value.bytes.0)
        }
        return nil
    }

    private func updateFSBitmask(fanIndex: Int, manual: Bool) -> Bool {
        guard isConnected else { return false }

        let keyCode = fourCharCode(SMCKey.fanForce)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return false }

        let size = info.dataSize
        guard size == 1 || size == 2,
              fanIndex < Int(size) * 8 else { return false }

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.keyInfo.dataSize = size
        inputStruct.keyInfo.dataType = info.dataType
        inputStruct.data8 = UInt8(SMC_CMD_READ_BYTES)

        guard callSMC(&inputStruct, &outputStruct) else { return false }

        var mask: UInt32 = 0
        if size == 2 {
            mask = UInt32(UInt8(bitPattern: outputStruct.bytes.0)) | (UInt32(UInt8(bitPattern: outputStruct.bytes.1)) << 8)
        } else {
            mask = UInt32(UInt8(bitPattern: outputStruct.bytes.0))
        }

        if manual {
            mask |= (1 << fanIndex)
        } else {
            mask &= ~(1 << fanIndex)
        }

        inputStruct.data8 = UInt8(SMC_CMD_WRITE_BYTES)
        if size == 2 {
            inputStruct.bytes.0 = Int8(bitPattern: UInt8(mask & 0xFF))
            inputStruct.bytes.1 = Int8(bitPattern: UInt8((mask >> 8) & 0xFF))
        } else {
            inputStruct.bytes.0 = Int8(bitPattern: UInt8(mask & 0xFF))
        }

        return callSMC(&inputStruct, &outputStruct)
    }

    private func readFSManualState(fanIndex: Int) -> Bool? {
        guard isConnected else { return nil }

        let keyCode = fourCharCode(SMCKey.fanForce)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return nil }
        let size = info.dataSize
        guard size == 1 || size == 2,
              fanIndex < Int(size) * 8 else { return nil }

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.keyInfo.dataSize = size
        inputStruct.keyInfo.dataType = info.dataType
        inputStruct.data8 = UInt8(SMC_CMD_READ_BYTES)
        guard callSMC(&inputStruct, &outputStruct) else { return nil }

        var mask = UInt32(UInt8(bitPattern: outputStruct.bytes.0))
        if size == 2 {
            mask |= UInt32(UInt8(bitPattern: outputStruct.bytes.1)) << 8
        }
        return (mask & (1 << fanIndex)) != 0
    }

    /// Set fan target speed (requires elevated privileges)
    @discardableResult
    public func setFanSpeed(fanIndex: Int, rpm: Double) -> Bool {
        guard isConnected,
              Self.isValidFanIndex(fanIndex),
              Self.isValidFanSpeed(rpm) else { return false }

        let targetKey = SMCKey.fanTargetSpeed(fanIndex)
        let keyCode = fourCharCode(targetKey)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return false }

        let typeStr = fourCharString(info.dataType)

        var bytesToWrite: [UInt8] = []

        if typeStr == "flt " {
            // Encode as standard 32-bit little-endian float for Apple Silicon
            let rawVal = Float32(rpm).bitPattern
            bytesToWrite = [
                UInt8(rawVal & 0xFF),
                UInt8((rawVal >> 8) & 0xFF),
                UInt8((rawVal >> 16) & 0xFF),
                UInt8((rawVal >> 24) & 0xFF)
            ]
        } else if typeStr == "fpe2" {
            // Unsigned fixed-point 14.2
            let encoded = UInt16(rpm * 4.0)
            bytesToWrite = [
                UInt8((encoded >> 8) & 0xFF),
                UInt8(encoded & 0xFF)
            ]
        } else {
            return false
        }

        return writeKey(targetKey, bytes: bytesToWrite)
    }

    // MARK: - Decoding Helpers

    private func decodeTemperature(_ val: SMCVal_t) -> Double {
        let typeStr = fourCharString(val.dataType)

        switch typeStr {
        case "flt ":
            // IEEE 754 float, little-endian for Apple Silicon
            let b = val.bytes
            let raw = UInt32(UInt8(bitPattern: b.3)) << 24
                    | UInt32(UInt8(bitPattern: b.2)) << 16
                    | UInt32(UInt8(bitPattern: b.1)) << 8
                    | UInt32(UInt8(bitPattern: b.0))
            return Double(Float(bitPattern: raw))

        case "sp78":
            // Signed fixed-point 7.8
            let raw = Int16(UInt8(bitPattern: val.bytes.0)) << 8
                    | Int16(UInt8(bitPattern: val.bytes.1))
            return Double(raw) / 256.0

        case "sp87":
            // Signed fixed-point 8.7
            let raw = Int16(UInt8(bitPattern: val.bytes.0)) << 8
                    | Int16(UInt8(bitPattern: val.bytes.1))
            return Double(raw) / 128.0

        default:
            // Default: try sp78
            let raw = Int16(UInt8(bitPattern: val.bytes.0)) << 8
                    | Int16(UInt8(bitPattern: val.bytes.1))
            let temp = Double(raw) / 256.0
            return temp > 0 && temp < 150 ? temp : 0
        }
    }

    private func decodeFanSpeed(_ val: SMCVal_t) -> Double {
        let typeStr = fourCharString(val.dataType)

        switch typeStr {
        case "fpe2":
            // Unsigned fixed-point 14.2
            let raw = UInt16(UInt8(bitPattern: val.bytes.0)) << 8
                    | UInt16(UInt8(bitPattern: val.bytes.1))
            return Double(raw) / 4.0

        case "flt ":
            let b = val.bytes
            let raw = UInt32(UInt8(bitPattern: b.3)) << 24
                    | UInt32(UInt8(bitPattern: b.2)) << 16
                    | UInt32(UInt8(bitPattern: b.1)) << 8
                    | UInt32(UInt8(bitPattern: b.0))
            return Double(Float(bitPattern: raw))

        default:
            let raw = UInt16(UInt8(bitPattern: val.bytes.0)) << 8
                    | UInt16(UInt8(bitPattern: val.bytes.1))
            return Double(raw) / 4.0
        }
    }

    // MARK: - FourCC Helpers

    private func fourCharCode(_ key: String) -> UInt32 {
        var result: UInt32 = 0
        for char in key.utf8.prefix(4) {
            result = (result << 8) | UInt32(char)
        }
        // Pad with spaces if key is less than 4 characters
        let count = key.utf8.count
        if count < 4 {
            for _ in 0..<(4 - count) {
                result = (result << 8) | UInt32(0x20) // space
            }
        }
        return result
    }

    private func fourCharString(_ code: UInt32) -> String {
        let chars: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: chars, encoding: .ascii) ?? "????"
    }

    private func callSMC(_ input: inout SMCKeyData_t, _ output: inout SMCKeyData_t) -> Bool {
        var outputSize = MemoryLayout<SMCKeyData_t>.stride

        let result = IOConnectCallStructMethod(
            connection,
            UInt32(KERNEL_INDEX_SMC),
            &input,
            MemoryLayout<SMCKeyData_t>.stride,
            &output,
            &outputSize
        )

        if result != kIOReturnSuccess {
            let log = OSLog(subsystem: "com.teamstat.VentiladorMacOS.helper", category: "SMCKit")
            os_log("SMC Call Failed. cmd: %d, key: %{public}@, error: %{public}@", log: log, type: .error, input.data8, fourCharString(input.key), String(format: "0x%08X", result))
            return false
        }

        guard outputSize == MemoryLayout<SMCKeyData_t>.stride else {
            let log = OSLog(subsystem: "com.teamstat.VentiladorMacOS.helper", category: "SMCKit")
            os_log(
                "SMC returned an unexpected response size. cmd: %d, key: %{public}@, bytes: %d",
                log: log,
                type: .error,
                input.data8,
                fourCharString(input.key),
                outputSize
            )
            return false
        }

        guard output.result == 0 else {
            // Missing optional keys are expected during sensor and hardware
            // capability discovery; callers handle them as unavailable.
            if input.data8 == UInt8(SMC_CMD_READ_KEYINFO), output.result == 0x84 {
                return false
            }
            let log = OSLog(subsystem: "com.teamstat.VentiladorMacOS.helper", category: "SMCKit")
            os_log(
                "SMC firmware rejected call. cmd: %d, key: %{public}@, result: %{public}@",
                log: log,
                type: .error,
                input.data8,
                fourCharString(input.key),
                String(format: "0x%02X", output.result)
            )
            return false
        }

        return true
    }
}
