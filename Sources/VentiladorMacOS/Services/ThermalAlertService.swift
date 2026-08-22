import Foundation
import UserNotifications

@MainActor
final class ThermalAlertService: ObservableObject {
    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "thermalAlertsEnabled") }
    }
    @Published var threshold: Double {
        didSet {
            threshold = min(max(threshold, 65), 100)
            UserDefaults.standard.set(threshold, forKey: "thermalAlertThreshold")
        }
    }
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private var lastAlertDate = Date.distantPast
    private var wasAboveThreshold = false
    private let cooldown: TimeInterval = 10 * 60
    private let notificationCenterAvailable: Bool

    init(previewMode: Bool = false) {
        // Command-line previews and unit tests are not application bundles.
        // More importantly, visual previews must never contact notification
        // services or inherit a user's alert preferences.
        notificationCenterAvailable = !previewMode && Bundle.main.bundleIdentifier != nil
        isEnabled = previewMode
            ? false
            : (UserDefaults.standard.object(forKey: "thermalAlertsEnabled") as? Bool ?? false)
        let saved = previewMode ? 0 : UserDefaults.standard.double(forKey: "thermalAlertThreshold")
        threshold = saved > 0 ? saved : 85
        if notificationCenterAvailable {
            refreshAuthorizationStatus()
        }
    }

    func requestAuthorization() {
        guard notificationCenterAvailable else { return }
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            refreshAuthorizationStatus()
        }
    }

    func evaluate(composite: Double, maximum: Double, decision: String?) {
        guard notificationCenterAvailable, isEnabled else {
            wasAboveThreshold = false
            return
        }
        let observed = max(composite, maximum)
        let isAbove = observed >= threshold
        defer { wasAboveThreshold = isAbove }
        guard isAbove,
              (!wasAboveThreshold || Date().timeIntervalSince(lastAlertDate) >= cooldown) else { return }

        lastAlertDate = Date()
        let content = UNMutableNotificationContent()
        content.title = "Temperatura elevada".localized
        let defaultDecision = "Ventilador está priorizando la refrigeración.".localized
        let currentDecision = decision ?? defaultDecision
        content.body = "Se detectaron %d °C. %@".localized(Int(observed), currentDecision)
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "thermal-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in self?.authorizationStatus = status }
        }
    }
}
