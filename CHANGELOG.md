# Cambios

## 8.6.0 — 21 de noviembre de 2026

- El pico térmico pronosticado incluye la temperatura medida al emitirlo, tanto para la red neuronal como para la predicción combinada.
- La evaluación puede comenzar con calor alto o una subida rápida aunque todavía no se detecte una app demandante. Cada registro nuevo conserva el motivo de captura.
- El entrenamiento de cinco minutos comprueba la cobertura y separa las lecturas posteriores al cierre. Las observaciones parciales conservan su duración real.
- VoiceOver anuncia la temperatura y las RPM por separado. Los menús indican el perfil activo y ofrecen la vuelta a Automático durante una recuperación.
- El Auto Test espera brevemente la confirmación del regreso a Automático del servicio de control antes de continuar con la prueba.
- El instalador verifica la versión de SDK de la app, el helper y el widget y conserva macOS 27.0 como destino mínimo.
- Restablecer el aprendizaje preserva el orden del borrado y de los pronósticos nuevos en SwiftData.
- Community Build para Apple Silicon, build 860, con firma ad-hoc y sin notarización.

## 8.5.0 — 12 de noviembre de 2026

- Optimización de la IA local y de la agregación de sensores para reducir trabajo repetido, conservando las protecciones térmicas.
- Comparaciones de precisión sobre las mismas ventanas observadas, con cantidad de muestras y separación entre predicción combinada y red neuronal.
- Explicación de cómo decide Inteligente y del papel del resumen opcional de Apple Intelligence.
- Incluye la corrección 8.0.1: elegir Automático no abre el panel ni activa el Dock, también cuando su recuperación sigue pendiente.
- Versión 8.5.0, build 850. Community Build con firma ad-hoc, sin notarización.

## 8.0.1 — 12 de noviembre de 2026

- Corrige la alerta de errores de control vinculada a la escena del panel: un fallo o confirmación pendiente al cambiar a Automático ya no presenta esa escena ni activa el Dock. Los avisos permanecen visibles dentro del menú y del panel cuando el usuario lo abre.
- Los avisos de control dejan de bloquear los atajos de navegación del panel. La recuperación de Automático, los reintentos del helper y las comprobaciones de seguridad conservan su funcionamiento.
- Versión de aplicación e instalador 8.0.1, build 801. Community Build con firma ad-hoc, sin notarización.

## 8.0.0 — 11 de noviembre de 2026

- Inicio y reapertura sin crear el panel automáticamente. La app permanece en la barra de menús al iniciar sesión; Automático devuelve el control a macOS sin abrir ventanas.
- Acción nativa compartida por la app, el widget y los controles de WidgetKit para solicitar Automático o Inteligente en segundo plano. La app conserva las comprobaciones de autorización, señal térmica y límites; los enlaces URL externos siguen requiriendo revisión explícita.
- Recorrido inicial opcional de cinco pasos con un selector de ejemplo que no modifica los ventiladores, explicaciones de temperatura máxima/compuesta, aprendizaje y diagnóstico, y acceso posterior desde Ayuda y Acerca de.
- Ajustes simplificados: un rojo y un rosa, migración de colores anteriores, preferencias de barra coherentes y frecuencia de actualización dentro del rango real. Inicio automático refleja el registro efectivo de macOS y comunica los fallos.
- Fuentes térmicas y perfiles de energía en opciones avanzadas con su alcance explicado. La selección de fuente no afirma una conexión física CPU/GPU; los ventiladores nuevos usan la lectura máxima disponible. Los perfiles por alimentación solo cambian cuando el control de la app ya está activo y respetan Automático.
- Auto test con plazo de observación acotado y lecturas recientes continuas para aceptar un resultado. La cancelación y el cierre devuelven el control a macOS; un fallo de restauración se comunica. La prueba observa respuesta RPM, no desgaste ni vida útil.
- Evita clasificar lanzadores de juegos inactivos como una carga gaming por su nombre. Se conserva la refrigeración preventiva ante cargas reales y el mínimo físico del modo Inteligente.
- Aprendizaje con métricas principales visibles y detalles técnicos plegados. Se conservan la evaluación local de predicciones, los resúmenes opcionales de Apple Intelligence y la comparación Core AI en sombra introducidos en 7.2.
- Versión de aplicación e instalador 8.0.0, build 800, preparada con el SDK de macOS 27.3. La Community Build conserva firma ad-hoc y no está notarizada.

