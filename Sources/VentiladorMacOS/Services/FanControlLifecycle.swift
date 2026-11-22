import Foundation

/// A write belongs to one awake control session. Even when the Mac wakes
/// before an XPC reply arrives, that reply must not restore an older session.
struct FanControlLifecycle: Sendable {
    private(set) var generation: UInt64 = 0
    private(set) var isSystemSleeping = false
    private(set) var isScreenAsleep = false

    var allowsActiveControl: Bool { !isSystemSleeping && !isScreenAsleep }

    mutating func setSystemSleeping(_ sleeping: Bool) {
        guard sleeping != isSystemSleeping else { return }
        isSystemSleeping = sleeping
        invalidate()
    }

    mutating func setScreenAsleep(_ sleeping: Bool) {
        guard sleeping != isScreenAsleep else { return }
        isScreenAsleep = sleeping
        invalidate()
    }

    mutating func invalidate() { generation &+= 1 }

    func acceptsCompletion(from generation: UInt64) -> Bool {
        allowsActiveControl && generation == self.generation
    }
}
