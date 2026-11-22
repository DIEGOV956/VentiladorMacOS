import Foundation

enum WelcomeTourPolicy {
    static let currentVersion = 1
    static let completedVersionKey = "welcomeTourCompletedVersion"

    /// Used after an explicit dashboard request, never to open a login window.
    static func shouldPresent(defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: completedVersionKey) < currentVersion
    }

    static func complete(defaults: UserDefaults = .standard) {
        defaults.set(max(currentVersion, defaults.integer(forKey: completedVersionKey)), forKey: completedVersionKey)
        defaults.set(true, forKey: "hasSeenWelcome")
    }
}

enum WelcomeTourStep: Int, CaseIterable {
    case menuBar, modes, temperature, learning, diagnostics

    var title: String {
        switch self {
        case .menuBar: "Todo empieza en la barra de menús"
        case .modes: "Elige quién regula los ventiladores"
        case .temperature: "Entiende las temperaturas"
        case .learning: "Inteligente se adapta al uso"
        case .diagnostics: "Comprueba y empieza"
        }
    }

    var symbol: String {
        switch self {
        case .menuBar: "menubar.rectangle"
        case .modes: "fan"
        case .temperature: "thermometer.medium"
        case .learning: "brain.head.profile"
        case .diagnostics: "checkmark.shield"
        }
    }

    var explanation: String {
        switch self {
        case .menuBar:
            "Ventilador vive junto al reloj del Mac. Pulsa su icono para consultar el estado o cambiar de modo. El panel completo se abre cuando lo pides."
        case .modes:
            "Prueba las opciones de este ejemplo para conocer la diferencia. El recorrido no cambia el modo del equipo."
        case .temperature:
            "Máxima es la lectura más caliente disponible y guía las protecciones. Compuesta resume varias lecturas para mostrar el estado general."
        case .learning:
            "El modo Inteligente combina temperatura, tendencia y carga de las aplicaciones. El aprendizaje local mejora sus previsiones a medida que reúne observaciones."
        case .diagnostics:
            "En Diagnóstico puedes consultar la batería y comprobar la respuesta de los ventiladores. La prueba sube temporalmente las RPM y, al terminar, devuelve el control a macOS."
        }
    }
}
