import Foundation
import UserNotifications
import AppKit
import Combine

@MainActor
struct ThermalAlertNotificationClient {
    var authorizationStatus: @MainActor @Sendable () async -> UNAuthorizationStatus
    var requestAuthorization: @MainActor @Sendable () async throws -> Void
    var deliver: @MainActor @Sendable (UNNotificationRequest) async throws -> Void

    static let system = Self(
        authorizationStatus: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus },
        requestAuthorization: {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        },
        deliver: { try await UNUserNotificationCenter.current().add($0) }
    )
}

struct ThermalAlertPolicy {
    private var lastAlertTime: TimeInterval?
    private let cooldown: TimeInterval = 10 * 60

    static func normalizedThreshold(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 65), 100) : 85
    }

    mutating func notificationTemperature(
        composite: Double,
        maximum: Double,
        threshold: Double,
        now: TimeInterval
    ) -> Int? {
        // Use the same sensor bounds as fan control before converting to Int.
        let observed = ThermalSignalPolicy.controlTemperature(composite: composite, maximum: maximum)
        guard observed >= Self.normalizedThreshold(threshold), now.isFinite, now >= 0 else { return nil }
        if let lastAlertTime, now - lastAlertTime < cooldown { return nil }
        lastAlertTime = now
        return Int(observed)
    }
}

@MainActor
final class ThermalAlertService: ObservableObject {
    @Published var isEnabled: Bool {
        didSet { preferences?.set(isEnabled, forKey: "thermalAlertsEnabled") }
    }
    @Published var threshold: Double {
        didSet {
            let normalized = ThermalAlertPolicy.normalizedThreshold(threshold)
            if threshold != normalized { threshold = normalized }
            preferences?.set(normalized, forKey: "thermalAlertThreshold")
        }
    }
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private var policy = ThermalAlertPolicy()
    private let preferences: UserDefaults?
    private let notificationCenterAvailable: Bool
    private let notificationClient: ThermalAlertNotificationClient
    private let monotonicTime: @MainActor @Sendable () -> TimeInterval
    private var deliveryTask: Task<Void, Never>?
    private var activationObserver: AnyCancellable?
    private var retryAfter: TimeInterval = 0
    private var authorizationRefreshGeneration: UInt64 = 0

    init(
        previewMode: Bool = false,
        preferences: UserDefaults = .standard,
        notificationCenterAvailable: Bool = Bundle.main.bundleIdentifier != nil,
        notificationClient: ThermalAlertNotificationClient = .system,
        monotonicTime: @escaping @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        // Command-line previews and unit tests are not application bundles.
        // More importantly, visual previews must never contact notification
        // services or inherit a user's alert preferences.
        self.notificationCenterAvailable = !previewMode && notificationCenterAvailable
        self.preferences = previewMode ? nil : preferences
        self.notificationClient = notificationClient
        self.monotonicTime = monotonicTime
        isEnabled = previewMode
            ? false
            : (preferences.object(forKey: "thermalAlertsEnabled") as? Bool ?? true)
        let saved = previewMode ? 85 : (preferences.object(forKey: "thermalAlertThreshold") as? Double ?? 85)
        threshold = ThermalAlertPolicy.normalizedThreshold(saved)
        if self.notificationCenterAvailable {
            refreshAuthorizationStatus()
            activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshAuthorizationStatus() }
        }
    }

    func requestAuthorization() {
        guard notificationCenterAvailable else { return }
        Task {
            try? await notificationClient.requestAuthorization()
            refreshAuthorizationStatus()
        }
    }

    func evaluate(composite: Double, maximum: Double, decision: String?) {
        let now = monotonicTime()
        // An undeliverable alert must not consume the ten-minute cooldown.
        guard notificationCenterAvailable, isEnabled,
              authorizationStatus == .authorized || authorizationStatus == .provisional,
              deliveryTask == nil, now.isFinite, now >= retryAfter else { return }
        var nextPolicy = policy
        guard let observed = nextPolicy.notificationTemperature(
                composite: composite,
                maximum: maximum,
                threshold: threshold,
                now: now
              ) else { return }

        let content = UNMutableNotificationContent()
        content.title = "Temperatura elevada".localized
        let defaultDecision = "Ventilador está priorizando la refrigeración.".localized
        let currentDecision = decision ?? defaultDecision
        content.body = "Se detectaron %d °C. %@".localized(observed, currentDecision)
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "thermal-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        let committedPolicy = nextPolicy
        deliveryTask = Task { @MainActor [weak self, notificationClient] in
            do {
                try await notificationClient.deliver(request)
                self?.policy = committedPolicy
            } catch {
                // Retry failures without issuing a request on every sensor poll.
                if let self { self.retryAfter = self.monotonicTime() + 30 }
            }
            self?.deliveryTask = nil
        }
    }

    func refreshAuthorizationStatus() {
        guard notificationCenterAvailable else { return }
        authorizationRefreshGeneration &+= 1
        let generation = authorizationRefreshGeneration
        Task { @MainActor [weak self, notificationClient] in
            let status = await notificationClient.authorizationStatus()
            guard let self, self.authorizationRefreshGeneration == generation else { return }
            self.authorizationStatus = status
        }
    }

    /// Lets lifecycle tests observe completion without real notifications.
    func waitForPendingDelivery() async {
        await deliveryTask?.value
    }
}
