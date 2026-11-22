import Foundation

/// Cooperative retry budget shared by every layer of one acquisition. The
/// caller supplies one absolute deadline; nested attempts never start a new
/// window. Synchronous driver calls themselves cannot be preempted.
public enum FanControlAcquisition {
    @discardableResult
    public static func pause(
        _ interval: TimeInterval,
        until deadline: ContinuousClock.Instant,
        now: () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> Bool {
        let instant = now()
        guard interval.isFinite, interval >= 0, instant < deadline else { return false }
        let remaining = instant.duration(to: deadline).components
        let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
        sleep(min(interval, seconds))
        return now() < deadline
    }

    public static func retry(
        until deadline: ContinuousClock.Instant,
        interval: TimeInterval,
        now: () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        shouldContinue: () -> Bool,
        operation: () -> Bool
    ) -> Bool {
        guard interval.isFinite, interval > 0 else { return false }
        while now() < deadline && shouldContinue() {
            let succeeded = operation()
            // A blocking call completing beyond the budget cannot authorize
            // further writes or report a late acquisition as accepted.
            guard now() < deadline, shouldContinue() else { return false }
            if succeeded { return true }
            guard pause(interval, until: deadline, now: now, sleep: sleep) else { return false }
        }
        return false
    }
}
