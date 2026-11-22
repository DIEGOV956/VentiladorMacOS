<p align="center">
  <img src="icon.png" width="170" alt="Icono de Ventilador macOS">
</p>

<h1 align="center">Ventilador macOS</h1>

<p align="center">
  Monitoreo térmico y control inteligente de ventiladores para Apple Silicon.
</p>

<p align="center">
  <strong>Código de esta rama · versión 3.3.4 · build 334 · macOS 27 Golden Gate · Apple Silicon arm64</strong>
</p>

<p align="center">
  <a href="https://github.com/DIEGOV956/VentiladorMacOS/releases/latest"><img alt="Última versión" src="https://img.shields.io/github/v/release/DIEGOV956/VentiladorMacOS?display_name=tag&sort=semver"></a>
  <img alt="macOS 27 Golden Gate" src="https://img.shields.io/badge/macOS%2027-Golden%20Gate-black?logo=apple">
  <img alt="Apple Silicon arm64" src="https://img.shields.io/badge/Apple%20Silicon-arm64-0A84FF">
  <img alt="Apple Swift 6.4" src="https://img.shields.io/badge/Apple%20Swift-6.4-F05138?logo=swift">
  <img alt="Procesamiento local" src="https://img.shields.io/badge/Privacidad-Procesamiento%20local-34C759">
  <a href="LICENSE"><img alt="Licencia MIT" src="https://img.shields.io/badge/licencia-MIT-green"></a>
</p>

Creada por **Diego Verdezoto**, del **Team STAT**. Compilación fechada el **21 de agosto de 2026**.

Ventilador macOS es una utilidad nativa de barra de menús con motor de Inteligencia Artificial On-Device (Red Neuronal MLP + Clasificador Autónomo de Cargas). Puede funcionar únicamente como monitor o, con autorización explícita, controlar cada ventilador dentro de los límites físicos informados por el SMC. Su prioridad es conservar la capacidad de volver a **Automático**, el modo administrado por macOS.

## Capturas

### Ventilador macOS 8.6.0

