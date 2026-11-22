import AppKit

/// AppKit posts willTerminate on the main thread. A selector observer handles
/// it synchronously so persistence finishes before that notification returns;
/// scheduling delivery onto the run loop can lose the final partial window.
@MainActor
final class LearningTerminationObserver: NSObject {
    private let notificationCenter: NotificationCenter
    private let learningEngine: AdaptiveLearningEngine
    private let now: () -> Date

    init(
        learningEngine: AdaptiveLearningEngine,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = { Date() }
    ) {
        self.learningEngine = learningEngine
        self.notificationCenter = notificationCenter
        self.now = now
        super.init()
        notificationCenter.addObserver(
            self,
            selector: #selector(persistBeforeTermination(_:)),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    @objc private func persistBeforeTermination(_ notification: Notification) {
        learningEngine.finishActiveObservations(at: now())
        learningEngine.flushPendingSave()
    }

    isolated deinit {
        notificationCenter.removeObserver(self)
    }
}
