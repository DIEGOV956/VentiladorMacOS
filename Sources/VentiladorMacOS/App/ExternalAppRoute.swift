import Foundation
import VentiladorAutomationCore

/// URL navigation may select a proposed action, but never authorizes a write.
enum ExternalAppRoute: Equatable {
    case dashboard
    case learning
    case report
    case profile(UUID)
    case review(AutomationCommand)

    static func parse(_ url: URL, now: Date = Date()) -> Self? {
        if let command = AutomationCommand.parse(url, now: now) { return .review(command) }
        if let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == "ventilador", parts.host == "profile", parts.path.isEmpty,
            parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
            let items = parts.queryItems, items.count == 1, items[0].name == "profileID",
            let value = items[0].value, let identifier = UUID(uuidString: value)
        {
            return .profile(identifier)
        }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == "ventilador", parts.path.isEmpty,
            parts.user == nil, parts.password == nil, parts.port == nil,
            parts.query == nil, parts.fragment == nil
        else { return nil }
        switch parts.host {
        case "dashboard": return .dashboard
        case "learning": return .learning
        case "report": return .report
        default: return nil
        }
    }
}
