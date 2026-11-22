<p align="center">
  <img src="icon.png" width="170" alt="Icono de Ventilador macOS">
</p>

<h1 align="center">Ventilador macOS</h1>

<p align="center">
  Monitoreo térmico y control inteligente de ventiladores para Apple Silicon.
</p>

<p align="center">
  <strong>Versión 8.6.0 · build 860 · macOS 27 Golden Gate · Apple Silicon arm64</strong>
</p>

<p align="center">
  <a href="https://github.com/DIEGOV956/VentiladorMacOS/releases/latest"><img alt="Última versión" src="https://img.shields.io/github/v/release/DIEGOV956/VentiladorMacOS?display_name=tag&sort=semver"></a>
  <img alt="macOS 27 Golden Gate" src="https://img.shields.io/badge/macOS%2027-Golden%20Gate-black?logo=apple">
  <img alt="Apple Silicon arm64" src="https://img.shields.io/badge/Apple%20Silicon-arm64-0A84FF">
  <img alt="Apple Swift 6.4" src="https://img.shields.io/badge/Apple%20Swift-6.4-F05138?logo=swift">
  <img alt="Procesamiento local" src="https://img.shields.io/badge/Privacidad-Procesamiento%20local-34C759">
  <a href="LICENSE"><img alt="Licencia MIT" src="https://img.shields.io/badge/licencia-MIT-green"></a>
</p>

Creada por **Diego Verdezoto**, del **Team STAT**. Las mejoras de esta versión se describen en [CHANGELOG.md](CHANGELOG.md).

La versión 8.6.0 mejora el pronóstico térmico, el registro de subidas rápidas y la accesibilidad en la barra de menús. Los avisos de control se muestran dentro del menú y del panel.

Ventilador macOS es una utilidad nativa de barra de menús con un motor de Inteligencia térmica local (Red Neuronal MLP + Clasificador Autónomo de Cargas). Todo se procesa en el Mac. Puede funcionar únicamente como monitor o, con autorización explícita, controlar cada ventilador dentro de los límites físicos informados por el SMC. Su prioridad es conservar la capacidad de volver a **Automático**, el modo administrado por macOS.

## Empezar