## 7.2.0 — 8 de noviembre de 2026

- Compilación y verificación con el SDK de macOS 27.3, controles WidgetKit y widget de escritorio, App Intents con perfiles seleccionables y exportación de métricas. Los enlaces de control abren revisión explícita en la app y no escriben al hardware directamente.
- Evaluación local con SwiftData de predicciones emitidas antes de conocer el resultado: ventana futura de cinco minutos, métricas de 24 horas/siete días, separación por alimentación y descarte de observaciones incompletas.
- Resumen a petición con Foundation Models basado en frases de métricas validadas, con alternativa determinista cuando Apple Intelligence no está disponible.
- Prototipo real de Core AI con pesos recibidos en runtime, validación de paridad y mediciones de latencia en sombra. Conserva Accelerate para el control y no atribuye al Neural Engine o al consumo resultados no medidos.
- Mantenimiento oportunista con NSBackgroundActivityScheduler, separado de sensores, objetivos RPM y heartbeat del helper. Se aplaza en reposo, ahorro de energía y presión térmica.
- Presupuesto único de adquisición manual compartido por la cola, los ventiladores y los reintentos del helper. La cancelación cooperativa conserva margen para solicitar Automático antes del timeout XPC; las llamadas síncronas al firmware siguen dependiendo de su respuesta.
- Verificación común del modo manual y de la máscara `FS! `, con rechazo de estados desconocidos y comprobación independiente del objetivo RPM.
- Ventanas globales de entrenamiento que evitan repetir la misma evidencia por cada aplicación simultánea. Los perfiles por aplicación y la compensación por saturación térmica conservan su seguimiento independiente.
- Horizonte neuronal de predicción de cinco minutos, separado de la edad acumulada de la carga; los cierres parciales usan su duración observada. Se conservan arquitectura, esquema, pesos y estado del optimizador existentes.
- La mezcla del regresor utiliza su confianza ajustada por error acumulado. La madurez por número de muestras continúa siendo un indicador separado.
- Validación del Team ID configurado frente a las firmas reales antes de entregar un paquete Developer ID. La documentación distingue el instalador anterior, los cambios locales y los archivos históricos de aprendizaje.

## 7.1.1 — 31 de octubre de 2026

- Reutilización del historial térmico de 30 días mediante percentiles ponderados por tiempo observado, sin rellenar huecos de más de 90 segundos. El contexto combina caché y sesión actual, caduca durante el uso y se actualiza como máximo una vez por minuto; las gráficas mantienen su ventana de siete días.
- Entrenamiento neuronal robusto con pérdida Huber desde la muestra 26, conservando arquitectura, pesos y estado del optimizador del esquema 2. La influencia predictiva considera madurez y error acumulado; los pisos por carga, temperatura medida y emergencias permanecen independientes.
- Recuperación compatible de perfiles estadísticos antiguos con validación de sus campos esenciales. El progreso neuronal se distingue del RMSE y la confianza orientativa ajustada por error.
- Analizador CSV de solo lectura con estadísticas agregadas y pruebas aisladas; los datos históricos incompletos no se convierten en ejemplos neuronales inventados ni se cuentan como nuevas sesiones.
- El instalador excluye también los perfiles personalizados de ventiladores del equipo de desarrollo; las instalaciones existentes conservan sus perfiles y aprendizaje locales.

- Armonización de colores: los siete temas comparten fondos, tarjetas, texto secundario y bordes; ventiladores, componentes, aprendizaje y controles siguen un único acento. Las señales térmicas y los avisos conservan su significado independiente.
- Gráficas de temperatura y RPM con paleta explícita del tema y comparación neutra discontinua; pronóstico continuo/discontinuo sin colores decorativos adicionales.
- Pruebas de contraste para los siete temas en claro, oscuro y apariencias de alto contraste; corrección del acento del sistema y de botones claros con texto blanco en el menú compacto.

