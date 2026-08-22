# Compatibilidad

Ventilador macOS **3.3.4 (build 334)** es un binario nativo `arm64`, compilado con el SDK de macOS 27 y destino mínimo **macOS 27 Golden Gate**.

## Matriz de diseño

| Familia Apple Silicon | Estado en el código | Validación física pública |
|---|---|---|
| MacBook Neo / A18 Pro | Chip reconocido; descubrimiento dinámico; monitoreo si no hay ventilador | Pendiente por modelo |
| MacBook Air | Descubrimiento dinámico; monitoreo en modelos sin ventilador | Pendiente por modelo |
| MacBook y MacBook Pro 13/14/16 | Chips M y variantes Pro/Max reconocidos; uno o varios ventiladores | Pendiente por modelo |
| iMac y Mac mini | Sensores y ventiladores se adaptan a lo expuesto por SMC | Pendiente por modelo |
| Mac Studio y Mac Pro | Sensores y varios ventiladores se adaptan a lo expuesto por SMC | Pendiente por modelo |
| M1–M7 | Generaciones reconocidas explícitamente | Pendiente por modelo y variante |
| M8 o posteriores | Reconocimiento genérico de serie M y diagnóstico | Requiere validación antes de control sostenido |
| Intel / Hackintosh | No compatible | No aplicable |

La matriz describe rutas implementadas en código, no certificación de Apple ni pruebas físicas exhaustivas. La validación debe realizarse por identificador de modelo, chip, cantidad de ventiladores, límites RPM y claves SMC.

## Reglas de adaptación

- Un componente sin lectura térmica se marca como no expuesto cuando su ausencia puede confundirse con una falla, como el SSD.
- SSD, memoria, batería y ambiente no se presuponen.
- Un Mac sin ventilador permanece en monitoreo.
- El control solo se intenta cuando existen ventiladores y límites físicos coherentes.
- El firmware puede rechazar o reemplazar cualquier orden.

Ante una lectura anómala, vuelve a **Automático** y adjunta a un reporte el paquete de soporte revisado por el usuario. No publiques un `sysdiagnose` completo.