1. Descarga el DMG y `SHA256SUMS.txt` de la misma publicación. [Descargar Ventilador macOS 8.6.0](https://github.com/DIEGOV956/VentiladorMacOS/releases/tag/v8.6.0)
2. Instala y abre la app. Desde el icono en la barra de menús puedes abrir el panel y seguir el recorrido de bienvenida. [Guía de instalación](INSTALL.md)
3. Explora **Sensores**, **Historial** y **Mapa físico** en Automático. Para usar Inteligente o Manual, autoriza el control en **Ajustes → Control**. [Guía de funciones](FUNCIONES.md)

## Capturas

### Ventilador macOS 8.6.0

Las 25 capturas de la sesión muestran el panel, los ajustes y el recorrido de bienvenida en Apple Silicon. Abre los grupos para verlas en detalle. [Ver la publicación 8.6.0](https://github.com/DIEGOV956/VentiladorMacOS/releases/tag/v8.6.0).

[![Panel de sensores de Ventilador macOS 8.6.0](Assets/Screenshots/v8.6.0-01-panel-sensores.png)](Assets/Screenshots/v8.6.0-01-panel-sensores.png)

| Historial térmico y RPM | Mapa térmico |
|---|---|
| [![Historial de temperaturas y RPM](Assets/Screenshots/v8.6.0-02-historial-temperaturas.png)](Assets/Screenshots/v8.6.0-02-historial-temperaturas.png) | [![Mapa térmico con lecturas de sensores y ventiladores](Assets/Screenshots/v8.6.0-04-mapa-termico.png)](Assets/Screenshots/v8.6.0-04-mapa-termico.png) |

| Aprendizaje local | Modo manual |
|---|---|
| [![Evaluación de las predicciones del motor inteligente local](Assets/Screenshots/v8.6.0-17-evaluacion-predicciones.png)](Assets/Screenshots/v8.6.0-17-evaluacion-predicciones.png) | [![Panel con control manual de ambos ventiladores](Assets/Screenshots/v8.6.0-18-modo-manual.png)](Assets/Screenshots/v8.6.0-18-modo-manual.png) |

<details>
<summary>Recorrido de bienvenida en cinco pasos</summary>

| | |
|---|---|
| [![Paso 1. Barra de menús](Assets/Screenshots/v8.6.0-12-bienvenida-barra.png)](Assets/Screenshots/v8.6.0-12-bienvenida-barra.png) | [![Paso 2. Modos de ventilación](Assets/Screenshots/v8.6.0-13-bienvenida-modos.png)](Assets/Screenshots/v8.6.0-13-bienvenida-modos.png) |
| [![Paso 3. Temperaturas](Assets/Screenshots/v8.6.0-14-bienvenida-temperaturas.png)](Assets/Screenshots/v8.6.0-14-bienvenida-temperaturas.png) | [![Paso 4. Modo Inteligente](Assets/Screenshots/v8.6.0-15-bienvenida-inteligente.png)](Assets/Screenshots/v8.6.0-15-bienvenida-inteligente.png) |
| [![Paso 5. Diagnóstico](Assets/Screenshots/v8.6.0-16-bienvenida-diagnostico.png)](Assets/Screenshots/v8.6.0-16-bienvenida-diagnostico.png) |  |

</details>

<details>
<summary>Más capturas de ajustes, perfiles y diagnóstico</summary>

| | |
|---|---|
| [![Eventos inteligentes y pronóstico térmico](Assets/Screenshots/v8.6.0-03-eventos-y-pronostico.png)](Assets/Screenshots/v8.6.0-03-eventos-y-pronostico.png) | [![Preferencias generales y color de acento](Assets/Screenshots/v8.6.0-05-preferencias-generales.png)](Assets/Screenshots/v8.6.0-05-preferencias-generales.png) |
| [![Privacidad y aprendizaje local](Assets/Screenshots/v8.6.0-06-privacidad-y-aprendizaje.png)](Assets/Screenshots/v8.6.0-06-privacidad-y-aprendizaje.png) | [![Perfiles y nivel de refrigeración](Assets/Screenshots/v8.6.0-07-perfiles-y-refrigeracion.png)](Assets/Screenshots/v8.6.0-07-perfiles-y-refrigeracion.png) |
| [![Estado del servicio de control](Assets/Screenshots/v8.6.0-08-control-autorizado.png)](Assets/Screenshots/v8.6.0-08-control-autorizado.png) | [![Prueba de RPM de los ventiladores](Assets/Screenshots/v8.6.0-09-auto-test.png)](Assets/Screenshots/v8.6.0-09-auto-test.png) |
| [![Diagnóstico de compatibilidad y hardware](Assets/Screenshots/v8.6.0-10-compatibilidad.png)](Assets/Screenshots/v8.6.0-10-compatibilidad.png) | [![Versión 8.6.0 y build 860](Assets/Screenshots/v8.6.0-11-version-860.png)](Assets/Screenshots/v8.6.0-11-version-860.png) |
| [![Barra de menús en modo Inteligente](Assets/Screenshots/v8.6.0-19-menu-inteligente.png)](Assets/Screenshots/v8.6.0-19-menu-inteligente.png) | [![Barra de menús en modo Manual](Assets/Screenshots/v8.6.0-22-menu-manual.png)](Assets/Screenshots/v8.6.0-22-menu-manual.png) |
| [![Creación de una curva inteligente por sensor](Assets/Screenshots/v8.6.0-20-crear-curva-inteligente.png)](Assets/Screenshots/v8.6.0-20-crear-curva-inteligente.png) | [![Creación de un perfil de RPM fijas](Assets/Screenshots/v8.6.0-21-crear-perfil-rpm.png)](Assets/Screenshots/v8.6.0-21-crear-perfil-rpm.png) |
| [![Configuración de temperatura, RPM y color en la barra de menús](Assets/Screenshots/v8.6.0-23-ajustes-barra-menu.png)](Assets/Screenshots/v8.6.0-23-ajustes-barra-menu.png) | [![Importación y exportación de perfiles aprendidos](Assets/Screenshots/v8.6.0-24-herramientas-aprendizaje.png)](Assets/Screenshots/v8.6.0-24-herramientas-aprendizaje.png) |
| [![Detalle del sensor, los umbrales y el suavizado de la curva](Assets/Screenshots/v8.6.0-25-detalle-curva-sensor.png)](Assets/Screenshots/v8.6.0-25-detalle-curva-sensor.png) | |

</details>

<details>
<summary>Vista previa del instalador y conceptos de diseño</summary>

La primera imagen ilustra la instalación con el DMG. Las otras tres son conceptos de interfaz con datos de ejemplo.

| Instalador | Concepto Bento |
|---|---|
| [![Vista previa del instalador de Ventilador macOS](Assets/Screenshots/vista-previa-instalador.png)](Assets/Screenshots/vista-previa-instalador.png) | [![Concepto de panel térmico Bento](Assets/Screenshots/concepto-panel-bento.png)](Assets/Screenshots/concepto-panel-bento.png) |

| Concepto de mapa térmico | Concepto de panel con efecto vidrio |
|---|---|
| [![Concepto de mapa térmico](Assets/Screenshots/concepto-mapa-termico.png)](Assets/Screenshots/concepto-mapa-termico.png) | [![Concepto de panel con efecto vidrio](Assets/Screenshots/concepto-panel-vidrio.png)](Assets/Screenshots/concepto-panel-vidrio.png) |

</details>

## Compatibilidad

La versión 8.6.0 se compila para **Apple Silicon arm64** y requiere **macOS 27 Golden Gate**.

El código reconoce MacBook Neo con A18 Pro, la serie M y variantes Pro, Max y Ultra. Se adapta al número de ventiladores, sus RPM mínimas/máximas y los sensores válidos encontrados. Esto contempla MacBook, MacBook Air, MacBook Pro de 13/14/16 pulgadas, iMac, Mac mini, Mac Studio y Mac Pro con Apple Silicon.

Esa cobertura es de diseño y código, no una certificación física de cada modelo. **MacBook Neo y las demás variantes de la matriz todavía requieren validación independiente en hardware real antes de declararse oficialmente probadas.** Los equipos sin ventilador operan en modo de monitoreo.

Consulta la matriz y el alcance exacto en [COMPATIBILITY.md](COMPATIBILITY.md).

## Funciones principales

La guía explica dónde encontrar cada opción y qué requiere para funcionar. [Ver todas las funciones](FUNCIONES.md)

| Función | Qué aporta |
|---|---|
| Curva por sensor | Configura dos umbrales con una sugerencia inicial basada en la temperatura y la alimentación. El suavizado opcional usa interpolación de Hermite. |
| Perfiles de RPM fijas | Guarda una velocidad compartida que todos los ventiladores pueden aceptar. En Manual también puedes ajustar cada ventilador por separado. |
| Perfiles de energía | Permiten elegir una curva para batería y otra para corriente mientras el control de la app está activo. No sacan al equipo de Automático. |
| Diagnóstico y batería | Prueba acotada de respuesta RPM y salud de batería informada por macOS. No estima desgaste mecánico ni meses de vida útil. |
| Barra de menús | Temperatura, RPM y color térmico configurables, con acceso a los modos y perfiles sin abrir el panel. |
| Preferencias y bienvenida | Inicio al arrancar, idioma, acento, frecuencia de lectura y recorrido de cinco pasos con ejemplos. |
| Reserva térmica | Estima el margen restante antes de una zona crítica; no representa batería ni uso de CPU. |
| Punto más caliente | Conserva la máxima lectura válida y gobierna las protecciones para que una media no oculte un núcleo caliente. |
| Temperatura compuesta | Resume el estado térmico general mediante categorías disponibles y ponderación dinámica. |
| Explorador de sensores | Busca por nombre, clave u origen. Filtra por categoría y distingue las lecturas disponibles por hardware. |
| Historial térmico | Permite elegir 1 h, 6 h, 24 h o 7 días; conserva picos, muestra RPM real/objetivo y eventos inteligentes, y permite exportar CSV. |
| Pronóstico | Estima 30/60 segundos, tendencia, velocidad térmica, tiempo hacia estrés y confianza estadística. |
| Mapa físico | Representa los componentes disponibles sin inventar sensores ausentes ni alterar la distribución principal. |
| Fuentes de carga | Detecta procesos demandantes y procesos hijo de CrossOver, Wine, Whisky y Porting Kit usando métricas locales. |
| Cambio corriente/batería | Restaura temporalmente Automático y pausa el tráfico SMC mientras macOS estabiliza CPU, GPU y pantalla. |
| Seguridad por sensor | Exige frescura independiente de CPU/GPU y excluye datos vencidos; ambiente o batería no pueden validar una decisión de control. |
| Evaluación shadow | Compara en paralelo una política candidata sin escribirla al hardware y activa respaldo conservador ante error, oscilación o calor sostenido. |
| Calibración del Mac | Ajusta preventivamente la respuesta a la familia del equipo, ambiente, historial y número real de ventiladores. |
| Inteligencia térmica local | Aprende perfiles por aplicación y guarda el historial y el modelo de forma local. Permite importar, exportar y revisar el aprendizaje. |
| Alertas y soporte | Umbral de aviso configurable, estado del helper, salud de la batería, exportación del historial y paquete de soporte revisable. |
| Automatización | Acciones de Atajos, búsqueda de perfiles con Spotlight y controles de WidgetKit para Automático e Inteligente. |

La app consulta un catálogo de claves SMC conocidas. No promete descubrir cada sensor físico posible: el firmware, el modelo y macOS determinan cuáles claves existen y si su lectura es fiable.

### Protección térmica

- Desde **88 °C**, el control acelera la subida de ventiladores.
- Desde **95 °C**, omite la rampa acústica normal y puede elevar temporalmente un objetivo manual insuficiente.
- Una emergencia térmica prevalece sobre preferencias acústicas o de batería.
- Si CPU o GPU dejan de entregar una señal reciente, el helper vuelve a Automático y la app bloquea nuevas escrituras hasta la recuperación.
- Los valores son estimaciones técnicas; no sustituyen los mecanismos térmicos de Apple ni un diagnóstico de servicio.

## Modos de funcionamiento

| Modo | Comportamiento |
|---|---|
| **Automático** | macOS y el firmware conservan el control; la app solo observa. |
| **Inteligente** | Un único motor local integra silencio, equilibrio y rendimiento gaming. Ajusta la respuesta a temperatura, tendencia, RPM, procesos, fuente de alimentación y sesiones anteriores. |
| **Manual** | Permite fijar RPM o perfiles independientes dentro del rango físico; por ejemplo, 3000 RPM o el 50 % del rango disponible. |

El 50 % es un ejemplo, no un máximo artificial. El firmware puede ignorar o reemplazar una orden para proteger el equipo. Inteligente mantiene al menos las RPM mínimas físicas durante el control: que un ventilador gire no implica que la app esté consumiendo mucha CPU. Automático permite a macOS decidir si puede detenerlo.

En la primera apertura explícita del panel se ofrece un recorrido opcional de cinco pasos. Explica los modos, las temperaturas, el aprendizaje y el diagnóstico con un selector de ejemplo que no cambia el hardware. Puede omitirse y volver a abrirse desde **Ayuda** o **Ajustes → Acerca de → Recorrido de bienvenida**. Los ajustes avanzados de fuentes térmicas quedan plegados: seleccionan la temperatura que guía la respuesta, no una conexión física entre un ventilador y la CPU o la GPU. La paleta ofrece un solo rojo y un rosa; las preferencias anteriores migran automáticamente.

## Inteligencia local

El motor local compara sus predicciones con una referencia calculada sobre las mismas ventanas. Los resultados se muestran con su cantidad de muestras; la evaluación de precisión se distingue de la calidad de refrigeración.

La evaluación de predicciones ofrece vistas de 24 horas y siete días, con registros SwiftData locales que comparan cada pronóstico guardado con los siguientes cinco minutos de lecturas. También inicia una evaluación con temperaturas altas o subidas rápidas aunque no detecte una app demandante. El pico estimado incluye la lectura inicial. Los informes pueden resumirse a petición con el modelo local de Apple Intelligence; el servicio selecciona únicamente frases construidas a partir de métricas validadas. Cuando el modelo de Apple no está disponible se ofrece el resumen de métricas. El control de ventiladores sigue siendo determinista.

Core AI incluye una comparación en sombra con el modelo actual y verifica paridad numérica antes de medir latencia. El prototipo no sustituye Accelerate ni demuestra uso efectivo del Neural Engine o ahorro energético. El mantenimiento de los registros utiliza `NSBackgroundActivityScheduler` y se aplaza durante ahorro de energía, reposo o presión térmica.

WidgetKit ofrece un widget de escritorio y controles de Automático e Inteligente mediante una acción nativa que se ejecuta en la app sin abrir ventanas. La app comprueba autorización, sensores y límites antes de aplicar el cambio. Los enlaces URL externos siguen abriendo una revisión explícita. Las acciones de App Intents y los perfiles indexados permiten usar Atajos y Spotlight. La Community Build ad-hoc ofrece los accesos a la app; la lectura de telemetría en widgets requiere una compilación Developer ID con App Group válido. La integración con Siri por entidades personalizadas sigue limitada por el problema documentado en macOS 27.3.

El control del modo Inteligente no es generativo ni usa la nube. Aprende de observaciones térmicas locales suficientes, calcula una prerrefrigeración y ajusta gradualmente el controlador. La preferencia acústica permite sesgar el equilibrio sin cambiar de perfil. El modelo se guarda de forma atómica, mantiene una copia anterior y muestra observaciones, predicciones y decisiones aplicadas. Los perfiles manuales, historial y aprendizaje permanecen en:

```text
~/Library/Application Support/VentiladorMacOS/
```

El aprendizaje global utiliza ventanas térmicas compartidas por las aplicaciones activas y cada aplicación conserva su propio perfil. Una ventana de cinco minutos necesita suficiente cobertura hasta su cierre. Las observaciones cortas mantienen su duración real. La madurez por número de muestras y la confianza ajustada por error se muestran por separado. El RMSE mide el error acumulado durante el entrenamiento.

No hay cuentas, publicidad, analítica ni telemetría. La app no lee documentos, ventanas, teclado, cámara, audio ni contenido de juegos. Consulta [PRIVACY.md](PRIVACY.md).

## Validación de la versión 8.6.0

La suite estándar pasó 602 pruebas, con 7 omitidas y cero fallos. En un MacBook Pro con M2 Pro y macOS 27.3 beta 2 se verificaron la lectura de sensores, el aumento de RPM de ambos ventiladores y el regreso a Automático al terminar el Auto Test. Consulta el alcance por equipo en [COMPATIBILITY.md](COMPATIBILITY.md).

## Seguridad

El monitoreo no requiere privilegios. El control opcional usa un daemon mínimo administrado por `SMAppService` y `launchd`, con XPC de interfaz cerrada.

- Valida firma, identificador, ruta, CDHash, usuario y, en distribución Developer ID, Team ID.
- Limita índices y RPM al hardware detectado y verifica el estado leído.
- Aplica Manual de forma transaccional y vuelve a Automático ante fallos.
- Mantiene un watchdog independiente de 12 segundos.
- Reconcilia reposo, reinicio, pérdida de conexión y cambios de alimentación.
- No ejecuta comandos generales, no usa red y no almacena contraseñas.

La **Community Build** usa firma ad-hoc y no está notarizada por Apple. Consulta [SECURITY.md](SECURITY.md) e [INSTALL.md](INSTALL.md).

## Idiomas

La app ofrece ocho selecciones principales: **español, inglés, chino simplificado, francés, alemán, portugués, italiano y japonés**, además de detección automática.

El estado real no es uniforme: español es el idioma fuente; inglés cubre la interfaz principal y las funciones nuevas; los otros seis diccionarios usan fallback seguro a inglés para funciones recientes. La cobertura y el comportamiento del idioma de respaldo se describen en [LOCALIZATION.md](LOCALIZATION.md).

## Ingeniería y calidad

La compilación de referencia usa **Apple Swift 6.4**, modo Swift 6 y comprobación de concurrencia estricta completa con el SDK de macOS 27.3.

- SwiftUI, Charts, App Intents, Service Management, XPC e IOKit.
- Actores y `@MainActor` para aislar hardware y estado de interfaz.
- Inferencia neuronal acelerada por hardware nativo Apple Silicon (`Accelerate.framework` / `vDSP`).
- Sondeo single-flight, cancelación en reposo y backoff acotado.
- Persistencia atómica, recuperación de corrupción y archivos privados.
- Cero paquetes de terceros.
- Pruebas automatizadas de estabilidad térmica, recuperación XPC, persistencia, inferencia, descargas y seguridad de ventiladores. La comprobación completa añade benchmarks de Release y Thread Sanitizer. [Procedimiento de validación](CONTRIBUTING.md)

## Descargar e instalar

La Community Build se distribuye como `VentiladorMacOS-8.6.0-AppleSilicon.dmg` junto a `SHA256SUMS.txt`. La primera apertura requiere aprobación manual de Gatekeeper. [Descargas](https://github.com/DIEGOV956/VentiladorMacOS/releases/latest) · [Guía de instalación](INSTALL.md)

## Compilar desde el código fuente

Requisitos: Mac Apple Silicon, macOS 27 o posterior, Xcode con SDK de macOS 27.3 o posterior y Apple Swift 6.4. La validación actual se realiza en macOS 27.3.

```sh
./test_stability.sh standard
./test_stability.sh performance
./build_dmg.sh
```

El script de estabilidad selecciona Xcode completo y carga las macros de SwiftUI necesarias para las pruebas. El gate de calidad y sus herramientas se describen en [CONTRIBUTING.md](CONTRIBUTING.md).

El repositorio no contiene certificados, claves privadas, credenciales ni información personal del equipo. Conserva únicamente la atribución pública a Diego Verdezoto y Team STAT.

## Límites y documentación

Apple no documenta públicamente todas las interfaces SMC; sus claves pueden cambiar y el firmware conserva la autoridad final. Ante una lectura o respuesta anómala, vuelve a Automático y genera un paquete de soporte.

- [Funciones](FUNCIONES.md)
- [Compatibilidad](COMPATIBILITY.md)
- [Instalación](INSTALL.md)
- [Seguridad](SECURITY.md)
- [Privacidad](PRIVACY.md)
- [Cambios](CHANGELOG.md)
- [Contribuir](CONTRIBUTING.md)

Ventilador macOS se distribuye bajo la [licencia MIT](LICENSE).
