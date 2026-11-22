import Foundation
import VentiladorXPCProtocol

/// A requested speed, the app's current protective target, and the last
/// acknowledged command are distinct from the measured tachometer reading.
struct ManualFanTargetStatus: Equatable, Sendable {
    let requestedRPM: Double
    let protectedRPM: Double
    let commandedRPM: Double?

    var requiresThermalProtection: Bool { protectedRPM > requestedRPM + 1 }
}

enum ManualFanTargetPolicy {
    static func status(for fan: Fan, controlTemperature: Double, commandedRPM: Double? = nil) -> ManualFanTargetStatus?
    {
        guard fan.mode == .manual,
            ThermalSignalPolicy.validTemperatureRange.contains(controlTemperature),
            let requested = fan.targetRPM,
            let bounded = FanRPMRangePolicy.clamped(requested, minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM)
        else {
            return nil
        }
        let protected = FanTargetSafetyPolicy.protectedManualTarget(
            requestedRPM: bounded, controlTemperature: controlTemperature,
            minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM
        )
        let command = commandedRPM.flatMap { value -> Double? in
            value.isFinite && (fan.minimumRPM...fan.maximumRPM).contains(value) ? value : nil
        }
        return ManualFanTargetStatus(requestedRPM: bounded, protectedRPM: protected, commandedRPM: command)
    }
}
