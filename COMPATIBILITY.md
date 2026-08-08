# Compatibilidad

Ventilador macOS 3.2.1 se compila de forma nativa para `arm64` con el SDK de macOS 27 y un deployment target de macOS 26.

| Hardware | macOS 26 | macOS 27 | Comportamiento |
|---|---:|---:|---|
| MacBook Neo (A18 Pro) | Compatible | Compatible | Monitoreo térmico y descubrimiento dinámico de sensores y ventiladores |
| M1 | Compatible | Compatible | Descubrimiento dinámico de sensores y ventiladores |
| M2 | Compatible | Compatible | Descubrimiento dinámico de sensores y ventiladores |
| M3 | Compatible | Compatible | Descubrimiento dinámico de sensores y ventiladores |
| M4 | Compatible | Compatible | Descubrimiento dinámico de sensores y ventiladores |
| M5 | Compatible con diagnóstico | Compatible con diagnóstico | No se presuponen claves ni límites SMC |
| M6, M7 y futuras generaciones M | Diagnóstico | Diagnóstico | Solo monitoreo hasta validar el hardware |
| Intel | No compatible | No compatible | El binario público es Apple Silicon nativo |

Los Mac sin ventilador permanecen en modo de monitoreo. El control solo se ofrece cuando el sistema operativo y la arquitectura están dentro de la matriz y la app detecta ventiladores con límites físicos válidos.

Esta tabla describe compatibilidad del software, no certificación física de cada variante de MacBook, Mac mini, Mac Studio o Mac Pro. Ante cualquier lectura anómala, vuelve a Automático y adjunta un paquete de soporte a un reporte.
