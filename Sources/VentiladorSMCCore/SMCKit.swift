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
        "Tp0T": ("Núcleo de Rendimiento Tp0T", "cpu", "cpu"),
        "Tp09": ("Núcleo de Rendimiento Tp09", "cpu", "cpu"),
        "TC0P": ("Zona Térmica de Núcleos de Rendimiento", "cpu", "cpu"),
        "Tc0a": ("Núcleo de Rendimiento Tc0a", "cpu", "cpu"),
        "Tg0f": ("Unidad Gráfica Tg0f", "gpu", "square.stack.3d.up.fill"),
        "TG0P": ("Zona Térmica de Unidad Gráfica", "gpu", "square.stack.3d.up.fill"),
        "TH0A": ("Almacenamiento del Sistema Principal", "ssd", "internaldrive"),
        "TB0T": ("Módulo de Batería Principal", "battery", "battery.100"),
        "TA0P": ("Sensor Ambiental", "ambient", "thermometer.medium"),
        "Tm0P": ("Zona Térmica de Memoria Unificada", "memory", "memorychip"),
        "Ts0S": ("Superficie del Chasis Inferior", "other", "laptopcomputer"),

        // Acelerador Neural
        "Tn0T": ("Acelerador Neural (ANE)", "other", "brain"),
        "Tn0t": ("Acelerador Neural (Núcleo)", "other", "brain"),
        "Tn1T": ("Acelerador Neural (Clúster 1)", "other", "brain"),
        "Tn0p": ("Zona Térmica de Acelerador Neural", "other", "brain"),
        "Tn0C": ("Acelerador Neural (Complejo)", "other", "brain"),
        "TNE0": ("Acelerador Neural (Die)", "other", "brain"),

        // PMU & Módulo de Energía / Alimentación
        "TI0P": ("Módulo PMU Integrado", "other", "bolt.batteryblock.fill"),
        "TI0t": ("Módulo PMU Principal", "other", "bolt.batteryblock.fill"),
        "TI1P": ("Módulo PMU Secundario", "other", "bolt.batteryblock.fill"),
        "TP0T": ("Módulo PMU de Alimentación", "other", "powerplug.fill"),
        "TP0P": ("Gestión de Energía PMU", "other", "powerplug.fill"),
        "TP0D": ("Módulo PMU (Die)", "other", "powerplug.fill"),
        "TW0P": ("Flujo de Carga del Sistema", "other", "bolt.fill"),
        "TCh1": ("Cargador del Sistema 1", "battery", "bolt.fill"),
        "TCh2": ("Cargador del Sistema 2", "battery", "bolt.fill"),

        // Puertos de Alta Velocidad (USB-C)
        "TT0P": ("Puerto USB-C 1", "other", "bolt.horizontal.fill"),
        "TT1P": ("Puerto USB-C 2", "other", "bolt.horizontal.fill"),
        "TT2P": ("Puerto USB-C 3", "other", "bolt.horizontal.fill"),
        "TT3P": ("Puerto USB-C 4", "other", "bolt.horizontal.fill"),
        "TT0t": ("Controlador USB-C 0", "other", "bolt.horizontal.fill"),
        "TT1t": ("Controlador USB-C 1", "other", "bolt.horizontal.fill"),
        "TU0P": ("Conector USB-C 0", "other", "cable.connector"),
        "TU1P": ("Conector USB-C 1", "other", "cable.connector"),
        "TU2P": ("Conector USB-C 2", "other", "cable.connector"),
        "TU3P": ("Conector USB-C 3", "other", "cable.connector")
    ]

    /// Resolve descriptive label, category, and icon for any SMC key dynamically.
    static func getSensorInfo(key: String) -> (name: String, category: String, icon: String) {
        if let staticInfo = staticSensors[key] {
            // The key is observable; its exact diode/core/board location is
            // not documented by Apple for every supported Mac.
            return ("Canal SMC \(key)", staticInfo.category, staticInfo.icon)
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
            icon = "square.stack.3d.up.fill"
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
        case "Tn", "TN":
            category = "other"
            icon = "brain"
        case "TI", "TP", "TW":
            category = "other"
            icon = "bolt.batteryblock.fill"
        case "TT", "TU":
            category = "other"
            icon = "bolt.horizontal.fill"
        default:
            category = "other"
            icon = "sensor"
        }

        return ("Canal SMC \(key)", category, icon)
    }

    /// Dynamic scan list for standard Apple Silicon SMC temperature sensors.
    static let scanKeys: [String] = [
        // CPU performance cores & clusters (Apple Silicon)
        "Tp0T", "Tp01", "Tp02", "Tp03", "Tp04", "Tp05", "Tp06", "Tp07", "Tp08", "Tp09", "Tp0a", "Tp0b", "Tp0c", "Tp0d", "Tp0e", "Tp0f",
        "Tp0h", "Tp0l", "Tp0p", "Tp0s", "Tp0t",

        // Case-sensitive channels present on this M2 Pro and used on M1/M2.
        "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0j", "Tp1h", "Tp1t", "Tp1p", "Tp1l",

        // CPU efficiency cores & clusters (Apple Silicon)
        "Te0T", "Te01", "Te02", "Te03", "Te04", "Te05", "Te06", "Te07", "Te08",

        // GPU (Apple Silicon)
        "Tg0T", "Tg0f", "Tg0j", "Tg01", "Tg02", "Tg03", "Tg04", "Tg05", "Tg06", "Tg07", "Tg08",

        // Neural Engine (ANE)
        "Tn0T", "Tn0t", "Tn1T", "Tn0p", "Tn0C", "Tn1C", "TNE0", "TNE1",

        // Memory (RAM)
        "Tm0P", "Tm0p", "TM0P", "Tm01", "Tm02", "Tm03", "Tm04",

        // SSD / NAND Storage
        "TH0A", "TH0B", "TH0C", "TH0D", "TH00", "TH01", "TH02", "TH03",

        // Battery & PMU / Charger
        "TB0T", "TB1T", "TB2T", "TB3T", "TCh1", "TCh2",
        "TI0P", "TI0t", "TI1P", "TP0T", "TP0P", "TP0D", "TW0P",

        // Thunderbolt & USB-C Ports
        "TT0P", "TT1P", "TT2P", "TT3P", "TT0t", "TT1t", "TU0P", "TU1P", "TU2P", "TU3P",

        // Ambient
        "TA0P", "TA1P", "TA2P", "TA3P",

        // System / Logic Board
        "Ts0S", "Ts0P", "Ts0h", "Ts0f"
    ]
}

