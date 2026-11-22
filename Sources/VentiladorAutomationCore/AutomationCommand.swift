import Foundation

public enum AutomationMode: String, Codable, CaseIterable, Sendable {
    case automatic, intelligent, maximum
}

/// A request opens the containing app. Only that app may check authorization
/// and apply it through its existing fan-control transaction.
public struct AutomationCommand: Equatable, Sendable {
    public let requestID: UUID
    public let issuedAt: Date
    public let action: AutomationMode?
    public let profileID: UUID?

    public init(action: AutomationMode, now: Date = Date(), requestID: UUID = UUID()) {
        self.requestID = requestID
        issuedAt = now
        self.action = action
        profileID = nil
    }

    public init(profileID: UUID, now: Date = Date(), requestID: UUID = UUID()) {
        self.requestID = requestID
        issuedAt = now
        action = nil
        self.profileID = profileID
    }

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = "ventilador"
        parts.host = "automation"
        parts.queryItems = [
            URLQueryItem(name: "requestID", value: requestID.uuidString),
            URLQueryItem(name: "issuedAt", value: String(issuedAt.timeIntervalSince1970)),
        ]
        if let action { parts.queryItems?.append(URLQueryItem(name: "action", value: action.rawValue)) }
        if let profileID { parts.queryItems?.append(URLQueryItem(name: "profileID", value: profileID.uuidString)) }
        return parts.url!
    }

    public static func parse(_ url: URL, now: Date = Date()) -> AutomationCommand? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == "ventilador", parts.host == "automation", parts.path.isEmpty,
            parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
            let items = parts.queryItems, items.count == 3,
            Set(items.map(\.name)).count == items.count,
            let request = items.first(where: { $0.name == "requestID" })?.value,
            let requestID = UUID(uuidString: request),
            let timestamp = items.first(where: { $0.name == "issuedAt" })?.value,
            let seconds = Double(timestamp), seconds.isFinite
        else { return nil }
        let issuedAt = Date(timeIntervalSince1970: seconds)
        let age = now.timeIntervalSince(issuedAt)
        guard age.isFinite, (0...60).contains(age) else { return nil }
        if let raw = items.first(where: { $0.name == "action" })?.value,
            let action = AutomationMode(rawValue: raw)
        {
            return AutomationCommand(action: action, now: issuedAt, requestID: requestID)
        }
        if let raw = items.first(where: { $0.name == "profileID" })?.value,
            let profileID = UUID(uuidString: raw)
        {
            return AutomationCommand(profileID: profileID, now: issuedAt, requestID: requestID)
        }
        return nil
    }
}