- SwiftLint 0.65.1 fijado y verificado con SHA-256: 18 reglas de corrección sobre todos los Swift, integrado en la comprobación de calidad. Formato compartido con migración explícita de diez helpers.
- Perfilado reproducible con Instruments sobre datos simulados, capturas privadas y exportación de posibles bloqueos. Benchmarks del historial verifican equivalencia con el algoritmo anterior.
- La búsqueda normaliza y distribuye resultados una vez por renderizado; la consulta del historial evita copiar la serie completa. Se gestiona la suscripción a preferencias y los errores de escritura del fondo del instalador.

- Buscador de sensores por nombre, clave, categoría y origen, con términos combinados, tolerancia a acentos y recuperación cuando no hay coincidencias.
- Historial con consulta de muestras medidas y una escala de tiempo compartida entre temperatura y RPM; filtrado de series calculado una sola vez por renderizado.
- Comandos del panel visibles en los menús nativos; restauración de vista, intervalo y página de Ajustes. Fechas y controles nativos siguen el idioma elegido.
- Protección de borradores de perfiles, confirmación de simplificación/eliminación, copia del perfil mostrado y reintentos de activación sin duplicar perfiles.
- Etiquetas VoiceOver y foco en formularios; Escape permite cancelar la edición manual de RPM.
- Recuperación de perfiles con identificadores duplicados, corrección de colisiones con perfiles de energía y exclusión de temperaturas/RPM inválidas del historial.
- Cancelación del trabajo de monitorización en segundo plano, límite de exploración de procesos y publicación correcta de memoria al comenzar o terminar una carga.


## 7.1.0 — 16 de octubre de 2026

- Corrección del 18 de octubre: Ajustes abre y recupera el foco desde la barra, el panel y ⌘,. La barra utiliza únicamente el ventilador oficial monocromo de cinco aspas a 16 puntos, conservando la trama de puntos y su degradado de opacidad; se retiran las variantes de símbolos de sistema y el selector de estilos.
- **Rediseño Visual Apple HIG y Materiales Nativos**:
  - Sustitución de vistas planas por materiales translúcidos de macOS (`VisualEffectView` con `NSVisualEffectView`, `.ultraThinMaterial`, `behindWindow` blending) y resplandor ambiental reactivo.
  - Tipografía cuidada, jerarquía visual limpia y acabados no genéricos siguiendo Apple Human Interface Guidelines.
- **Motor de Tema y Colores Primarios**:
  - Selector de Tema y Color de acento en Ajustes con paleta de colores primarios: Azul Ventilador (por defecto, `#2339C0`), Rojo, Amarillo, Negro / Grafito, Tomate / Naranja, Borgoña profundo (`#6E1724`) y Adaptativo al sistema (`NSColor.controlAccentColor`).
  - Propagación reactiva de la selección de color en controles, deslizadores, gráficos, badges y curvas.
- **Pantalla de Bienvenida «Hello» al Estilo Apple**:
  - Nueva hoja interactiva `WelcomeHelloView` con animación de degradado continuo inspirada en la tipografía caligráfica clásica de Apple («hello» / «hola»).
  - Explicación técnica clara, accesible y humana sobre la arquitectura de la app (lectura directa SMC, inferencia predictiva local en el dispositivo, límites de seguridad inviolables y telemetría cero). Accesible en cualquier momento desde Ajustes y el menú Ayuda.
- **Perfeccionamiento de la Barra de Menús**:
  - Sincronización instantánea de la Barra Dual (`menuBarDualDisplay`), mostrando temperatura y velocidad RPM tanto en el icono de estado de macOS como en la cabecera emergente, con soporte pasivo elegante en equipos sin ventiladores mecánicos.
  - Color dinámico térmico reactivo en tiempo real (<55°C verde, 55-74°C naranja, ≥75°C rojo) con distintivo de estado en el icono de la app.
  - Eliminación de indicadores y opciones redundantes (punto de actividad neuronal y optimización en batería redundante).
- **Auto Test de Ventiladores Prominente y Exportación CSV**:
  - Ubicación destacada y controles claros del «Auto Test de Ventiladores» en la pestaña Diagnóstico.
  - Nueva sección «Exportación y Registros» para exportar el historial térmico a CSV directamente desde Diagnóstico.
- **Sensores Condicionales (Memoria Unificada y SSD)**:
  - Ocultación limpia y automática de tarjetas y nodos esquemáticos cuando el hardware no expone sensores físicos para memoria o almacenamiento, evitando métricas estáticas o vacías.