// MARK: - SMCKit Helpers

public struct DiscoveredSystem: Sendable {
    /// An open AppleSMC connection, independent of readable IOHID sensors.
    public let isConnected: Bool
    /// nil means FNum could not be read; only a measured zero proves no fans.
    public let reportedFanCount: Int?
    public let fans: [FanData]
    public let sensors: [SensorData]
}

/// Discovery ordering is injectable so fallback paths can be verified without
/// opening a driver or invoking any of the hardware write methods.
enum SMCDiscoveryPolicy {
    static func discover(
        connect: () -> Bool,
        readFanCount: () -> Int?,
        readFans: (Int) -> [FanData],
        readSensors: () -> [SensorData]
    ) -> DiscoveredSystem {
        let connected = connect()
        let count = connected ? readFanCount().flatMap {
            (0...SMCKit.maximumFanCount).contains($0) ? $0 : nil
        } : nil
        let fans = count.flatMap { $0 > 0 ? readFans($0) : nil } ?? []
        // IOHID is an independent read source. An unavailable AppleSMC service
        // must not hide actual temperature events from that source.
        var seenKeys = Set<String>()
        let sensors = readSensors().filter {
            !$0.key.isEmpty && $0.value.isFinite && (5..<115).contains($0.value) &&
                (connected || $0.key.hasPrefix("HID_") || $0.key.hasPrefix("COMPOSITE_")) &&
                seenKeys.insert($0.key).inserted
        }
        return DiscoveredSystem(isConnected: connected, reportedFanCount: count, fans: fans, sensors: sensors)
    }
}

