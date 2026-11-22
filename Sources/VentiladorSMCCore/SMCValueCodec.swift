import Foundation

public struct FanHardwareRange: Equatable, Sendable {
    public let minimum: Double
    public let maximum: Double

    public init?(minimum: Double?, maximum: Double?) {
        guard let minimum, let maximum,
              SMCKit.isValidFanSpeed(minimum), SMCKit.isValidFanSpeed(maximum),
              maximum > minimum else { return nil }
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// Wire formats are validated together with their reported payload size.
/// Integers/fixed point use big endian; Apple Silicon floats use little endian.
public enum SMCValueCodec {
    public static func temperature(type: String, size: Int, bytes: [UInt8]) -> Double? {
        let value: Double?
        switch type {
        case "flt ": value = float(size: size, bytes: bytes)
        case "sp78", "sp87":
            guard size == 2, bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            value = Double(raw) / (type == "sp78" ? 256 : 128)
        default: return nil
        }
        guard let value, value.isFinite else { return nil }
        return value
    }

    public static func fanRPM(type: String, size: Int, bytes: [UInt8]) -> Double? {
        let value: Double?
        switch type {
        case "flt ": value = float(size: size, bytes: bytes)
        case "fpe2":
            guard size == 2, bytes.count >= 2 else { return nil }
            value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        default: return nil
        }
        guard let value, SMCKit.isValidFanSpeed(value) else { return nil }
        return value
    }

    public static func encodedFanRPM(_ rpm: Double, type: String, size: Int) -> [UInt8]? {
        guard SMCKit.isValidFanSpeed(rpm) else { return nil }
        switch type {
        case "flt ":
            guard size == 4 else { return nil }
            let bits = Float(rpm).bitPattern
            return (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
        case "fpe2":
            guard size == 2 else { return nil }
            let raw = UInt16(rpm * 4)
            return [UInt8(truncatingIfNeeded: raw >> 8), UInt8(truncatingIfNeeded: raw)]
        default: return nil
        }
    }

    public static func unsignedInteger(type: String, size: Int, bytes: [UInt8]) -> UInt32? {
        let expectedSize: Int
        switch type {
        case "ui8 ": expectedSize = 1
        case "ui16": expectedSize = 2
        case "ui32": expectedSize = 4
        default: return nil
        }
        guard size == expectedSize, bytes.count >= size else { return nil }
        return bytes.prefix(size).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func updatedFanMask(
        type: String, size: Int, bytes: [UInt8], fanIndex: Int, manual: Bool
    ) -> [UInt8]? {
        guard type == "ui8 " || type == "ui16",
              size == 1 || size == 2,
              SMCKit.isValidFanIndex(fanIndex), fanIndex < size * 8,
              let mask = unsignedInteger(type: type, size: size, bytes: bytes) else { return nil }
        let bit = UInt32(1) << fanIndex
        let next = manual ? mask | bit : mask & ~bit
        return (0..<size).map { UInt8(truncatingIfNeeded: next >> ((size - 1 - $0) * 8)) }
    }

    private static func float(size: Int, bytes: [UInt8]) -> Double? {
        guard size == 4, bytes.count >= 4 else { return nil }
        let bits = bytes.prefix(4).enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << ($1.offset * 8))
        }
        return Double(Float(bitPattern: bits))
    }
}

/// The app can request fan modes/targets, never voltage or power-rail settings.
public enum SMCWritePolicy {
    public static func permits(key: String) -> Bool {
        if key == "FS! " || key == "Ftst" { return true }
        let bytes = Array(key.utf8)
        guard bytes.count == 4, bytes[0] == 70, (48...57).contains(bytes[1]) else { return false }
        return ["Md", "md", "Tg"].contains(String(decoding: bytes.suffix(2), as: UTF8.self))
    }

    public static func permits(key: String, type: String, size: Int, bytes: [UInt8]) -> Bool {
        guard permits(key: key), bytes.count == size else { return false }
        if key.hasSuffix("Tg") {
            return SMCValueCodec.fanRPM(type: type, size: size, bytes: bytes) != nil
        }
        if key == "FS! " {
            guard type == "ui8 " || type == "ui16" else { return false }
            return SMCValueCodec.unsignedInteger(type: type, size: size, bytes: bytes) != nil
        }
        // Mode and diagnostic flags are ui8 booleans; unknown types or values
        // must not acquire a new interpretation just because they fit one byte.
        return type == "ui8 " && size == 1 && bytes[0] <= 1
    }
}

public enum SMCDiagnosticReleasePolicy {
    public static func isVerifiedReleased(
        observedValue: UInt32?, keyConfirmedAbsent: Bool, overridePreviouslyActive: Bool
    ) -> Bool {
        if let observedValue { return observedValue == 0 }
        return keyConfirmedAbsent && !overridePreviouslyActive
    }
}