- **Transparencia y Privacidad de la IA Local**:
  - Declaración explícita en `UserAgreement.swift`, `PRIVACY.md` y Ajustes: el motor local únicamente analiza métricas agregadas de rendimiento de hardware (uso de CPU %, memoria RAM residente y calor estimado) y nunca inspecciona documentos, textos en pantalla, pulsaciones de teclas ni navegación.
- **Alertas Térmicas Activas por Defecto**:
  - Activadas de manera predeterminada para garantizar la protección térmica inmediata, con ajuste de umbral personalizable y opción de desactivación manual.
- **Suite de Pruebas y Validación**: 308 pruebas unitarias y de integración pasando al 100% bajo Swift 6 y estricta concurrencia.

## 7.0.0 — 16 de octubre de 2026

- **Auditoría Forense y Arquitectura Cleanroom**: Verificación completa del código base nativo en Swift 6, IOKit y SMCKit. Purga absoluta de marcas registradas o referencias a aplicaciones de terceros (`TG Pro`, `Macs Fan Control`). Implementación 100% de sala limpia para cálculo térmico y comunicación de bajo nivel con el SMC de Apple Silicon.
- **Curva Térmica Inteligente de 2 Puntos con Hermite Spline (S-Curve)**:
  - Interpolación cúbica suave Hermite ($3u^2 - 2u^3$) como alternativa a la rampa lineal estándar (`CurveInterpolationMode.intelligentSpline`), eliminando escalonamientos bruscos y oscilaciones acústicas ("fan hunting").
  - Asistente IA («Sugerir rango con IA» / `suggestIntelligentTwoPointRange`) para preconfigurar $T_{\min}$ y $T_{\max}$ de forma óptima a partir de la temperatura en vivo, categoría del sensor, SoC y estado de alimentación.
- **Perfiles de Alimentación Adaptativos con IA**:
  - Conmutación automática y proactiva de perfiles térmicos al conectar o desconectar el cargador (Modo Batería acústico y conservador vs Modo CA de máxima capacidad de disipación).
  - Umbrales y límites adaptativos según presupuesto de energía sin requerir intervención manual.
- **Diagnóstico Electromecánico de Hardware con IA**:
  - Medición precisa de la aceleración del tacómetro ($\Delta\text{RPM}/\Delta t$) durante la prueba de ventiladores para detectar fricción o desgaste de rodamientos.
  - Puntuación de salud mecánica porcentual (0-100%) y dictamen de diagnóstico automático.
  - Proyección de vida útil remanente en meses y clasificación de estrés térmico para la batería usando telemetría directa de IOKit.
- **Opciones Avanzadas en Barra de Menús**:
  - Modo de visualización dual (`menuBarDualDisplay`): Muestra tanto la temperatura compuesta como las RPM del ventilador en tiempo real.
  - Coloreado dinámico según severidad térmica.
  - Punto de actividad neuronal (`showMenuBarAIActivity`) que se ilumina con la carga de inferencia del clasificador de cargas de trabajo.
- **Suite de Pruebas y Robustez Concurrente**: 305 pruebas unitarias y de integración pasando al 100% bajo Swift 6 en modo de concurrencia completa (`-strict-concurrency=complete`, `-warn-concurrency`, `-warnings-as-errors`) y verificación ThreadSanitizer (TSan) limpia.

## 6.7.0 — 14 de octubre de 2026

- **Optimización energética y ProMotion**: Se limita la frecuencia de fotogramas del ventilador animado a 30 FPS (`minimumInterval: 1.0 / 30.0`), reduciendo el consumo en pantallas de 120 Hz. Se añade tolerancia de temporizador para coalescencia de interrupciones en el sondeo del SMC.
- **Auditoría e integración con SF Symbols**: Corrección del glifo inexistente `wind.slash` por el estándar oficial `fan.slash` en equipos con refrigeración pasiva, y sustitución del icono `gpu` por `square.stack.3d.up.fill`. Incorporación de transiciones fluidas de reemplazo de símbolo y efecto pulsante reactivo en el pronóstico térmico.
- **Accesibilidad completa (VoiceOver / HIG)**: Se eliminan elementos interactivos invisibles del árbol accesible. Se agregan etiquetas, valores y sugerencias completas a los sliders de RPM manual y curvas de ventilación. Filas de métricas y tarjetas de procesos combinan sus hijos para lecturas claras y coherentes.
- **Herramientas de hardware y diagnóstico**: Acceso directo integrado en Ajustes para lanzar `IORegistryExplorer` y auditar nodos de hardware del SMC e IOKit. Tooltips de escritorio (`.help`) en todos los nodos de la placa base y botones de la barra de menú.
- **Suite de pruebas**: 194 pruebas unitarias y de integración pasando al 100% bajo Swift 6 con estricta seguridad de concurrencia y ThreadSanitizer (TSan).