enum SMCReadSourcePolicy {
    static func requiresSMCConnection(fanIndices: [Int], sensorIDs: [String]) -> Bool {
        !fanIndices.isEmpty || sensorIDs.contains {
            !$0.hasPrefix("HID_") && !$0.hasPrefix("COMPOSITE_")
        }
    }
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
        observedForceBit: Bool?,
        modeKeyConfirmedAbsent: Bool = false,
        forceKeyConfirmedAbsent: Bool = false
    ) -> Bool {
        guard observedMode != nil || observedForceBit != nil else { return false }
        // A failed read cannot be treated as an unsupported mechanism. Every
        // missing observation must have independent metadata evidence of absence.
        guard observedMode != nil || modeKeyConfirmedAbsent,
              observedForceBit != nil || forceKeyConfirmedAbsent else { return false }
        if let observedMode, observedMode != 0 && observedMode != 3 { return false }
        if observedForceBit == true { return false }
        return true
    }
}

/// Either supported mechanism can establish ownership. Every mechanism must
/// be readable or independently confirmed absent; unknown mode values never
/// establish a safe state, even when the legacy force bit is set.
public enum FanManualStatePolicy {
    public static func isVerifiedManual(
        observedMode: UInt8?,
        observedForceBit: Bool?,
        modeKeyConfirmedAbsent: Bool = false,
        forceKeyConfirmedAbsent: Bool = false
    ) -> Bool {
        guard observedMode != nil || observedForceBit != nil,
              observedMode != nil || modeKeyConfirmedAbsent,
              observedForceBit != nil || forceKeyConfirmedAbsent else { return false }
        if let observedMode, ![UInt8(0), 1, 3].contains(observedMode) { return false }
        return observedMode == 1 || observedForceBit == true
    }
}

// MARK: - SMCKit

