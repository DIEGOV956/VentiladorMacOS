// UserAgreement.swift
// Versioned end-user agreement and transparent local-data disclosure.

import Foundation

struct AgreementSection: Identifiable, Sendable {
    let id: Int
    let title: String
    let body: String
}

enum UserAgreement {
    static let version = "2026.08.4"
    static let effectiveDate = "24 de agosto de 2026"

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
            body: "El control manual o inteligente puede cambiar ruido, consumo energético, temperatura y desgaste. La aplicación limita cada orden al rango físico informado por el SMC, exige lecturas recientes de categorías térmicas críticas, restaura Automático al perder CPU/GPU o al salir cuando esa opción está activa y prioriza la refrigeración ante presión térmica. Aun así, usted debe vigilar el equipo y volver a Automático si observa comportamiento anormal."
        ),
        AgreementSection(
            id: 4,
            title: "Componente privilegiado",
            body: "El monitoreo no requiere privilegios. Para escribir RPM, la aplicación registra mediante SMAppService un daemon mínimo administrado por launchd. La comunicación usa XPC privilegiado y el daemon valida la identidad de firma del proceso conectado, su identificador, Team ID, ruta, CDHash y usuario antes de aceptar comandos. También valida índices y rangos físicos y dispone de un watchdog que restaura Automático si pierde contacto con la aplicación. No guarda contraseñas, no usa secretos compartidos y no solicita ni utiliza el llavero de inicio de sesión. Puede eliminar el servicio desde Ajustes y continuar en modo de solo monitoreo."
        ),
        AgreementSection(
            id: 5,
            title: "Motor inteligente local",
            body: "El modo Inteligente que controla la curva no es generativo: es un modelo estadístico adaptativo local mediante regresión online que observa únicamente métricas agregadas de recursos del sistema (porcentaje de uso de CPU, huella de memoria residente en MiB, impacto térmico estimado, velocidad en RPM y fuente de alimentación). Esta observación tiene como único fin anticipar la refrigeración adecuada para evitar sobrecalentamiento. La inteligencia local NO examina cómo interactúa el usuario con sus aplicaciones ni qué contenidos se visualizan en ellas."
        ),
        AgreementSection(
            id: 6,
            title: "Privacidad y datos",
            body: "La aplicación no envía telemetría ni vende datos. Las comprobaciones de actualización, cuando el usuario las habilita o solicita, descargan únicamente un manifiesto firmado y el instalador desde el canal configurado. Cuando el monitoreo consciente de apps está activo, analiza localmente los procesos en ejecución exclusivamente a nivel de métricas de rendimiento del sistema (porcentaje de CPU y memoria residente en MiB) para anticipar la huella térmica; jamás lee ni analiza el contenido de sus aplicaciones, archivos, documentos, pantallas, ventanas abiertas, teclas, audio, cámara ni historial de navegación web. Todo el procesamiento y almacenamiento se realiza exclusivamente de forma local y privada en su Mac."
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
