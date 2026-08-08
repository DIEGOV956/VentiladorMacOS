# Privacidad

Ventilador macOS está diseñado para funcionar localmente y sin cuentas de usuario.

## Datos procesados

La app puede procesar en el propio Mac:

- temperaturas, RPM, presión térmica, carga global de CPU y estado de batería;
- modelo del Mac y versión de macOS para determinar compatibilidad;
- nombres e identificadores de aplicaciones que el usuario decide vigilar;
- perfiles, curvas, estadísticas agregadas e historial térmico.

Estos datos se guardan en `~/Library/Application Support/VentiladorMacOS/` y en las preferencias locales de la aplicación. Los archivos privados usan permisos restringidos cuando el sistema de archivos lo permite.

## Datos que no se recopilan

La app no registra ni transmite documentos, contenido de ventanas, teclas, portapapeles, navegación, audio, cámara, contactos, ubicación ni credenciales. No incorpora publicidad, analítica, telemetría ni SDK de terceros.

## Red

La app no necesita red para monitorear o controlar ventiladores. Cuando una compilación oficial configura el canal de actualizaciones y el usuario solicita una comprobación, descarga únicamente un manifiesto firmado y, tras confirmación, un DMG. Ambos se verifican antes de ofrecer la instalación.

## Exportación y eliminación

Las exportaciones de historial o diagnósticos son acciones explícitas. Pueden incluir métricas térmicas, modelo del Mac, versión de macOS e identificadores de aplicaciones vigiladas; el usuario decide dónde guardarlas y con quién compartirlas.

El aprendizaje puede borrarse desde la app. Los archivos locales restantes pueden eliminarse retirando la carpeta de Application Support después de cerrar Ventilador macOS.
