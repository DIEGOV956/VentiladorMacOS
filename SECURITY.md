# Seguridad de Ventilador macOS

Alcance actual: **versión 3.3.4 (build 334)**, Apple Silicon y macOS 27 Golden Gate. Última revisión documental: **21 de agosto de 2026**.

## Arquitectura privilegiada

- El monitoreo del SMC se realiza sin privilegios.
- El control registra un daemon incluido dentro de la app mediante `SMAppService`; `launchd` administra su ejecución como root.
- La app y el daemon se comunican exclusivamente mediante un servicio XPC privilegiado con interfaz cerrada.
- El daemon obtiene del propio `NSXPCConnection` el PID y UID efectivo del cliente y valida con `Security.framework` su firma estricta, identificador, ruta y CDHash contra el ejecutable principal contenido junto al daemon. Localiza su binario con `_NSGetExecutablePath` y valida la estructura `Contents/Library/HelperTools`, sin confiar en el `argv[0]` relativo entregado por `launchd`. En distribución también exige el mismo Team ID.
- No se usa Keychain, AppleScript de administrador, `sudo`, binarios `setuid` ni tokens compartidos.
- Cada orden valida el índice contra el número físico de ventiladores y limita las RPM al intervalo mínimo/máximo informado por el SMC.
- La transición a Manual es transaccional: primero escribe y verifica un objetivo seguro; ante cualquier fallo revierte a Automático.
- Un watchdog monotónico restaura el modo Automático si desaparecen los heartbeats, se invalida la conexión, se reinicia el helper o se cierra la app. La app reconcilia la lease después de suspensión y reconexión.
- Un interlock independiente devuelve los ventiladores a Automático y suspende temporalmente el tráfico SMC al cambiar entre corriente y batería.
- El helper no admite ejecución de comandos, escritura de archivos ni acceso de red.

## Distribución

La **Community Build** pública usa Hardened Runtime y firma ad-hoc, no contiene certificados, claves privadas ni secretos del desarrollador y no está validada ni notarizada por Apple. Requiere aprobación manual de Gatekeeper y debe distribuirse únicamente con un SHA-256 publicado. Si el proyecto incorpora en el futuro un canal Developer ID, app, helper y DMG deberán usar la misma identidad, timestamp, notarización y stapling; ese canal también habilitará el manifiesto firmado y la verificación de firma, versión y hash antes de ofrecer un instalador.

## Riesgo residual

Apple no documenta públicamente todas las claves SMC y puede cambiar su comportamiento según hardware o macOS. El servicio reduce la superficie privilegiada y revierte automáticamente el control, pero no puede eliminar los riesgos físicos de modificar ventiladores. El modo de solo monitoreo queda disponible sin registrar el daemon.

## Datos

Los perfiles, reglas, historial y modelo estadístico permanecen en `~/Library/Application Support/VentiladorMacOS/`. No contienen documentos ni contenido de ventanas. Las exportaciones son acciones explícitas y pueden incluir identificadores de aplicaciones, métricas térmicas y el modelo del Mac.

## Reporte responsable

Reporta vulnerabilidades mediante un [Security Advisory privado](https://github.com/DIEGOV956/VentiladorMacOS/security/advisories/new). Incluye versión, modelo de Mac, versión de macOS y pasos mínimos de reproducción, sin datos privados. No publiques instrucciones de explotación mientras exista una versión afectada sin corregir.