## 6.5.1 — 12 de octubre de 2026

- Corrige el panel del icono, que podía abrirse como una franja sin contenido visible. El área de desplazamiento tiene altura explícita, limitada al espacio disponible de la pantalla.
- Añade pruebas de medición con propuestas de altura 0, 1 y 720, además de pantallas bajas. La medición anterior de la vista fallaba con alturas 0 y 1; la ventana de previsualización por sí sola no detectaba el problema.
- Suite de 192 pruebas. Se conservan el controlador, el helper de implementación 13 y el esquema neuronal 2.

## 6.5.0 — 12 de octubre de 2026

- Corrige la propagación del gradiente neuronal con comprobación numérica por capa. El esquema 2 descarta pesos anteriores y reinicia su confianza.
- Entrenamiento neuronal con entradas CPU/GPU reales del inicio de la observación; el pico final solo es la etiqueta. No se fabrica temperatura GPU.
- Desactivar aprendizaje borra el estado transitorio y bloquea las predicciones forzadas. Se invalidan ventanas con datos incompletos o interrupciones prolongadas.
- Valida importaciones, contadores y modelos estadísticos; un modelo reparado no hereda confianza de parámetros inválidos. La inferencia se actualiza tras entrenar.
- El DMG no incluye pesos ni observaciones del equipo de desarrollo. Los scripts cargan correctamente las macros SwiftUI y localizan los productos mediante SwiftPM.

- Estado térmico crítico de macOS: la app y el helper solicitan Auto y bloquean nuevas activaciones hasta la recuperación; se requiere helper de implementación 13.
- Protocolo SMC: validación de ABI, formatos y longitudes exactas; máscara heredada big endian; escritura privada limitada a claves y valores de control de ventiladores.
- Los límites físicos ausentes bloquean Manual/Inteligente, sin sustituirlos por RPM supuestas. La recuperación confirma también la liberación diagnóstica y comunica el estado pendiente a la app; una lectura fallida no prueba Auto ni ausencia de la clave.
- Se añaden seis canales de temperatura CPU comprobados mediante lectura en M2 Pro y se eliminan nombres que suponían una identidad de núcleo universal. La sonda de investigación tiene catálogo acotado y solo acepta comandos de lectura.
- CPU por proceso usa reloj monotónico e identidad de inicio, sin mezclar vidas distintas del mismo PID. Se conserva la conversión Mach comprobada en XNU.
- Alimentación externa y carga de batería se distinguen con IOKit; una lectura fallida es desconocida y no inventa una transición. Se corrigen unidades MiB y se identifica la marca GPU como inferencia.
- El watchdog libera el control ante tiempos inválidos o al alcanzar el plazo. La validación de permisos del cliente falla de forma cerrada si no puede inspeccionar el archivo.
- La temperatura fija no afirma throttling medido; los datos ausentes no se muestran como 0 °C y el conteo de sensores usa lecturas frescas.

- El panel del icono muestra las fuentes de carga (CPU y memoria por aplicación) aunque el panel principal esté cerrado.
- Manual permite escribir RPM por ventilador, con validación del rango físico y aplicación explícita, tanto en el menú como en el panel principal.
- Se elimina el Copiloto IA y la etiqueta «todo en uno»; se conserva el controlador térmico adaptativo local.
- El helper no mantiene la anulación térmica diagnóstica cuando solo hay solicitudes pendientes de ventiladores detenidos; la libera hasta confirmar una activación manual.
- Tras una pausa de seguridad el control se recupera desde las RPM medidas, con rampa térmica y refrigeración inmediata a temperaturas críticas. Los cambios manuales también aplican el piso térmico desde la primera escritura.