public final class SMCKit: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "com.teamstat.VentiladorMacOS",
        category: "smc-core"
    )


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
    private var diagnosticOverrideActive = false

    /// Cached key metadata (dataSize + dataType) per FourCC key code.
    /// SMC key attributes are static for the lifetime of a connection,
    /// so caching them avoids a redundant SMC_CMD_READ_KEYINFO kernel
    /// call on every read/write cycle.
    private var keyInfoCache: [UInt32: SMCKeyData_keyInfo_t] = [:]
    private var confirmedMissingKeys: Set<UInt32> = []

    /// Cached IOHID thermal sensor readings (Apple Silicon)
    private var cachedIOHIDSensors: [String: Double] = [:]
    private var cachedIOHIDTimestamp: ContinuousClock.Instant = .now - .seconds(100)
    private let iohidCacheMaxAge: Duration = .milliseconds(500)

    private func cStringFromTuple<T>(_ tuple: T) -> String {
        var copy = tuple
        return withUnsafePointer(to: &copy) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cStr in
                String(cString: cStr)
            }
        }
    }

    private func readIOHIDSensorsDirect() -> [(key: String, name: String, category: String, icon: String, value: Double)] {
        var rawSensors = [IOHIDThermalSensor_t](repeating: IOHIDThermalSensor_t(), count: Int(MAX_IOHID_SENSORS))
        let count = read_iohid_thermal_sensors(&rawSensors, Int32(MAX_IOHID_SENSORS))
        guard count > 0 else { return [] }

        var result: [(key: String, name: String, category: String, icon: String, value: Double)] = []
        result.reserveCapacity(Int(count) + 3)

        var cpuTemps: [Double] = []
        var gpuTemps: [Double] = []
        var maxTemp: Double = 0.0

        for i in 0..<Int(count) {
            let s = rawSensors[i]
            let key = cStringFromTuple(s.key)
            let name = cStringFromTuple(s.name)
            let category = cStringFromTuple(s.category)
            let icon = cStringFromTuple(s.icon)
            let temp = s.temperature

            guard temp.isFinite, temp >= 5.0, temp <= 115.0 else { continue }

            if temp > maxTemp {
                maxTemp = temp
            }
            if category == "cpu" {
                cpuTemps.append(temp)
            } else if category == "gpu" {
                gpuTemps.append(temp)
            }

            result.append((key: key, name: name, category: category, icon: icon, value: temp))
        }

        // Add composite virtual sensors if hardware sensors were found
        if !result.isEmpty {
            if maxTemp >= 5.0 {
                result.append((
                    key: "COMPOSITE_PEAK",
                    name: "Máximo calculado",
                    category: "other",
                    icon: "flame.fill",
                    value: maxTemp
                ))
            }
            if !cpuTemps.isEmpty {
                let avgCpu = cpuTemps.reduce(0.0, +) / Double(cpuTemps.count)
                result.append((
                    key: "COMPOSITE_CPU_AVG",
                    name: "Media calculada CPU",
                    category: "cpu",
                    icon: "cpu",
                    value: avgCpu
                ))
            }
            if !gpuTemps.isEmpty {
                let avgGpu = gpuTemps.reduce(0.0, +) / Double(gpuTemps.count)
                result.append((
                    key: "COMPOSITE_GPU_AVG",
                    name: "Media calculada GPU",
                    category: "gpu",
                    icon: "square.stack.3d.up.fill",
                    value: avgGpu
                ))
            }
        }

        return result
    }

    private func refreshIOHIDCached(force: Bool = false) {
        let now = ContinuousClock.now
        // Cache an empty result too: a temporarily absent IOHID provider must
        // not trigger one complete enumeration per requested sensor in a batch.
        if !force && (now - cachedIOHIDTimestamp) < iohidCacheMaxAge {
            return
        }
        let sensors = readIOHIDSensorsDirect()
        var newCache: [String: Double] = [:]
        for s in sensors {
            newCache[s.key] = s.value
        }
        cachedIOHIDSensors = newCache
        cachedIOHIDTimestamp = now
    }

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
            Self.logger.error("AppleSMC service not found")
            return false
        }
        defer { IOObjectRelease(service) }

        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        isConnected = (result == kIOReturnSuccess)

        if isConnected {
            Self.logger.info("Connected to AppleSMC")
        } else {
            Self.logger.error("Failed to open AppleSMC (code: \(result))")
        }

        return isConnected
    }

    public func close() {
        if isConnected {
            IOServiceClose(connection)
            Self.logger.info("Disconnected from AppleSMC")
        }
        connection = 0
        isConnected = false
        keyInfoCache.removeAll()
        confirmedMissingKeys.removeAll()
        cachedIOHIDSensors.removeAll()
        cachedIOHIDTimestamp = .now - .seconds(100)
    }

    public var connected: Bool {
        return isConnected
    }

    // MARK: - Batch Operations

    /// Batches connection, fan count reading, fan parameter collection, and temperature sensor discovery.
    public func discoverSystem() -> DiscoveredSystem {
        SMCDiscoveryPolicy.discover(
            connect: { open() },
            readFanCount: { readFanCount() },
            readFans: { fanCount in discoverFans(count: fanCount) },
            readSensors: {
                discoverTemperatureSensors().map {
                    SensorData(key: $0.key, name: $0.name, category: $0.category, icon: $0.icon, value: $0.value)
                }
            }
        )
    }

    private func discoverFans(count fanCount: Int) -> [FanData] {
        (0..<fanCount).map { i in
            let actual = readFanSpeed(SMCKey.fanActualSpeed(i)) ?? 0
            let range = FanHardwareRange(
                minimum: readFanSpeed(SMCKey.fanMinSpeed(i)),
                maximum: readFanSpeed(SMCKey.fanMaxSpeed(i))
            )
            // Zero/zero explicitly marks an unavailable range. Never invent
            // hardware capabilities from generic fallback RPM values.
            let minRPM = range?.minimum ?? 0
            let maxRPM = range?.maximum ?? 0
            let name = fanCount == 1 ? "Ventilador" : (fanCount == 2 ? (i == 0 ? "Izquierdo" : "Derecho") : "Ventilador \(i + 1)")
            return FanData(id: i, name: name, actualRPM: actual, minimumRPM: minRPM, maximumRPM: maxRPM)
        }
    }

    /// Batches speed/temperature updates for all fans/sensors in a single call to minimize main actor suspension.
    public func readSystemState(
        fanIndices: [Int],
        sensorIds: [String],
        shouldContinue: @Sendable () -> Bool = { true }
    ) -> (fanRPMs: [Double?], sensorTemps: [Double?], successfulReads: Int) {
        if !isConnected && SMCReadSourcePolicy.requiresSMCConnection(fanIndices: fanIndices, sensorIDs: sensorIds) {
            _ = open()
        }

        guard isConnected else {
            if sensorIds.contains(where: { $0.hasPrefix("HID_") || $0.hasPrefix("COMPOSITE_") }) {
                refreshIOHIDCached(force: true)
                var sensorTemps: [Double?] = []
                for id in sensorIds {
                    sensorTemps.append(shouldContinue() ? readTemperature(id) : nil)
                }
                let successfulReads = sensorTemps.compactMap { $0 }.count
                return (Array(repeating: nil, count: fanIndices.count), sensorTemps, successfulReads)
            }
            return (
                Array(repeating: nil, count: fanIndices.count),
                Array(repeating: nil, count: sensorIds.count),
                0
            )
        }

        if sensorIds.contains(where: { $0.hasPrefix("HID_") || $0.hasPrefix("COMPOSITE_") }) {
            refreshIOHIDCached(force: true)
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

        guard callSMC(&inputStruct, &outputStruct) else {
            if isConnected && outputStruct.result == 0x84 {
                confirmedMissingKeys.insert(keyCode)
            }
            return nil
        }

        confirmedMissingKeys.remove(keyCode)
        keyInfoCache[keyCode] = outputStruct.keyInfo
        return outputStruct.keyInfo
    }

    // MARK: - Read Operations

    /// Read raw SMC value for a given FourCC key
    public func readKey(_ key: String) -> SMCVal_t? {
        guard isConnected, key.utf8.count == 4 else { return nil }

        let keyCode = fourCharCode(key)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return nil }
        // SMCVal_t stores a fixed 32-byte payload. A malformed or unexpected
        // key-info response must never make us interpret data beyond that
        // buffer.
        guard (1...32).contains(Int(info.dataSize)) else { return nil }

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

    /// Read temperature in Celsius from a SMC key or dynamic IOHID key
    public func readTemperature(_ key: String) -> Double? {
        if key.hasPrefix("COMPOSITE_") || key.hasPrefix("HID_") {
            refreshIOHIDCached()
            if let cached = cachedIOHIDSensors[key] {
                return cached
            }
            // Fallback for composite peak when IOHID yields no sensors but SMC keys are populated
            if key == "COMPOSITE_PEAK" {
                var maxTemp: Double = 0.0
                for scanKey in SMCKey.scanKeys {
                    if let t = readTemperature(scanKey), t > maxTemp {
                        maxTemp = t
                    }
                }
                if maxTemp >= 5.0 {
                    cachedIOHIDSensors["COMPOSITE_PEAK"] = maxTemp
                    return maxTemp
                }
            }
            return nil
        }
        guard let val = readKey(key) else { return nil }
        return SMCValueCodec.temperature(type: fourCharString(val.dataType),
            size: Int(val.dataSize), bytes: payloadBytes(val))
    }

    /// Read fan speed in RPM from a SMC key
    public func readFanSpeed(_ key: String) -> Double? {
        guard let val = readKey(key) else { return nil }
        return SMCValueCodec.fanRPM(type: fourCharString(val.dataType),
            size: Int(val.dataSize), bytes: payloadBytes(val))
    }

    /// Get the number of fans in the system
    public func readFanCount() -> Int? {
        guard let val = readKey(SMCKey.fanCount) else { return nil }
        guard let count = SMCValueCodec.unsignedInteger(type: fourCharString(val.dataType),
            size: Int(val.dataSize), bytes: payloadBytes(val)), val.dataSize == 1 else { return nil }
        let reportedCount = Int(count)
        guard (0...Self.maximumFanCount).contains(reportedCount) else { return nil }
        return reportedCount
    }

    public func getFanCount() -> Int {
        readFanCount() ?? 0
    }

    /// Discover which temperature sensors are available
    public func discoverTemperatureSensors() -> [(key: String, name: String, category: String, icon: String, value: Double)] {
        var found: [(key: String, name: String, category: String, icon: String, value: Double)] = []

        // 1. Discover dynamic IOHID sensors on Apple Silicon
        let hidSensors = readIOHIDSensorsDirect()
        if !hidSensors.isEmpty {
            found.append(contentsOf: hidSensors)
            var newCache: [String: Double] = [:]
            for s in hidSensors {
                newCache[s.key] = s.value
            }
            cachedIOHIDSensors = newCache
            cachedIOHIDTimestamp = .now
        }

        // 2. Discover standard Apple Silicon SMC scan keys
        for key in isConnected ? SMCKey.scanKeys : [] {
            if let temp = readTemperature(key), temp > 5 && temp < 115 {
                let info = SMCKey.getSensorInfo(key: key)
                if !found.contains(where: { $0.key == key }) {
                    found.append((key, info.name, info.category, info.icon, temp))
                }
            }
        }

        // Ensure composite virtual sensors exist if any hardware sensors were discovered
        let hardwareSensors = found.filter { !$0.key.hasPrefix("COMPOSITE_") }
        if !hardwareSensors.isEmpty {
            let maxTemp = hardwareSensors.map(\.value).max() ?? 0.0
            let cpuTemps = hardwareSensors.filter { $0.category == "cpu" }.map(\.value)
            let gpuTemps = hardwareSensors.filter { $0.category == "gpu" }.map(\.value)

            if !found.contains(where: { $0.key == "COMPOSITE_PEAK" }), maxTemp >= 5.0 {
                found.append(("COMPOSITE_PEAK", "Máximo calculado", "other", "flame.fill", maxTemp))
                cachedIOHIDSensors["COMPOSITE_PEAK"] = maxTemp
            }
            if !found.contains(where: { $0.key == "COMPOSITE_CPU_AVG" }), !cpuTemps.isEmpty {
                let avgCpu = cpuTemps.reduce(0.0, +) / Double(cpuTemps.count)
                found.append(("COMPOSITE_CPU_AVG", "Media calculada CPU", "cpu", "cpu", avgCpu))
                cachedIOHIDSensors["COMPOSITE_CPU_AVG"] = avgCpu
            }
            if !found.contains(where: { $0.key == "COMPOSITE_GPU_AVG" }), !gpuTemps.isEmpty {
                let avgGpu = gpuTemps.reduce(0.0, +) / Double(gpuTemps.count)
                found.append(("COMPOSITE_GPU_AVG", "Media calculada GPU", "gpu", "square.stack.3d.up.fill", avgGpu))
                cachedIOHIDSensors["COMPOSITE_GPU_AVG"] = avgGpu
            }
        }

        // Return sorted by category, then by key (prioritizing composite sensors)
        return found.sorted { a, b in
            let aIsComposite = a.key.hasPrefix("COMPOSITE_")
            let bIsComposite = b.key.hasPrefix("COMPOSITE_")
            if aIsComposite != bIsComposite {
                return aIsComposite
            }
            if a.category != b.category {
                return a.category < b.category
            }
            return a.key < b.key
        }
    }

    // MARK: - Write Operations (requires root)

    /// Low-level method to write raw bytes to an SMC key
    @discardableResult
    private func writeKey(_ key: String, bytes: [UInt8]) -> Bool {
        guard isConnected, SMCWritePolicy.permits(key: key) else { return false }

        let keyCode = fourCharCode(key)
        guard let info = resolveKeyInfo(keyCode: keyCode) else { return false }

        let size = Int(info.dataSize)
        guard size > 0, size <= 32,
              SMCWritePolicy.permits(key: key, type: fourCharString(info.dataType),
                  size: size, bytes: bytes) else { return false }

        var inputStruct = SMCKeyData_t()
        var outputStruct = SMCKeyData_t()
        inputStruct.key = keyCode
        inputStruct.keyInfo.dataSize = info.dataSize
        inputStruct.keyInfo.dataType = info.dataType
        inputStruct.data8 = UInt8(SMC_CMD_WRITE_BYTES)

        // Overwrite the already-initialized tuple without reinitializing its
        // storage. Reinitializing initialized memory is undefined behaviour
        // and can become visible under sanitizers or future toolchains.
        withUnsafeMutableBytes(of: &inputStruct.bytes) { destination in
            for index in destination.indices {
                destination[index] = 0
            }
            for index in 0..<size {
                destination[index] = bytes[index]
            }
        }

        return callSMC(&inputStruct, &outputStruct)
    }

    /// Enable manual override or restore automatic control for a specific fan
    @discardableResult
    public func enableManualMode(
        fanIndex: Int,
        manual: Bool,
        deadline requestedDeadline: ContinuousClock.Instant? = nil,
        shouldContinue: @escaping @Sendable () -> Bool = { true }
    ) -> Bool {
        guard isConnected, Self.isValidFanIndex(fanIndex) else { return false }

        if !manual {
            _ = writeFanMode(fanIndex: fanIndex, value: 0)
            _ = updateFSBitmask(fanIndex: fanIndex, manual: false)

            // Never treat a target write—or a successful write without
            // read-back—as proof of Automatic. Firmware must confirm that both
            // observable manual mechanisms have released the fan.
            let observedMode = readFanMode(fanIndex: fanIndex)
            let observedForceBit = readFSManualState(fanIndex: fanIndex)
            return FanAutomaticStatePolicy.isVerifiedAutomatic(
                observedMode: observedMode, observedForceBit: observedForceBit,
                modeKeyConfirmedAbsent: [SMCKey.fanMode(fanIndex), SMCKey.fanModeLowercase(fanIndex)]
                    .allSatisfy { confirmedMissingKeys.contains(fourCharCode($0)) },
                forceKeyConfirmedAbsent: confirmedMissingKeys.contains(fourCharCode(SMCKey.fanForce))
            )
        }

        let clock = ContinuousClock()
        let deadline = requestedDeadline ?? clock.now.advanced(by: .seconds(Self.manualModeUnlockTimeout))
        let mayContinue: @Sendable () -> Bool = { clock.now < deadline && shouldContinue() }
        guard mayContinue() else { return false }

        // Apple Silicon revisions can accept the mode key directly, or
        // use the global FS! bitmask on supported firmware.
        if writeFanMode(fanIndex: fanIndex, value: 1, shouldContinue: mayContinue) ||
            (mayContinue() && updateFSBitmask(fanIndex: fanIndex, manual: true, shouldContinue: mayContinue)) {
            guard mayContinue() else {
                _ = enableManualMode(fanIndex: fanIndex, manual: false)
                return false
            }
            return true
        }

        // On M2-M4, thermalmonitord can hold the fan in system mode (3).
        // Ftst asks it to yield; that transition is asynchronous, so retry the
        // mode write until firmware accepts it or the bounded timeout expires.
        if mayContinue(), writeKey(SMCKey.thermalTestMode, bytes: [1]) {
            diagnosticOverrideActive = true
            if FanControlAcquisition.pause(Self.manualModeSettleDelay, until: deadline),
               FanControlAcquisition.retry(
                   until: deadline,
                   interval: Self.manualModeRetryDelay,
                   shouldContinue: mayContinue,
                   operation: { writeFanMode(fanIndex: fanIndex, value: 1, shouldContinue: mayContinue) }
               ) {
                return true
            }
            _ = endManualControlSession()
            _ = enableManualMode(fanIndex: fanIndex, manual: false)
        }

        // A target key by itself does not prove ownership: thermalmonitord can
        // immediately overwrite it while the fan remains automatic. Because
        // the privileged helper must be able to verify both acquisition and
        // release, fail closed when this firmware exposes no observable mode
        // or force-bit capability.
        return false
    }

    /// Releases the global Apple Silicon diagnostic override after the final
    /// manually controlled fan has returned to macOS.
    @discardableResult
    public func endManualControlSession() -> Bool {
        _ = writeKey(SMCKey.thermalTestMode, bytes: [0])
        let observed: UInt32?
        if let value = readKey(SMCKey.thermalTestMode), value.dataSize == 1 {
            observed = SMCValueCodec.unsignedInteger(type: fourCharString(value.dataType),
                size: Int(value.dataSize), bytes: payloadBytes(value))
        } else {
            observed = nil
        }
        // Unsupported diagnostic keys are harmless when this connection never
        // enabled that override. A successful write is not a read-back proof;
        // transport failures cannot prove absence either.
        let released = SMCDiagnosticReleasePolicy.isVerifiedReleased(
            observedValue: observed,
            keyConfirmedAbsent: confirmedMissingKeys.contains(fourCharCode(SMCKey.thermalTestMode)),
            overridePreviouslyActive: diagnosticOverrideActive
        )
        if released { diagnosticOverrideActive = false }
        return released
    }

    /// Keeps thermalmonitord yielded while the helper owns at least one fan.
    @discardableResult
    public func maintainManualControlSession() -> Bool {
        // Direct mode acquisition does not need an additional diagnostic write.
        guard diagnosticOverrideActive else { return true }
        return writeKey(SMCKey.thermalTestMode, bytes: [1])
    }

    private func writeFanMode(
        fanIndex: Int,
        value: UInt8,
        shouldContinue: () -> Bool = { true }
    ) -> Bool {
        for key in [SMCKey.fanMode(fanIndex), SMCKey.fanModeLowercase(fanIndex)] {
            guard shouldContinue() else { return false }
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
            guard let value = readKey(key), value.dataSize == 1,
                  let mode = SMCValueCodec.unsignedInteger(type: fourCharString(value.dataType),
                    size: Int(value.dataSize), bytes: payloadBytes(value)) else { continue }
            return UInt8(mode)
        }
        return nil
    }

    /// Confirms effective ownership through either mode or the legacy force
    /// mask without treating a failed read as an unsupported mechanism.
    public func isFanInVerifiedManualMode(fanIndex: Int) -> Bool {
        guard isConnected, Self.isValidFanIndex(fanIndex) else { return false }
        let mode = readFanMode(fanIndex: fanIndex)
        let force = readFSManualState(fanIndex: fanIndex)
        return FanManualStatePolicy.isVerifiedManual(
            observedMode: mode,
            observedForceBit: force,
            modeKeyConfirmedAbsent: [SMCKey.fanMode(fanIndex), SMCKey.fanModeLowercase(fanIndex)]
                .allSatisfy { confirmedMissingKeys.contains(fourCharCode($0)) },
            forceKeyConfirmedAbsent: confirmedMissingKeys.contains(fourCharCode(SMCKey.fanForce))
        )
    }

    private func updateFSBitmask(
        fanIndex: Int,
        manual: Bool,
        shouldContinue: () -> Bool = { true }
    ) -> Bool {
        guard let value = readKey(SMCKey.fanForce),
              let bytes = SMCValueCodec.updatedFanMask(
                type: fourCharString(value.dataType), size: Int(value.dataSize),
                bytes: payloadBytes(value), fanIndex: fanIndex, manual: manual
              ), shouldContinue() else { return false }
        return writeKey(SMCKey.fanForce, bytes: bytes)
    }

    private func readFSManualState(fanIndex: Int) -> Bool? {
        guard Self.isValidFanIndex(fanIndex),
              let value = readKey(SMCKey.fanForce),
              value.dataSize == 1 || value.dataSize == 2,
              fanIndex < Int(value.dataSize) * 8,
              let mask = SMCValueCodec.unsignedInteger(
                type: fourCharString(value.dataType), size: Int(value.dataSize), bytes: payloadBytes(value)
              ) else { return nil }
        return mask & (UInt32(1) << fanIndex) != 0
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

        guard let bytes = SMCValueCodec.encodedFanRPM(rpm,
            type: fourCharString(info.dataType), size: Int(info.dataSize)) else { return false }
        return writeKey(targetKey, bytes: bytes)
    }

    private func payloadBytes(_ value: SMCVal_t) -> [UInt8] {
        var bytes = value.bytes
        return withUnsafeBytes(of: &bytes) { Array($0) }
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
            // A sleeping/restarted SMC service leaves the old IOKit handle
            // looking connected. Drop it on transport failures so the next
            // discovery or watchdog pass can open a fresh connection.
            if result == kIOReturnNoDevice ||
                result == kIOReturnNotOpen ||
                result == kIOReturnOffline {
                close()
            }
            // Firmware result bytes are not evidence when transport failed.
            output = SMCKeyData_t()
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
            output = SMCKeyData_t()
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
