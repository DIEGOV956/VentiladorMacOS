import Foundation

/// Search the visible channel metadata, keeping separate terms useful for
/// queries such as “CPU SMC” and tolerating accents and pasted whitespace.
struct SensorBrowserQuery {
    private let terms: [String]
    private let locale: Locale

    init(_ text: String, locale: Locale = .current) {
        self.locale = locale
        terms = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isEmpty: Bool { terms.isEmpty }

    func matches(_ sensor: TemperatureSensor) -> Bool {
        guard !isEmpty else { return true }
        let metadata = [
            sensor.id, sensor.name, sensor.category.rawValue,
            sensor.category.displayName, sensor.origin.rawValue,
            sensor.origin.displayName.localized,
        ]
        .joined(separator: " ")
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        return terms.allSatisfy { metadata.contains($0) }
    }
}