Capturas de la app en Apple Silicon. [Ver la publicación 8.6.0](https://github.com/DIEGOV956/VentiladorMacOS/releases/tag/v8.6.0).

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

</details>

### Demostración de Ventilador macOS 3.3.4

#### Panel térmico y mapa físico

![Panel térmico de Ventilador macOS 3.3.4](Assets/Media/Reddit/ventilador-3.3.4-hero.png)

#### Sensores, historial y aprendizaje local

| Sensores disponibles | Historial verificable |
|---|---|
| ![Explorador de sensores](Assets/Media/Reddit/ventilador-3.3.4-sensors.png) | ![Historial térmico y RPM](Assets/Media/Reddit/ventilador-3.3.4-history.png) |

<p align="center"><img src="Assets/Media/Reddit/ventilador-3.3.4-learning.png" width="560" alt="Motor inteligente local con memoria protegida, regresión y PID"></p>

#### Video de 14 segundos

[![Reproducir demostración de Ventilador macOS 3.3.4](Assets/Media/Reddit/ventilador-3.3.4-hero.png)](Assets/Media/Reddit/ventilador-3.3.4-demo.mp4)

Las imágenes y el video se generaron con `--ui-preview`: muestran la interfaz real con datos sintéticos deterministas. El modo de demostración no abre el SMC, no consulta procesos activos y no carga el aprendizaje personal del usuario.

## Compatibilidad

La versión 3.3.4 se compila para **Apple Silicon arm64** y requiere **macOS 27 Golden Gate**. No se publica compatibilidad con Intel ni con versiones anteriores de macOS.

El código reconoce MacBook Neo con A18 Pro, la serie M y variantes Pro, Max y Ultra. Se adapta al número de ventiladores, sus RPM mínimas/máximas y los sensores válidos encontrados. Esto contempla MacBook, MacBook Air, MacBook Pro de 13/14/16 pulgadas, iMac, Mac mini, Mac Studio y Mac Pro con Apple Silicon.

Esa cobertura es de diseño y código, no una certificación física de cada modelo. **MacBook Neo y las demás variantes de la matriz todavía requieren validación independiente en hardware real antes de declararse oficialmente probadas.** Los equipos sin ventilador operan en modo de monitoreo.

Consulta la matriz y el alcance exacto en [COMPATIBILITY.md](COMPATIBILITY.md).

## Funciones principales

| Función | Qué aporta |
|---|---|
| Reserva térmica | Estima el margen restante antes de una zona crítica; no representa batería ni uso de CPU. |
| Punto más caliente | Conserva la máxima lectura válida y gobierna las protecciones para que una media no oculte un núcleo caliente. |
| Temperatura compuesta | Resume el estado térmico general mediante categorías disponibles y ponderación dinámica. |
| Sensores adaptativos | Muestra categorías con una lectura SMC real y explica explícitamente cuando el modelo no expone temperatura SSD. |
| Historial térmico | Permite elegir 1 h, 6 h, 24 h o 7 días; conserva picos, muestra RPM real/objetivo y eventos inteligentes, y permite exportar CSV. |
| Pronóstico | Estima 30/60 segundos, tendencia, velocidad térmica, tiempo hacia estrés y confianza estadística. |
| Mapa físico | Representa los componentes disponibles sin inventar sensores ausentes ni alterar la distribución principal. |
| Fuentes de carga | Detecta procesos demandantes y procesos hijo de CrossOver, Wine, Whisky y Porting Kit usando métricas locales. |
| Cambio corriente/batería | Restaura temporalmente Automático y pausa el tráfico SMC mientras macOS estabiliza CPU, GPU y pantalla. |

La app consulta un catálogo de claves SMC conocidas. No promete descubrir cada sensor físico posible: el firmware, el modelo y macOS determinan cuáles claves existen y si su lectura es fiable.

### Protección térmica

- Desde **88 °C**, el control acelera la subida de ventiladores.
- Desde **95 °C**, omite la rampa acústica normal y puede elevar temporalmente un objetivo manual insuficiente.
- Una emergencia térmica prevalece sobre preferencias acústicas o de batería.
- Los valores son estimaciones técnicas; no sustituyen los mecanismos térmicos de Apple ni un diagnóstico de servicio.

## Modos de funcionamiento

| Modo | Comportamiento |
|---|---|
| **Automático** | macOS y el firmware conservan el control; la app solo observa. |
| **Inteligente** | Un motor estadístico local adapta la respuesta a temperatura, tendencia, RPM, procesos, fuente de alimentación y sesiones anteriores. |
| **Silencioso** | Prioriza menor ruido durante carga ligera sin desactivar las protecciones. |
| **Equilibrado** | Balancea temperatura, consumo y acústica para uso cotidiano. |
| **Rendimiento / Gaming** | Anticipa refrigeración para juegos, CrossOver, 3D, renderizado, exportación o compilaciones largas. |
| **Manual** | Permite fijar RPM o perfiles independientes dentro del rango físico; por ejemplo, 3000 RPM o el 50 % del rango disponible. |

El 50 % es un ejemplo, no un máximo artificial. El firmware puede ignorar o reemplazar una orden para proteger el equipo.

## Aprendizaje local

El modo Inteligente no es una IA generativa ni usa la nube. Aprende de observaciones térmicas locales suficientes, calcula una prerrefrigeración y ajusta gradualmente el controlador. El modelo se guarda de forma atómica, mantiene una copia anterior y muestra observaciones, predicciones y decisiones aplicadas. Los perfiles, reglas, historial y aprendizaje permanecen en:

```text
~/Library/Application Support/VentiladorMacOS/
```

No hay cuentas, publicidad, analítica ni telemetría. La app no lee documentos, ventanas, teclado, cámara, audio ni contenido de juegos. Consulta [PRIVACY.md](PRIVACY.md).

## Pruebas de uso declaradas

Diego Verdezoto utilizó el perfil Inteligente en sesiones reales con Safari, Google Chrome, reproducción de video, multitarea y generación/revisión de código con ChatGPT y Codex. También declaró pruebas térmicas con CrossOver/Wine y estos juegos:

- **Red Dead Redemption 2**.
- **Grand Theft Auto V**.
- **007 First Light**.
- **Marvel’s Spider-Man: Miles Morales**.

Estas son pruebas manuales del creador en su equipo de referencia; no certifican los juegos, CrossOver ni todos los modelos de Mac.

## Seguridad

El monitoreo no requiere privilegios. El control opcional usa un daemon mínimo administrado por `SMAppService` y `launchd`, con XPC de interfaz cerrada.

- Valida firma, identificador, ruta, CDHash, usuario y, en distribución Developer ID, Team ID.
- Limita índices y RPM al hardware detectado y verifica el estado leído.
- Aplica Manual de forma transaccional y vuelve a Automático ante fallos.
- Mantiene un watchdog independiente de 12 segundos.
- Reconcilia reposo, reinicio, pérdida de conexión y cambios de alimentación.
- No ejecuta comandos generales, no usa red y no almacena contraseñas.

La **Community Build** usa firma ad-hoc y no está notarizada por Apple. Consulta [SECURITY.md](SECURITY.md) e [INSTALL.md](INSTALL.md).

## Idiomas: auditoría 3.3.4

La app ofrece ocho selecciones principales: **español, inglés, chino simplificado, francés, alemán, portugués, italiano y japonés**, además de detección automática.

El estado real no es uniforme: español es el idioma fuente; inglés cubre la interfaz principal y las funciones nuevas; los otros seis diccionarios usan fallback seguro a inglés para funciones recientes. Por tanto, la versión 3.3.4 **no se presenta como completamente traducida en los ocho idiomas**. Los detalles reproducibles están en [LOCALIZATION.md](LOCALIZATION.md).

## Ingeniería y calidad

La compilación de referencia usa **Apple Swift 6.4**, modo Swift 6 y comprobación de concurrencia estricta completa con el SDK de macOS 27.

- SwiftUI, Charts, App Intents, Service Management, XPC e IOKit.
- Actores y `@MainActor` para aislar hardware y estado de interfaz.
- Sondeo single-flight, cancelación en reposo y backoff acotado.
- Persistencia atómica, recuperación de corrupción y archivos privados.
- Cero paquetes de terceros.
- **68 pruebas automatizadas**, incluidas regresiones de persistencia, recuperación, aislamiento de demostraciones, sondeo y reducción de historial.

## Descargar e instalar

Descarga `VentiladorMacOS-3.3.4-AppleSilicon.dmg` desde [GitHub Releases](https://github.com/DIEGOV956/VentiladorMacOS/releases/latest), verifica el SHA-256 publicado y sigue [INSTALL.md](INSTALL.md). Debido a la firma ad-hoc, Gatekeeper pedirá aprobación manual la primera vez.

## Compilar desde el código fuente

Requisitos: Mac Apple Silicon, macOS 27 Golden Gate, SDK de macOS 27 y Apple Swift 6.4.

```sh
swift test
./test_stability.sh standard
./build_dmg.sh
```

El repositorio no contiene certificados, claves privadas, credenciales ni información personal del equipo. Conserva únicamente la atribución pública a Diego Verdezoto y Team STAT.

## Límites y documentación

Apple no documenta públicamente todas las interfaces SMC; sus claves pueden cambiar y el firmware conserva la autoridad final. Ante una lectura o respuesta anómala, vuelve a Automático y genera un paquete de soporte.

- [Compatibilidad](COMPATIBILITY.md)
- [Instalación](INSTALL.md)
- [Seguridad](SECURITY.md)
- [Privacidad](PRIVACY.md)
- [Cambios](CHANGELOG.md)
- [Contribuir](CONTRIBUTING.md)

Ventilador macOS se distribuye bajo la [licencia MIT](LICENSE).
