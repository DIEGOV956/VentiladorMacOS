# Seguridad de Ventilador macOS

Alcance de esta política para **8.6.0, build 860**, Apple Silicon. La validación de la distribución se describe en [RELEASE.md](RELEASE.md).

El control térmico utiliza un motor estadístico adaptativo y una red neuronal local. El aprendizaje por aplicación observa temperatura, tendencia térmica, carga de CPU y posibles cargas Metal/GPU inferidas por identidad de procesos y estado de batería. El resumen opcional de Apple Intelligence trabaja con métricas y únicamente selecciona frases factuales; no tiene herramientas ni acceso al hardware. El controlador determinista y el watchdog monotónico conservan las únicas rutas autorizadas hacia los ventiladores.

Las URLs externas solo abren navegación o una solicitud que debe revisarse en la app. Un UUID y una fecha reciente no prueban autorización: la ruta URL nunca encola una orden ejecutable. La extensión WidgetKit no se comunica con el helper privilegiado. App Intents conserva las comprobaciones existentes de autorización, límites físicos y frescura.

## Arquitectura privilegiada

- El monitoreo del SMC se realiza sin privilegios.
- El control registra un daemon incluido dentro de la app mediante `SMAppService`; `launchd` administra su ejecución como root.
- La app y el daemon se comunican exclusivamente mediante un servicio XPC privilegiado con interfaz cerrada.
- El daemon extrae el `audit_token_t` de 32 bytes del kernel directamente de la conexión XPC (mediante el selector `auditToken` en el runtime de Objective-C) y utiliza el atributo `kSecGuestAttributeAudit` en lugar del PID para la validación criptográfica con `Security.framework`, mitigando condiciones de carrera TOCTOU o reciclaje de PIDs (`execve`). Valida la firma estricta, identificador de bundle, ruta canónica y CDHash contra el ejecutable principal contenido junto al daemon. Localiza su binario con `_NSGetExecutablePath` y valida la estructura `Contents/MacOS` estándar de ServiceManagement (y el layout `Contents/Library/HelperTools` solo durante la migración), sin confiar en el `argv[0]` relativo entregado por `launchd`. En compilaciones ad-hoc comunitarias, verifica además mediante `stat()` que el ejecutable de la app sea inmutable para otros usuarios y grupos (`st_mode & 0o022 == 0`). En distribución con Developer ID exige idéntico Team ID.
- El verificador de actualizaciones valida la firma Ed25519 sobre un manifiesto canónico con sanitización estricta de caracteres de control (`\n`, `\r`, `\`), neutralizando inyecciones en la cadena de digestión.
- No se usa Keychain, AppleScript de administrador, `sudo`, binarios `setuid` ni tokens compartidos.
- Cada orden valida el índice contra el número físico de ventiladores y limita las RPM al intervalo mínimo/máximo informado por el SMC.
- Si los límites físicos faltan o son inválidos, Manual/Inteligente quedan bloqueados. No se fabrican mínimos o máximos para sustituir una lectura fallida.
- El puente comprueba el tamaño y los desplazamientos del protocolo SMC al compilar. Los valores validan tipo, longitud y contenido; la máscara heredada `FS! ` conserva el orden big endian y los bits de los otros ventiladores.
- La escritura de bajo nivel es privada y admite exclusivamente objetivos y modos de ventilador, `FS! ` y `Ftst`, con tamaño y tipo exactos. No permite escribir claves de voltaje, energía ni límites físicos.
- La transición a Manual escribe modo y objetivo dentro de una operación serializada, verifica ambas lecturas y solicita recuperación a Automático ante fallo. No se asume que la escritura del objetivo por sí sola confirme el modo manual.
- Un watchdog monotónico solicita Automático al llegar al plazo de 12 segundos sin heartbeats o ante tiempos inválidos. La desconexión del cliente, el reposo y los cambios de alimentación también solicitan recuperación. Los fallos de recuperación quedan pendientes de reintento; una petición no prueba que el firmware la haya ejecutado.
- La adquisición manual comparte un presupuesto de ocho segundos desde la recepción XPC, incluida la espera en cola y los reintentos internos. También se limita respecto al último heartbeat para reservar margen antes del watchdog; una petición vencida no renueva la cesión ni se presenta como aceptada. El presupuesto limita los reintentos cooperativos: una llamada síncrona a IOKit depende de la respuesta del firmware.
- Un interlock independiente devuelve los ventiladores a Automático y suspende temporalmente el tráfico SMC al cambiar entre corriente y batería.
- La frescura se valida por sensor y por categoría crítica. Ambiente o batería no pueden sustituir una señal vencida de CPU/GPU; al perderla, la app anula el control y solicita al helper una restauración inmediata.
- El evaluador shadow no escribe al SMC. Si detecta error predictivo sostenido, oscilación, calor crítico o recuperaciones repetidas, aísla los ajustes aprendidos y mantiene las curvas y pisos físicos conservadores.
- Ante `ProcessInfo.thermalState == .critical`, app y helper bloquean control activo y solicitan regulación nativa. El helper también lo comprueba durante reintentos y desde el watchdog, independientemente de la interfaz.
- El helper no admite ejecución de comandos, escritura de archivos ni acceso de red.
- La recuperación exige lectura de confirmación de todos los mecanismos disponibles, incluida la liberación de `Ftst`. Una lectura fallida no demuestra ausencia ni Auto. El estado pendiente se comunica a la app y bloquea nuevas órdenes activas hasta recuperarse.
- La versión mínima de implementación del helper es 14, para que una app nueva no considere suficiente un daemon anterior sin estas protecciones.

## Distribución

La **Community Build** pública usa Hardened Runtime y firma ad-hoc, no contiene certificados, claves privadas ni secretos del desarrollador y no está validada ni notarizada por Apple. Requiere aprobación manual de Gatekeeper y debe distribuirse únicamente con un SHA-256 publicado. El empaquetado valida DMG, versión/build, arquitectura, permisos, app/helper y firma; un canal Developer ID también falla si faltan notarización, stapling o los datos del manifiesto firmado. Antes de crear el instalador se compara el Team ID configurado con las firmas verificadas de app y helper; la comprobación final exige además que coincida la firma del DMG.

## Riesgo residual

Apple no documenta públicamente todas las claves SMC y puede cambiar su comportamiento según hardware o macOS. La clave diagnóstica `Ftst` se usa como alternativa cuando no se puede adquirir directamente el modo manual, para pedir que el controlador térmico nativo ceda el control. Solo se renueva si esta conexión necesitó activarla y hay algún ventilador confirmado en manual; las solicitudes pendientes por sí solas no bastan. Manual/Inteligente no equivalen a mantener intacta la curva de macOS. El servicio reduce la superficie privilegiada y solicita recuperación automática, pero no puede eliminar los riesgos físicos de modificar ventiladores ni garantizar que el firmware ejecute una orden. El modo de solo monitoreo queda disponible sin registrar el daemon.

## Datos

Los perfiles, reglas, historial y modelo estadístico permanecen en `~/Library/Application Support/VentiladorMacOS/`. No contienen documentos ni contenido de ventanas. Las exportaciones son acciones explícitas y pueden incluir identificadores de aplicaciones, métricas térmicas y el modelo del Mac.

La CPU por aplicación se calcula desde contadores del kernel en ticks Mach, convertidos con la base temporal de la máquina. Cada muestra usa reloj monotónico e identidad de inicio del proceso; una reutilización de PID no hereda el delta anterior. 100 % significa un núcleo y se admiten valores superiores. La memoria se muestra en MiB y puede incluir páginas compartidas; la indicación GPU es una inferencia, no una medición porcentual.

La carga de batería se obtiene de `kIOPSIsChargingKey`. Estar enchufado no demuestra estar cargando. Los fallos de lectura se consideran desconocidos y no simulan un cambio de fuente de energía. No se deduce throttling medido a partir de una temperatura universal: los umbrales numéricos pertenecen a la política conservadora de la app.

## Validación

Las pruebas aisladas cubren validación de solicitudes, plazos, restauración a Automático y empaquetado. La autorización del helper y la respuesta de los ventiladores se comprueban en hardware por versión de macOS. [Guía de publicación](RELEASE.md)

## Reporte responsable

Reporta vulnerabilidades mediante un [Security Advisory privado](https://github.com/DIEGOV956/VentiladorMacOS/security/advisories/new). Incluye versión, modelo de Mac, versión de macOS y pasos mínimos de reproducción, sin datos privados. No publiques instrucciones de explotación mientras exista una versión afectada sin corregir.
