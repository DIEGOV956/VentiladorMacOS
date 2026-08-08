# Cambios

## 3.2.1 — 8 de agosto de 2026

- Refuerza el helper privilegiado: el cliente XPC debe coincidir en firma, identificador, Team ID, ruta, CDHash y usuario de la sesión gráfica.
- La restauración a Automático solo se acepta después de verificar por lectura que ningún modo manual conocido continúa activo.
- Conserva y reintenta recuperaciones automáticas fallidas tras reinicios, desconexiones y cambios entre corriente y batería.
- Mueve el análisis de procesos fuera del hilo principal, limita el trabajo por ciclo y detiene nuevas lecturas SMC cuando se cancela un sondeo.
- Separa visualmente las tarjetas Batería y Ambiente del mapa físico en todos los tamaños de ventana.
- Documenta compatibilidad con MacBook Neo y su chip A18 Pro, junto con los Mac de la serie M.
- Aclara el funcionamiento local del monitoreo de aplicaciones y la política pública de Community Builds sin notarización.

## 3.2.0 — 8 de agosto de 2026

- Al cambiar entre corriente y batería, devuelve inmediatamente todos los ventiladores a Automático y suspende durante cinco segundos los sondeos y escrituras SMC.
- El helper privilegiado observa la fuente de energía por separado, por lo que la protección funciona aunque la interfaz esté ocupada o `WindowServer` deje de responder.
- Durante la ventana de seguridad rechaza nuevos modos manuales, detiene la renovación de `Ftst` e interrumpe los reintentos manuales que ya estuvieran en curso.
- Después de estabilizarse macOS, reconcilia de forma controlada el modo que el usuario tenía seleccionado.
- El estado y el resultado del traspaso se incluyen en los diagnósticos del helper.
- Publicación nativa para Apple Silicon con identidad `com.teamstat.VentiladorMacOS`, documentación de privacidad y atribución a Diego Verdezoto y Team STAT.
- Community Build gratuita con firma ad-hoc, hash SHA-256 y guía explícita de aprobación manual en Gatekeeper.

## 3.1.5 — Perfiles manuales e inteligentes separados

- Los perfiles de RPM fija, como “Perfil 3000 RPM”, se muestran y se activan exclusivamente como Manual.
- El modo Inteligente sólo ofrece perfiles adaptativos con curvas y reglas térmicas.
- Crear, editar o seleccionar una velocidad fija cambia a Manual y aplica las RPM indicadas dentro del rango físico de cada ventilador.
- Al entrar en Inteligente desde un perfil fijo se selecciona automáticamente un perfil adaptativo seguro.
- Elimina la antigua ruta del motor inteligente que trataba una velocidad fija como objetivo inteligente.

## 3.1.4 — Control inteligente desde la barra

- Añade un selector segmentado nativo para cambiar todos los ventiladores entre Auto, Inteligente y Manual con el estado activo siempre visible.
- Muestra el perfil inteligente en un selector compacto y separa las velocidades manuales para evitar confundirlas con modos activos.
- Resume temperaturas por CPU, GPU, SSD y batería en vez de mostrar claves SMC repetidas o demasiado técnicas.
- Identifica el reposo administrado por macOS, agrupa la información en tarjetas de material estándar y reserva Liquid Glass para los controles.
- Añade pruebas para estados mixtos, objetivos manuales y agrupación térmica.

## 3.1.3 — Apple Silicon fan-control fix

- Valida tanto el resultado IOKit como el código devuelto por el firmware SMC y conserva el `dataType` al escribir; una operación rechazada o ignorada ya no se interpreta como exitosa.
- En Apple Silicon aplica modo+objetivo como una sola transacción verificada. Si el ventilador está detenido, mantiene el objetivo durante un ciclo corto de arranque; si el firmware aún no cede el control, conserva la orden y la reintenta automáticamente dejando el hardware en Automático.
- Reconoce las dos variantes de la clave de modo (`F0Md` y `F0md`) y amplía el timeout XPC para cubrir el desbloqueo sin falsos errores.
- Difiere los cambios del selector al siguiente turno del actor principal para evitar publicar estado durante una actualización de SwiftUI.
- Migra de forma recuperable los archivos locales creados con una protección incompatible con macOS 26 y conserva permisos privados `0600`.
- Evita la carrera de perfiles multiventilador: publica el modo deseado antes de XPC, pausa las rampas mientras se aplica y reintenta modo+objetivo aunque el rotor ya esté girando.

## 3.1.2 — Reliable helper refresh

- Espera la propagación de `unregister()` y reintenta de forma acotada el registro para evitar la carrera `Operation not permitted` de Service Management.
- Recuerda localmente una autorización anterior para recuperar el daemon tras una actualización interrumpida; no usa Keychain ni almacena credenciales.

## 3.1.1 — XPC authorization fix

- El helper obtiene su ruta real con `_NSGetExecutablePath`; funciona cuando `launchd` entrega un `argv[0]` relativo mediante `BundleProgram`.
- Se conserva la validación estricta de firma, ruta, CDHash y Team ID; no se añadió ningún secreto ni acceso a Keychain.
- La app distingue entre daemon registrado y daemon realmente accesible.
- Si una actualización cambia el helper, desregistra y vuelve a registrar el LaunchDaemon siguiendo el ciclo recomendado por Apple.
- Una autorización existente actualiza el helper automáticamente al iniciar; Ajustes del Sistema sólo se abre tras una acción explícita del usuario.
- `ping` comprueba la salud de XPC sin confundirla con la disponibilidad temporal del SMC.

## 3.1.0 — Stability

- Sondeo térmico single-flight: nunca se solapan ciclos aunque IOKit o XPC se retrasen.
- Lecturas SMC aisladas fuera del hilo principal, con reconexión tras fallos y suspensión.
- Operación XPC atómica objetivo→Manual con verificación y rollback seguro a Auto.
- Lease XPC observable para reconciliar reinicios del helper y expiraciones del watchdog.
- Watchdog monotónico; conserva y reintenta restauraciones fallidas.
- El helper restaura Auto al arrancar y launchd lo reinicia tras un cierre inesperado.
- Reintentos con backoff para fallos transitorios, sin bloquear permanentemente Inteligente.
- Perfiles e historial resistentes a corrupción, copias de respaldo y límites de tamaño.
- Eliminado el buffer incorrecto de `proc_pid_rusage` y los artefactos del helper antiguo.
- Builds y pruebas trasladados a `/tmp` para impedir errores de firmado causados por iCloud.
- Signposts de rendimiento para medir sondeos y lotes SMC en Instruments.

## 3.0.0

- Daemon root administrado por `SMAppService`, IPC XPC de interfaz cerrada, identidad de cliente por firma/CDHash/Team ID y watchdog de 12 segundos.
- Cadena de Developer ID, Hardened Runtime, notarización, stapling y manifiesto de actualización Ed25519 con SHA-256.
- Curvas editables, reglas por sensor/categoría, perfiles persistentes, alertas, CSV local de 30 días y exportación.
- Deployment target macOS 26, SDK 27, detección M1–M5, diagnóstico y ZIP de soporte.
- Predictive Cooling con validación prequential, RMSE, MAE, sesgo, confianza validada, explicación de decisiones y preferencia silencio↔frío.
- Acciones nativas de Shortcuts para Automático, Inteligente, Silencioso, Equilibrado y Máximo.