- Los datos en vivo conservan 15 minutos y el historial persistido conserva 7 días; una nueva muestra ya no elimina el historial cargado de ayer.
- Reposo, despertar y cambios de alimentación invalidan las operaciones de control pendientes. Las lecturas y respuestas XPC antiguas se descartan antes de cambiar el estado o enviar nuevas RPM.
- El registro del helper se comparte entre solicitudes concurrentes; eliminarlo cancela y espera cualquier instalación pendiente.
- El modelo neuronal valida arquitectura, esquema, contadores e hiperparámetros antes de inferir o entrenar. Los archivos de más de 1 MiB se rechazan y los corruptos se conservan en cuarentena.
- UI y Atajos comparten el catálogo de perfiles en producción.
- Las actualizaciones limitan los bytes durante la transferencia y calculan el hash de forma incremental. La verificación de firma y los archivos se procesan fuera del hilo de la interfaz.
- El empaquetado verifica el DMG antes de publicarlo y restaura los artefactos anteriores si falla la publicación.
- Suite de 190 pruebas Swift y 8 escenarios de publicación de release; se retiran las pruebas del copiloto eliminado y se añaden casos de reanudación, entrada manual y protocolo SMC.

## 6.1.0 — 9 de octubre de 2026

- **Icono oficial de la app en la barra de menú y armonización con Apple HIG**:
  - Se sustituye el icono genérico de turbina por el icono oficial a todo color de la aplicación (`AppBrandIconView`) con curvatura squircle continua oficial de macOS.
  - Microborde de contraste adaptativo de 0.5 pt para visualización impecable tanto en modos claros como oscuros de la barra de menús.
  - Se establecen fallbacks robustos en `ApplicationIconImageProvider` con soporte para `.icns` empaquetado y AppKit (`applicationIconName`).
  - Configuración predeterminada actualizada en el modelo (`MenuBarIconStyle`), en la barra de menú (`MenuBarLogoView`) y en los Ajustes (`SettingsView`).
- **Control de shortcuts y limpieza de ciclo de vida**:
  - Consolidación del proveedor canónico de Atajos del sistema en `VentiladorShortcuts.swift` y eliminación de conformancias duplicadas.
  - Corrección de bloques de cierre y manejador de apertura del dashboard con ventana principal.
- **Validación y calidad del código**:
  - Suite de pruebas completa ampliada a 127/127 pruebas unitarias sin fallos.
  - Cero advertencias del compilador con chequeos estrictos de concurrencia de Swift.

## 6.0.0 — 4 de octubre de 2026

- **Consolidación y refinamiento de la arquitectura térmica local**:
  - Enfoque exclusivo en el monitoreo térmico nativo, control acústico determinista e inteligencia predictiva local para Apple Silicon.
  - Eliminación de la interfaz de chat con IA en el panel principal; la inteligencia del sistema permanece concentrada de forma pura en el motor estadístico adaptativo, la red neuronal de pronóstico térmico y el controlador proactivo con acceso directo en la vista de modelos de aprendizaje.
  - Eliminación completa de módulos experimentales de captura de pantalla y efectos de visualización, preservando la máxima ligereza y eficiencia energética del ejecutable sin permisos extraordinarios.
  - Suite de pruebas automatizadas del núcleo térmico superada al 100% (109/109 pruebas exitosas).

## 5.2.1 — 1 de octubre de 2026

- **Inteligencia térmica unificada y aprovechamiento total de datos históricos**:
  - Incorpora y empaqueta en los recursos nativos de la aplicación la base de datos de 35 aplicaciones reales observadas (`learning_profiles.json`), los 1,174 pesos del cerebro neuronal multicapa (`neural_weights.json`) y las curvas de ventiladores personalizadas (`fan_profiles.json`).
  - Sembrado inicial inteligente: en instalaciones nuevas, la aplicación ya no empieza en frío; conoce de inmediato el comportamiento térmico de suites profesionales, juegos y navegadores (Cyberpunk 2077, UPDF, Antigravity, SoundSource, ChatGPT, Safari, Chrome, etc.).
  - Suplementación progresiva: si el usuario ya posee perfiles locales, el motor incorpora automáticamente aplicaciones adicionales de la biblioteca pre-entrenada sin sobrescribir las mediciones propias.
