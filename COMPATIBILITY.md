# Compatibilidad

Ventilador macOS **8.6.0 (build 860)** es un binario nativo `arm64`, con SDK de macOS 27.3 y destino mínimo **macOS 27 Golden Gate**.

La 8.6.0 se verificó en un MacBook Pro de 14 pulgadas con M2 Pro (Mac14,9) y macOS 27.3 beta 2. Se comprobó la lectura de sensores y RPM, la respuesta de ambos ventiladores y la restauración de Automático tras el Auto Test. La respuesta física requiere verificación por versión del sistema y por modelo.

## Matriz de diseño

| Familia Apple Silicon | Estado en el código | Validación física pública |
|---|---|---|
| MacBook Neo / A18 Pro | Chip reconocido; diseño sin ventilador: sin control ni auto test de ventiladores | Sensores térmicos pendientes de validación física |
| MacBook Air | Descubrimiento dinámico; monitoreo en modelos sin ventilador | Pendiente por modelo |
| MacBook y MacBook Pro 13/14/16 | Chips M y variantes Pro/Max reconocidos; uno o varios ventiladores | MacBook Pro 14 con M2 Pro verificado en macOS 27.3 beta 2. Otros modelos pendientes |
| iMac y Mac mini | Sensores y ventiladores se adaptan a lo expuesto por SMC | Pendiente por modelo |
| Mac Studio y Mac Pro | Sensores y varios ventiladores se adaptan a lo expuesto por SMC | Pendiente por modelo |
| M1–M7 | Generaciones reconocidas explícitamente | Pendiente por modelo y variante |
| M8 o posteriores | Reconocimiento genérico de serie M y diagnóstico | Requiere validación antes de control sostenido |
| Intel / Hackintosh | No compatible | No aplicable |

La matriz describe rutas implementadas en código, no certificación de Apple ni pruebas físicas exhaustivas. La validación debe realizarse por identificador de modelo, chip, cantidad de ventiladores, límites RPM y claves SMC.

## Identificación y límites comprobados

La identificación de Apple Silicon usa las capacidades del hardware y la señal de traducción de Rosetta, además de la arquitectura del proceso. No depende de que el nombre del chip aparezca en una lista: M1 y sus variantes se reconocen, y un nombre futuro como M10 no se confunde con M1. Reconocer la arquitectura no habilita por sí solo escrituras de ventiladores.

Apple confirma que [MacBook Neo incorpora A18 Pro](https://support.apple.com/es-es/126322) y tiene un [diseño sin ventilador](https://www.apple.com/newsroom/2026/03/macbook-neo-iphone-17e-ipad-air-with-m4-and-more-are-now-available/). No corresponde ejecutar una prueba de rotor en ese equipo. La detección de identidad y batería es independiente del control SMC; los sensores térmicos siguen requiriendo validación en un Neo físico. Si `AppleSMC` no está disponible, el descubrimiento intenta leer eventos de temperatura IOHID: cuando hay lecturas válidas, la app mantiene monitoreo de solo lectura y no habilita control de ventiladores. Si tampoco hay eventos IOHID disponibles, informa ausencia de telemetría. No se garantiza que todos los Macs expongan los mismos sensores ni que acepten control manual.

La cantidad de ventiladores conserva tres estados: un recuento positivo leído del controlador, cero leído del controlador y lectura no disponible. Una lectura fallida de `FNum` no demuestra refrigeración pasiva. Si no se pueden leer los límites RPM, el monitoreo térmico continúa y el control permanece desactivado. Las pruebas de estas rutas usan fuentes inyectadas; no sustituyen validación física por modelo.

La distribución actual sigue siendo `arm64` y exige macOS 27 o posterior. Las rutas defensivas de identificación Intel no convierten ese binario en una distribución compatible con Intel.

## Capacidad máxima de batería

La app prioriza la capacidad máxima informada por macOS, con lectura asíncrona, plazo de ejecución y caché. Si recurre a la capacidad medida frente al diseño, lo indica como estimación. Las claves normalizadas se interpretan como porcentajes. [Gestión de la salud de la batería](https://support.apple.com/en-lamr/102589)

## Reglas de adaptación

- Un componente sin lectura térmica se marca como no expuesto cuando su ausencia puede confundirse con una falla, como el SSD.
- SSD, memoria, batería y ambiente no se presuponen.
- Un Mac sin ventilador permanece en monitoreo.
- El control solo se intenta cuando existen ventiladores y límites físicos coherentes.
- La calibración distingue familias por identificador de modelo y aprende únicamente ajustes preventivos acotados a partir del ambiente e historial local; no presenta esa adaptación como certificación física.
- Las fuentes térmicas avanzadas eligen la lectura que guía la respuesta; no describen una conexión física del ventilador a CPU o GPU. Los ventiladores nuevos usan por defecto la lectura máxima disponible.
- En equipos con varios ventiladores, usa una demanda normalizada común y compensa únicamente el rotor rezagado, sin asumir que un índice SMC corresponde físicamente a izquierda, derecha, CPU o GPU.
- Si el modelo expone CPU y GPU, ambas categorías necesitan al menos un sensor reciente durante el control. Equipos sin esas claves usan únicamente categorías productoras de calor como respaldo, nunca ambiente o batería por sí solos.
- El firmware puede rechazar o reemplazar cualquier orden.

Ante una lectura anómala, vuelve a **Automático** y adjunta a un reporte el paquete de soporte revisado por el usuario. No publiques un `sysdiagnose` completo.
