# Cambios

## 3.3.4 — 21 de agosto de 2026

- Aísla por completo `--ui-preview`: ya no carga el aprendizaje personal ni activa el monitoreo de procesos, y usa métricas sintéticas deterministas para capturas y videos reproducibles.
- Completa los rótulos ingleses del panel neuronal, los sensores de demostración y la accesibilidad del selector de vistas.
- Añade cuatro capturas públicas actualizadas y un video H.264 de 14 segundos para GitHub y r/macapps.
- Centra el selector principal en ventanas amplias y conserva una distribución compacta sin solapamientos en anchos reducidos.
- Unifica los márgenes de la barra lateral, los encabezados internos y las tarjetas de resumen sobre una misma cuadrícula visual.
- Reconstruye el mapa físico con pares especulares para ventiladores, memoria/SSD y CPU/GPU alrededor de un eje central exacto.
- Mantiene espacios explícitos para sensores o ventiladores no expuestos, evitando saltos, columnas variables y composiciones ladeadas entre modelos de Mac.
- Centra la batería cuando está sola y equilibra Batería/Ambiente con anchos idénticos cuando ambos componentes están disponibles.
- Añade pruebas geométricas para impedir regresiones en los ejes simétricos y la separación de la fila inferior.

## 3.3.3 — 21 de agosto de 2026

- Corrige una carrera de inicialización que podía reemplazar el aprendizaje existente por un modelo vacío al abrir la app.
- Valida perfiles antes de cargarlos, conserva una generación anterior, pone en cuarentena el archivo dañado y recupera automáticamente desde la copia local.
- Añade pruebas de reinicio y corrupción para garantizar que perfiles, regresión, historial PID y eventos sobrevivan entre aperturas.
- Registra observaciones, predicciones y decisiones aplicadas en una línea de tiempo local visible junto con temperatura y RPM real/objetivo.
- Amplía el historial seleccionable a 1 h, 6 h, 24 h y 7 días, con resumen accesible y conservación de picos.
- Reduce lecturas SMC secundarias y recorridos de procesos en segundo plano, manteniendo refrescos completos periódicos y respuesta inmediata ante presión térmica.
- Explica cuando el modelo no expone un sensor SSD, reorganiza Ajustes por categorías y muestra el estado de respaldo del aprendizaje.
- Corrige fecha y versión del empaquetado, documentación y cadenas nuevas de la interfaz inglesa.

## 3.3.2 — 21 de agosto de 2026

- Muestra en el panel el estado real del aprendizaje local, la app observada, la madurez acumulada y el avance hasta la siguiente observación persistida.
- Divide las cargas continuas en ventanas térmicas reales de cinco minutos para que una app abierta durante horas siga produciendo aprendizaje verificable.
- Consolida observaciones útiles antes del reposo, al salir o al pausar el aprendizaje, sin contar sesiones de menos de 15 segundos.
- Registra correctamente si cada observación ocurrió principalmente con batería y elimina una predicción pendiente cuando se desactiva el motor.
- Hace que “Resetear aprendizaje” reinicie también los pesos de la red neuronal local.

## 3.3.1 — 11 de agosto de 2026

- Incorpora el motor de Inteligencia Artificial On-Device (`NeuralThermalEngine`): Red Neuronal Artificial (Perceptrón Multicapa con activación GELU) entrenada en tiempo real localmente mediante backpropagation analítico y SGD con Momentum.
- Integra el clasificador autónomo de cargas de trabajo (`AutonomousWorkloadClassifier`) con reconocimiento multidimensional automático para Gaming 3D (007 First Light / CrossOver / Metal), compilación intensiva, inferencia local de IA y reposo.
- Añade filtro de histéresis temporal (`WorkloadHysteresisFilter`) para eliminar oscilaciones acústicas de ventiladores (*fan-hunting*) durante pausas y pantallas de carga.
- Incorpora robustez de grado industrial con Gradient Clipping ([-1.5, 1.5]), regularización L2 (Weight Decay), auto-recuperación de pesos corruptos en cuarentena y salvaguarda física inmediata a ≥93°C.
- Añade tarjeta interactiva holográfica de IA en `LearningInsightsView` y diagnósticos explicables en la barra de menús.

## 3.3.0 — 11 de agosto de 2026

- Establece macOS 27 Golden Gate como requisito mínimo real en Swift Package Manager, el bundle y el manifiesto opcional de actualizaciones.
- Actualiza la identidad visible a versión 3.3.0, build 330, e incorpora en Ajustes la fecha de compilación localizada.
- Audita los ocho idiomas seleccionables y documenta su cobertura y fallback sin presentar las traducciones parciales como completas.
- Distingue explícitamente la compatibilidad implementada en código de la validación física pendiente para MacBook Neo y las demás familias Apple Silicon.
- Elimina de los binarios públicos las rutas absolutas del equipo de compilación y detiene el empaquetado si vuelven a aparecer.
- Reescribe README, compatibilidad, instalación, seguridad, privacidad y publicación para eliminar afirmaciones redundantes o no verificables.
- Conserva las mejoras térmicas de 3.2.2: punto más caliente, historial con picos, sensores opcionales, transición segura de energía y detección de procesos hijo de CrossOver/Wine.

## 3.2.2 — 11 de agosto de 2026

- Mantiene visibles los procesos hijo de CrossOver, Wineloader, Wine, Whisky y Porting Kit aunque el proceso raíz tenga poca carga.
- Inicializa correctamente el estado de batería al abrir la app y conserva un muestreo térmico de mayor resolución durante cambios de alimentación, control activo y presión térmica.
- Guarda el aprendizaje PID pendiente antes del reposo y al cerrar, con persistencia inmediata para cambios explícitos del usuario.
- Distingue en los diagnósticos el fallo inicial del traspaso de corriente de una recuperación automática posterior exitosa.
- Protege todos los archivos y el ZIP de soporte con permisos privados, y migra mediante Service Management el registro del helper antiguo cuando todavía está presente.
- Reduce sondeos y publicaciones innecesarias en segundo plano sin relajar el watchdog del control privilegiado.
- Usa el sensor más caliente para el control, aprendizaje y pronóstico; acelera la refrigeración desde 88 °C y, desde 95 °C, elimina la espera de rampa y protege también un objetivo manual demasiado bajo.
- Recupera 24 horas del historial persistente, conserva picos breves al reducir la gráfica y aprende un nivel preventivo a partir del percentil térmico histórico.
- Oculta SSD, memoria unificada y batería cuando el modelo no expone un sensor real, sin alterar la distribución principal del diagrama térmico.
- Corrige términos visibles en español, reduce invalidaciones repetidas de SwiftUI y migra también el registro antiguo `com.diegoverdezoto` del helper.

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
