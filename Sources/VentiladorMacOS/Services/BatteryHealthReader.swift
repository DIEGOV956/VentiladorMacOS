import Foundation
import IOKit

/// Raw charge capacity can be limited by battery health management. It is not
/// the calibrated maximum-capacity percentage shown by macOS (Apple 102589).
/// Keep this fallback explicit instead of claiming the two values are equal.
enum BatteryHealthPolicy {
    static let maximumReportBytes = 512 * 1_024

    static func telemetry(
        properties: [String: Any],
        reportedMaximumCapacity: Double? = nil,
        batteryTemperature: Double? = nil
    ) -> BatteryHealthTelemetry {
        let nested = properties["BatteryData"] as? [String: Any] ?? [:]
        func integer(_ keys: [String], minimum: Int = 1) -> Int? {
            for key in keys {
                for value in [properties[key], nested[key]] {
                    guard let number = value as? NSNumber,
                          CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
                    let candidate = number.doubleValue
                    guard candidate.isFinite, candidate.rounded(.towardZero) == candidate,
                          candidate >= Double(minimum), candidate <= 100_000 else { continue }
                    return Int(candidate)
                }
            }
            return nil
        }

        // MaxCapacity is often a normalized charge percentage (100), not mAh.
        // Never divide that key by DesignCapacity.
        let raw = integer(["AppleRawMaxCapacity", "FullChargeCapacity"])
        let design = integer(["DesignCapacity"])
        let nominal = integer(["NominalChargeCapacity"])
        let reported = validPercentage(reportedMaximumCapacity)
        let estimate: Double? = {
            guard let raw, let design else { return nil }
            let ratio = Double(raw) / Double(design) * 100
            guard ratio <= 150 else { return nil }
            return min(ratio, 100)
        }()
        let temperature = batteryTemperature.flatMap {
            $0.isFinite && (-20...100).contains($0) ? $0 : nil
        }
        let cycles = integer(["CycleCount"], minimum: 0)
        let cycleLimit = integer(["DesignCycleCount9C", "DesignCycleCount", "DesignCycleCount70"])
        let health = reported ?? estimate
        return BatteryHealthTelemetry(
            cycleCount: cycles,
            designCycleCount: cycleLimit,
            rawMaxCapacity: raw,
            designCapacity: design,
            nominalCapacity: nominal,
            healthPercentage: health,
            healthSource: reported != nil ? .macOS : (estimate != nil ? .rawEstimate : .unavailable),
            temperature: temperature,
            isAvailable: health != nil || cycles != nil || raw != nil || temperature != nil
        )
        // A single capacity/cycle sample cannot predict months of service or
        // establish cumulative thermal stress. Leave those estimates absent.
    }

    static func validPercentage(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (0...100).contains(value) else { return nil }
        return value
    }

    static func reportedMaximumCapacity(from data: Data) -> Double? {
        guard data.count <= maximumReportBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reports = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for report in reports {
            guard let info = report["sppower_battery_health_info"] as? [String: Any],
                  let value = info["sppower_battery_health_maximum_capacity"] else { continue }
            if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                if let valid = validPercentage(number.doubleValue) { return valid }
            } else if let string = value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasSuffix("%") else { continue }
                let numeric = trimmed.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                if let valid = validPercentage(Double(numeric)) { return valid }
            }
        }
        return nil
    }
}

/// Keeps a previously reported percentage only for a bounded monotonic age.
/// A failed refresh gets a shorter retry even when an older value still exists.
struct BatteryCapacityCachePolicy: Sendable {
    private var cachedMaximumCapacity: Double?
    private var lastAttempt: ContinuousClock.Instant?
    private var lastSuccess: ContinuousClock.Instant?
    private var lastAttemptSucceeded = false

    func maximumCapacity(at now: ContinuousClock.Instant = .now) -> Double? {
        guard let lastSuccess else { return nil }
        let age = lastSuccess.duration(to: now)
        return age >= .zero && age < .seconds(600) ? cachedMaximumCapacity : nil
    }

    mutating func beginRefresh(at now: ContinuousClock.Instant = .now) -> Bool {
        if let lastAttempt {
            let interval: Duration = lastAttemptSucceeded ? .seconds(300) : .seconds(60)
            guard lastAttempt.duration(to: now) >= interval else { return false }
        }
        lastAttempt = now
        return true
    }

    mutating func recordResult(_ value: Double?, at now: ContinuousClock.Instant = .now) {
        guard let value = BatteryHealthPolicy.validPercentage(value) else {
            lastAttemptSucceeded = false
            return
        }
        cachedMaximumCapacity = value
        lastSuccess = now
        lastAttemptSucceeded = true
    }
}

@MainActor
enum BatteryHealthReader {
    private static var cache = BatteryCapacityCachePolicy()
    private static var reportTask: Task<Double?, Never>?

    static func query(batteryTemperature: Double? = nil) -> BatteryHealthTelemetry {
        // The system report and registry are independent sources. Keep a valid
        // report available even when a newer Mac omits AppleSmartBattery keys.
        let dictionary = registryProperties()
        return BatteryHealthPolicy.telemetry(
            properties: dictionary,
            reportedMaximumCapacity: cache.maximumCapacity(),
            batteryTemperature: batteryTemperature
        )
    }

    private static func registryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() as? [String: Any] else { return [:] }
        return dictionary
    }

    /// Shares one bounded read across monitors. Refresh at most every five
    /// minutes after success, or once a minute after a failed attempt;
    /// telemetry polling never spawns a process at sensor frequency.
    static func refreshReportedMaximumCapacity() async {
        if let reportTask {
            _ = await reportTask.value
            return
        }
        guard cache.beginRefresh() else { return }
        let task = Task {
            let result = await readSystemReport()
            cache.recordResult(result)
            return result
        }
        reportTask = task
        _ = await task.value
        reportTask = nil
    }

    private static func readSystemReport() async -> Double? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatteryReport-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            defer { try? FileManager.default.removeItem(at: directory) }
            let output = directory.appendingPathComponent("power.json")
            let status = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/sbin/system_profiler"),
                arguments: ["SPPowerDataType", "-json", "-detailLevel", "mini", "-timeout", "5"],
                timeout: .seconds(8), terminationGrace: .milliseconds(250),
                standardOutputURL: output
            )
            guard status == 0 else { return nil }
            let handle = try FileHandle(forReadingFrom: output)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: BatteryHealthPolicy.maximumReportBytes + 1) else { return nil }
            return BatteryHealthPolicy.reportedMaximumCapacity(from: data)
        } catch {
            return nil
        }
    }
}
