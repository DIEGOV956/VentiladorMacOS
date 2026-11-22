# Privacidad

Política revisada para **Ventilador macOS 8.6.0** el **21 de noviembre de 2026**. La app está diseñada para funcionar íntegramente de manera local y sin cuentas de usuario.

## Datos procesados

La app procesa exclusivamente en el propio Mac métricas numéricas agregadas:

- Temperaturas térmicas, velocidad tacométrica en RPM, presión térmica del sistema, porcentaje de uso global y por proceso de CPU, huella de memoria residente en MiB por árbol de procesos y estado de la batería.
- Modelo del Mac y versión de macOS para determinar compatibilidad con el SMC y la arquitectura del hardware.
- Identificadores y nombres de ejecutables de aplicaciones de alta demanda mientras el monitoreo consciente de apps (App-Aware) está activado. Esta función está orientada exclusivamente a anticipar la refrigeración ante cargas térmicas elevadas (juegos, compilación, edición de video) y puede desactivarse libremente desde Ajustes.
- Perfiles, curvas térmicas, historial local de temperaturas/RPM y métricas estadísticas del controlador.

Los perfiles por aplicación solo se conservan tras detectar una sesión demandante suficiente para el aprendizaje adaptativo. Todo se almacena localmente en `~/Library/Application Support/VentiladorMacOS/` y en las preferencias del usuario (`UserDefaults`).

El motor que controla los ventiladores es analítico y matemático. El informe opcional usa el modelo local de Apple Intelligence únicamente a petición para seleccionar frases preparadas a partir de cifras del aprendizaje. No se usan modelos en la nube, herramientas generativas de control ni proveedores externos. Si Apple Intelligence está desactivado o no disponible, se presenta el resumen de métricas.

La evaluación guarda localmente unos siete días de predicciones, con un máximo de 4.096 registros. Cada registro incluye las entradas numéricas, la identidad del modelo, el motivo de captura y el resultado observado, cuando existe. La base SwiftData tiene CloudKit desactivado. Las ventanas descartadas se cuentan por separado de las que tienen un resultado evaluable.

Los nombres de los perfiles de ventilación pueden indexarse en Spotlight para encontrarlos desde el sistema. Una compilación Developer ID con App Group comparte con su propia extensión un resumen fechado de temperaturas, RPM y perfiles de ventilación; no comparte procesos, pesos neuronales ni historial térmico. La Community Build sin grupo válido ofrece accesos a la app y muestra explícitamente la ausencia de telemetría compartida.

La comparación opcional de Core AI recibe una copia inmutable del modelo para una prueba local. El artefacto incluido contiene operaciones, no pesos personales. No reemplaza ni reentrena el aprendizaje.

El contexto térmico utiliza hasta 30 días de historial local, con un máximo de 100.000 observaciones en memoria. Sus estadísticas ponderan los intervalos observados de hasta 90 segundos y no rellenan períodos sin lecturas. Este resumen no añade sesiones de entrenamiento neuronal: el CSV carece de las diez entradas completas que necesita la red. Los pesos válidos del esquema neuronal 2 se conservan y el entrenamiento continúa con observaciones nuevas de la app. La distribución no incluye perfiles personalizados, pesos, registros ni observaciones del equipo de desarrollo.

La herramienta de desarrollo `Scripts/analyze_thermal_history.py` lee un CSV indicado explícitamente y genera un resumen agregado sin nombres de aplicaciones, PID ni rutas. No modifica el historial ni los modelos y no transmite el resultado.

## Datos que NO se recopilan jamás (Garantía de Privacidad)

La app **NUNCA** lee, analiza, registra ni transmite:
- El contenido de tus documentos o archivos abiertos.
- El contenido gráfico de las ventanas o pantallas de tus aplicaciones.
- La forma en la que interactúas dentro de cada aplicación o lo que haces en ella.
- Pulsaciones de teclas, portapapeles, contraseñas ni datos biométricos.
- Historial de navegación por internet ni pestañas abiertas.
- Grabaciones de micrófono ni cámara web.
- Ningún SDK publicitario, rastreador o telemetría de terceros.

## Red

La app no necesita red para monitorear ni controlar ventiladores. Cuando una compilación oficial configura el canal de actualizaciones y el usuario solicita una comprobación, descarga únicamente un manifiesto firmado y, tras confirmación, un DMG. Ambos se verifican antes de ofrecer la instalación.

## Exportación y eliminación

Las exportaciones de historial o diagnósticos son acciones explícitas. Pueden incluir métricas térmicas, modelo del Mac, versión de macOS e identificadores de aplicaciones vigiladas; el usuario decide dónde guardarlas y con quién compartirlas.

El aprendizaje puede borrarse desde la app. Los archivos locales restantes pueden eliminarse retirando la carpeta de Application Support después de cerrar Ventilador macOS.

El instalador incluye el grafo que Core AI usa para comparar la inferencia. Los pesos aprendidos, perfiles y observaciones se generan en el propio Mac y se guardan en el almacenamiento local de la app.