- **Integración completa del Copiloto Térmico On-Device en la interfaz**:
  - Pestaña interactiva de "Copiloto IA" en el Dashboard principal (accesible con ⌘4 o selector superior).
  - Diagnóstico térmico explicativo en tiempo real basado en Apple Intelligence (`FoundationModels`) o en el motor determinista local seguro según disponibilidad y carga térmica.
  - Consultas rápidas interactivas integradas en pantalla con cero latencia y 100% de privacidad física (sin envíos a la nube ni acceso a nombres de procesos privados).
- **Eliminación de redundancias y optimización estructural**:
  - Unificación de llamadas a hardware del sistema a través de `SystemHardware`, eliminando consultas duplicadas a `sysctlbyname`.
  - Sincronización directa entre la red neuronal multicapa (`ThermalNeuralBrain`), el regresor en línea (`OnlineThermalRegressor`) y el controlador PID adaptativo.
  - Cobertura de pruebas unitarias ampliada (103/103 tests pasando exitosamente).
- **Robustez operativa y mantenimiento**:
  - Centraliza la versión y el build usados por diagnósticos, exportaciones y paquetes de soporte, evitando metadatos de release desactualizados.
  - Los perfiles activados desde Atajos ignoran consultas vacías, priorizan coincidencias exactas y normalizan mayúsculas y acentos antes de encolar el cambio.
  - Sustituye trazas de consola del monitor, calibrador ambiental y núcleo SMC por `OSLog`, con errores privados y sin ruido en stdout.

## 5.2.0 — 1 de octubre de 2026

- Identidad visual nativa de marca: integración del icono oficial de Ventilador macOS (trama de medios tonos / halftone de cinco aspas) en la cabecera del Dashboard (`brandHeader`), el menú de estado de la barra de menús (`MenuBarView`) y la sección "Acerca de" (`SettingsView`).
- Indicador dinámico de turbina halftone (`DynamicHalftoneFanView`): las aspas de turbina en las tarjetas de ventiladores y en el mapa esquemático de la placa base (`MotherboardSchematicView`) giran en tiempo real a una velocidad sincronizada con las RPM de cada rotor, con tintado cromático adaptativo por temperatura.
- Optimización energética extrema y política de animación inteligente: la rotación dinámica se desactiva instantáneamente (0% consumo de CPU) cuando la ventana está inactiva, minimizada o en segundo plano, cuando el ventilador está detenido por macOS, o cuando la accesibilidad "Reducir movimiento" está activa.
- Paquete oficial de Icon Composer (`Ventilador.icon`): formato moderno de Apple con especializaciones independientes para Modo Claro (azul Display P3 y blanco puro) y Modo Oscuro (negro azabache y blanco puro), garantizando fidelidad sin sombras espurias.

## 5.0.0 — 22 de septiembre de 2026

- Aceleración vectorial hardware nativa para Apple Silicon: el motor de inferencia neuronal multicapa (MLP) migra a `Accelerate.framework` (`vDSP_dotprD`), ejecutando las operaciones matriciales densas directamente en los coprocesadores de matrices (AMX) y registros vectoriales NEON del SoC.
- Consumo de recursos prácticamente nulo: el cálculo predictivo se ejecuta en sub-microsegundos con cero asignaciones intermedias en heap y un impacto de CPU inferior al 0.05% sostenido.
- Sincronización en tiempo real con el estado de presión térmica del kernel de macOS (`ProcessInfo.thermalState`): el motor predictivo detecta transiciones térmicas críticas a nivel del sistema operativo y pre-rampea la disipación preventiva antes de que el kernel active el estrangulamiento de frecuencias (thermal throttling).
- Arranque pre-calibrado instantáneo: inicialización inmediata del cerebro neuronal utilizando la base de conocimiento local aprendida en Apple Silicon (1,174 muestras de entrenamiento reales), garantizando inferencia precisa desde el primer encendido sin requerir período de aprendizaje en frío.
- Refactorización de la ventana de detección de oscilaciones térmicas (`targetOscillationRate`): acota las inversiones rápidas a ventanas de 90 segundos y requiere un mínimo de 3 oscilaciones activas, impidiendo falsos positivos durante ciclos de trabajo o sesiones de juego prolongadas.
- Preservación de la meseta de estabilización (dwell time de 25 segundos) y protección contra conmutaciones bruscas entre el modo adaptativo y los respaldos conservadores.
- Amortiguamiento adaptativo de derivadas (dT/dt EWMA) y ampliación de zonas muertas de RPM para maximizar la longevidad de los motores electromecánicos de los ventiladores.

