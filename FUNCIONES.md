# Guía de funciones de Ventilador macOS

Ventilador macOS **8.6.0** funciona como monitor térmico desde la barra de menús. El control de ventiladores es opcional y se habilita en **Ajustes → Control**. [Instalación](INSTALL.md) · [Galería de capturas](README.md#capturas) · [Compatibilidad](COMPATIBILITY.md)

## Primer inicio y barra de menús

- Pulsa el icono de Ventilador junto al reloj y elige **Abrir panel**. La primera apertura ofrece un recorrido de cinco pasos. Puedes repetirlo desde **Ayuda → Bienvenida y cómo funciona** o **Ajustes → Acerca de → Recorrido de bienvenida**.
- Desde la barra puedes consultar las temperaturas, las RPM, el modo activo y las fuentes de carga. También puedes cambiar el modo o el perfil sin abrir el panel.
- En **Ajustes → General** puedes elegir el acento, el idioma, el arranque automático y qué información se muestra en la barra. Temperatura y RPM se pueden mostrar juntas. El color dinámico depende de la lectura seleccionada.
- Con el panel abierto, **⌘1**, **⌘2** y **⌘3** muestran Sensores, Historial y Mapa físico. **⌘F** busca sensores, **⌘N** crea un perfil y **⌘5** abre el motor inteligente local.

## Lecturas, historial y pronóstico

| Vista o indicador | Qué puedes consultar |
|---|---|
| **Sensores** | Lecturas de CPU, GPU, SSD, batería y otras categorías que exponga el equipo. Busca por nombre, clave u origen y filtra por categoría. |
| **Temperatura máxima** | La lectura válida más alta. La app la usa para protegerse ante picos que una media podría ocultar. |
| **Temperatura compuesta** | Una referencia combinada que ayuda a seguir la evolución térmica general. |
| **Reserva térmica** | Una estimación del margen de temperatura disponible. Se muestra como porcentaje. |
| **Mapa físico** | Diagrama orientativo de los componentes y ventiladores detectados, con sus lecturas disponibles. |
| **Historial** | Temperaturas, RPM reales, RPM objetivo y eventos del motor. Puedes inspeccionar puntos y elegir entre 1 h, 6 h, 24 h y 7 días. |
| **Pronóstico** | Tendencia, velocidad de cambio y estimaciones térmicas a corto plazo con su confianza estadística. |

Cada tarjeta de ventilador muestra su velocidad real y, cuando están disponibles, su consigna y sus límites. Consulta la frecuencia de actualización en **Ajustes → Control**. [Panel de sensores](Assets/Screenshots/v8.6.0-01-panel-sensores.png) · [Historial](Assets/Screenshots/v8.6.0-02-historial-temperaturas.png)

## Control y perfiles

- **Automático** devuelve el control a macOS. Es el modo inicial para explorar lecturas. El firmware puede reducir la velocidad o detener los ventiladores según su propio criterio.
- **Inteligente** ajusta la ventilación según las lecturas térmicas, su tendencia, la carga de las aplicaciones y la alimentación. En **Ajustes → Inteligente** puedes mover la preferencia entre **Silencioso** y **Mayor refrigeración**.
- **Manual** permite solicitar RPM por ventilador, con su propio rango físico. El objetivo aplicado puede subir si las protecciones térmicas lo requieren.

Abre el selector de perfiles y pulsa **Crear nuevo perfil**. El editor ofrece una **curva inteligente por sensor** o una **velocidad fija**. La curva permite elegir la lectura más caliente, la compuesta o un sensor individual disponible. **Sugerir rango térmico** propone dos umbrales iniciales que puedes ajustar. **Suavizado acústico inteligente** hace gradual la transición entre ambos umbrales.

En **Ajustes → Inteligente → Cambio de perfil por alimentación** puedes elegir un perfil para batería y otro para corriente. El cambio de alimentación protege la transición devolviendo el control temporalmente a macOS. Los perfiles de energía se aplican cuando el control de la app está activo. [Editor de curva](Assets/Screenshots/v8.6.0-20-crear-curva-inteligente.png) · [Perfil de RPM fijas](Assets/Screenshots/v8.6.0-21-crear-perfil-rpm.png)

## Aprendizaje local

**Motor inteligente local** muestra aplicaciones perfiladas, observaciones, la actividad actual del aprendizaje, métricas del controlador y los perfiles térmicos aprendidos. En **Ajustes → Inteligente** puedes configurar el aprendizaje local, la detección de aplicaciones exigentes y las alertas por temperatura.

La **Evaluación de predicciones** compara pronósticos guardados con los siguientes cinco minutos de lecturas. Puedes filtrar por alimentación, revisar las últimas 24 horas o siete días y exportar la evaluación. El panel distingue las muestras del modelo combinado y la red neuronal al compararlas con una referencia.

- **Importar y exportar** permite trabajar con los perfiles térmicos aprendidos en JSON. Revisa los nombres de aplicaciones y las observaciones antes de compartir una exportación.
- El **resumen de métricas** puede organizarse localmente con Apple Intelligence cuando está disponible. Las protecciones térmicas y el cálculo del control siguen a cargo del motor de la app.
- La **comparación Core AI** mide la paridad y el tiempo de inferencia de un prototipo en paralelo a la ruta activa. Sus resultados se presentan como mediciones de evaluación.

El historial, los perfiles y el modelo se guardan localmente. [Evaluación de predicciones](Assets/Screenshots/v8.6.0-17-evaluacion-predicciones.png) · [Herramientas de aprendizaje](Assets/Screenshots/v8.6.0-24-herramientas-aprendizaje.png) · [Privacidad](PRIVACY.md)

## Diagnóstico y exportación

En **Ajustes → Diagnóstico**, el **Auto Test de Ventiladores** solicita brevemente un aumento de velocidad y observa hasta 12 segundos de lecturas por ventilador. El diagnóstico comprueba la respuesta de RPM y devuelve el control a macOS. El panel muestra también el estado de compatibilidad y la salud de la batería cuando el equipo ofrece esas lecturas.

| Opción | Contenido |
|---|---|
| **Exportar historial térmico (CSV)** | Serie térmica local para revisar o analizar. |
| **Exportar evaluación** | Métricas de evaluación del pronóstico en el intervalo seleccionado. |
| **Generar paquete de soporte** | Información de diagnóstico para investigar sensores, permisos o control. Revisa el contenido antes de adjuntarlo a un reporte. |

Los equipos sin ventiladores pueden usar el monitoreo y los diagnósticos disponibles. [Auto Test](Assets/Screenshots/v8.6.0-09-auto-test.png) · [Compatibilidad](COMPATIBILITY.md) · [Soporte y seguridad](SECURITY.md)

## Atajos y controles de macOS

- En **Atajos**, busca acciones como **Cambiar modo de Ventilador**, **Activar perfil de ventilador**, **Obtener estado térmico** y **Crear informe térmico de la lectura actual**.
- Los perfiles indexados pueden localizarse desde **Spotlight**. Los controles nativos de WidgetKit permiten solicitar **Automático** o **Inteligente** sin abrir el panel.
- El widget de escritorio requiere una compilación Developer ID con App Group válido para usar la telemetría compartida. La compatibilidad de los comandos de Siri con entidades personalizadas depende de macOS.
- Las solicitudes de control abiertas mediante enlaces externos pasan por una confirmación visible. Los cambios requieren autorización y lecturas válidas.

## Protecciones de control

El servicio de control verifica los límites físicos de cada ventilador y vigila la frescura de los sensores. El firmware puede rechazar una orden. Si la app pierde una señal necesaria para el control o falla la conexión, el modo Automático actúa como recuperación. El menú **Ventilador → Restablecer a Automático de macOS** devuelve el control al sistema bajo demanda. [Detalles de seguridad](SECURITY.md)
