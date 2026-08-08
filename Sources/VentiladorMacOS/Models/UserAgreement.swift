// UserAgreement.swift
// Versioned end-user agreement and transparent local-data disclosure.

import Foundation

struct AgreementSection: Identifiable, Sendable {
    let id: Int
    let title: String
    let body: String
}

enum UserAgreement {
    static let version = "2026.08.2"
    static let effectiveDate = "8 de agosto de 2026"

    static let sections: [AgreementSection] = [
        AgreementSection(
            id: 1,
            title: "Licencia de uso",
            body: "El código fuente y los binarios oficiales de Ventilador macOS se distribuyen bajo la licencia MIT incluida con la aplicación. Esta licencia permite usar, copiar, modificar y redistribuir el software conservando el aviso de copyright y la licencia. No autoriza el uso del software para eludir controles de seguridad ni elimina las limitaciones de responsabilidad indicadas aquí."
        ),
        AgreementSection(
            id: 2,
            title: "Naturaleza experimental del control SMC",
            body: "La aplicación lee sensores y, con autorización explícita, escribe objetivos de ventilación mediante interfaces SMC no documentadas públicamente por Apple. La disponibilidad y el significado de estas claves pueden variar entre modelos y versiones de macOS. macOS puede ignorar o reemplazar una orden para proteger el equipo."
        ),
        AgreementSection(
            id: 3,
            title: "Riesgo y reglas de seguridad",
            body: "El control manual o inteligente puede cambiar ruido, consumo energético, temperatura y desgaste. La aplicación limita cada orden al rango físico informado por el SMC, restaura el modo automático al salir cuando esa opción está activa y prioriza la refrigeración ante presión térmica. Aun así, usted debe vigilar el equipo y volver a Automático si observa comportamiento anormal."
        ),
        AgreementSection(
            id: 4,
            title: "Componente privilegiado",
            body: "El monitoreo no requiere privilegios. Para escribir RPM, la aplicación registra mediante SMAppService un daemon mínimo administrado por launchd. La comunicación usa XPC privilegiado y el daemon valida la identidad de firma del proceso conectado, su identificador, Team ID, ruta, CDHash y usuario antes de aceptar comandos. También valida índices y rangos físicos y dispone de un watchdog que restaura Automático si pierde contacto con la aplicación. No guarda contraseñas, no usa secretos compartidos y no solicita ni utiliza el llavero de inicio de sesión. Puede eliminar el servicio desde Ajustes y continuar en modo de solo monitoreo."
        ),
        AgreementSection(
            id: 5,
            title: "Motor inteligente local",
            body: "El modo Inteligente no es un chatbot ni una IA generativa. Es un modelo estadístico adaptativo local: observa sesiones de aplicaciones demandantes, temperatura, tendencia térmica, carga global de CPU, RPM y estado de batería; aprende perfiles por aplicación y ajusta una predicción mediante regresión online. Las decisiones conservadoras requieren suficientes observaciones y muestran su nivel de confianza."
        ),
        AgreementSection(
            id: 6,
            title: "Privacidad y datos",
            body: "La aplicación no envía telemetría ni vende datos. Las comprobaciones de actualización, cuando el usuario las habilita o solicita, descargan únicamente un manifiesto firmado y el instalador desde el canal configurado. Cuando el monitoreo consciente de apps está activo, procesa localmente las aplicaciones en ejecución para detectar carga de CPU y puede guardar perfiles de las sesiones demandantes; esta función puede desactivarse desde Ajustes. El historial térmico, perfiles, reglas y modelo predictivo se guardan localmente en Application Support y pueden incluir identificadores, nombres de aplicaciones y métricas térmicas agregadas. No se registran documentos, contenido de ventanas, teclas, audio, cámara ni navegación."
        ),
        AgreementSection(
            id: 7,
            title: "Exportación y eliminación",
            body: "Si usted exporta perfiles, el archivo JSON puede incluir el modelo del Mac, nombres o identificadores de aplicaciones y estadísticas térmicas. Usted decide dónde guardarlo y compartirlo. Puede borrar todo el aprendizaje desde Estadísticas del motor inteligente; desinstalar la aplicación no necesariamente elimina automáticamente archivos ya exportados."
        ),
        AgreementSection(
            id: 8,
            title: "Exactitud y disponibilidad",
            body: "Temperaturas, RPM, pronósticos y recomendaciones son estimaciones técnicas y pueden ser incompletas o incorrectas. La aplicación no sustituye diagnósticos de Apple, servicio técnico ni sistemas de seguridad. No se garantiza compatibilidad con todas las computadoras Mac o futuras versiones de macOS."
        ),
        AgreementSection(
            id: 9,
            title: "Garantías y responsabilidad",
            body: "En la medida permitida por la ley aplicable, el software se proporciona “tal cual”, sin garantías expresas o implícitas. El proveedor no será responsable por daños indirectos, pérdida de datos, lucro cesante o fallos derivados de uso indebido. Nada de este acuerdo limita derechos irrenunciables del consumidor ni responsabilidades que legalmente no puedan excluirse."
        ),
        AgreementSection(
            id: 10,
            title: "Actualizaciones y aceptación",
            body: "Las actualizaciones pueden modificar compatibilidad, salvaguardas o tratamiento local de datos. Un cambio material requerirá aceptar una nueva versión del acuerdo. Puede rechazarlo y continuar usando únicamente las funciones de monitoreo disponibles. La aceptación queda registrada localmente con la versión y fecha."
        )
    ]
}

enum UserAgreementStore {
    private static let acceptedVersionKey = "acceptedUserAgreementVersion"
    private static let acceptedDateKey = "acceptedUserAgreementDate"

    static var hasAcceptedCurrent: Bool {
        UserDefaults.standard.string(forKey: acceptedVersionKey) == UserAgreement.version
    }

    static var acceptedAt: Date? {
        UserDefaults.standard.object(forKey: acceptedDateKey) as? Date
    }

    static func acceptCurrent() {
        UserDefaults.standard.set(UserAgreement.version, forKey: acceptedVersionKey)
        UserDefaults.standard.set(Date(), forKey: acceptedDateKey)
    }

    static func revoke() {
        UserDefaults.standard.removeObject(forKey: acceptedVersionKey)
        UserDefaults.standard.removeObject(forKey: acceptedDateKey)
    }
}