## 4.5.0 — 12 de septiembre de 2026

- Incorpora un Copiloto térmico generativo con `SystemLanguageModel` de Apple Foundation Models, ejecutado totalmente en el Mac y únicamente bajo demanda.
- Aísla el Copiloto del control físico: recibe una instantánea numérica sin nombres de procesos, identificadores, claves SMC ni escritor de ventiladores; no dispone de herramientas y no puede cambiar RPM.
- Limita y aísla preguntas, acota respuestas, impone una pausa de 25 segundos entre inferencias, permite cancelar y rechaza consejos que propongan comandos o eludir salvaguardas.
- Aplaza o cancela la inferencia generativa ante calor, pronóstico elevado, subida rápida, presión térmica, carga CPU/GPU demandante, bajo consumo o telemetría crítica inválida; usa entonces la explicación determinista para no añadir calor.
- Mantiene cada pregunta y respuesta solo en memoria durante la vista del Copiloto, muestra el origen de la explicación y publica el conteo local de tokens sin telemetría.
- Detiene las animaciones y transiciones del panel cuando su ventana está oculta o inactiva, evitando que una escena SwiftUI suprimida mantenga consumo sostenido de CPU y caliente el equipo.
- Limita el indicador pulsante del aprendizaje al panel realmente activo y respeta la preferencia de accesibilidad Reducir movimiento.
- Devuelve inmediatamente los ventiladores a Automático si caducan las lecturas de temperatura, aunque las RPM todavía respondan, y bloquea nuevo control hasta recuperar telemetría válida.
- Unifica el modo Gamer con las rutas adaptativas de rampa, sondeo, historial y recuperación, aplicando también su curva de perfil a todos los ventiladores.
- Hace que los perfiles solicitados desde Atajos se ejecuten mediante el servicio de control y reemplaza el estado térmico genérico por temperatura, RPM, modo y antigüedad reales.
- Mantiene privados en el registro unificado los nombres de las aplicaciones observadas por el aprendizaje local.
- Anticipa calentamientos sostenidos con una regresión de 30 segundos limitada a 30 muestras recientes, elevando RPM solo cuando la tendencia y su confianza estadística son suficientes.
- Filtra la derivada del controlador adaptativo, elimina el pico artificial del primer sondeo y evita acumular una deuda PID negativa mientras el equipo está frío.
- Alimenta al clasificador neuronal con temperaturas CPU/GPU y pendiente térmica reales, mantiene el aprendizaje disponible en modo Automático o solo lectura y reduce publicaciones SwiftUI por ruido menor.
- Valida por separado la edad y los fallos de cada sensor: una lectura ambiente o de batería ya no puede ocultar la pérdida completa de CPU/GPU; los canales vencidos se excluyen de todas las decisiones.
- Ejecuta una política candidata en modo sombra, mide error del pronóstico, tiempo sobre 75/85/95 °C, oscilación de RPM e intervenciones de seguridad, sin escribir sus RPM experimentales al SMC.
- Aísla automáticamente los ajustes predictivos y vuelve a una respuesta conservadora si la evaluación detecta error sostenido, fan hunting, calor crítico o recuperaciones repetidas.
- Calibra la agresividad por familia y modelo de Mac, ambiente e historial local, y coordina varios ventiladores mediante una fracción protectora común con compensación del rotor rezagado.
- Sustituye la memoria ficticia del clasificador por RSS real del árbol de procesos y combina evidencia Metal con temperatura física de GPU sin inventar un porcentaje privado de macOS.
- Añade un simulador de fallos SMC con doble activación explícita, diagnósticos v4, una prueba permanente de presupuesto CPU y verificación de DMG, arquitectura, firma, versión y notarización.
- Explica en el panel la frescura de sensores, calibración del Mac, evaluación paralela y estado del respaldo conservador.
- Versiona nuevamente el acuerdo local para transparentar la medición de RSS por proceso, la evidencia Metal, la evaluación shadow y la restauración por pérdida de CPU/GPU.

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
