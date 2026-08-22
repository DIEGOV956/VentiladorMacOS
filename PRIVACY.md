# Privacidad

Política revisada para **Ventilador macOS 3.3.4** el **21 de agosto de 2026**. La app está diseñada para funcionar localmente y sin cuentas de usuario.

## Datos procesados

La app puede procesar en el propio Mac:

- temperaturas, RPM, presión térmica, carga global de CPU y estado de batería;
- modelo del Mac y versión de macOS para determinar compatibilidad;
- nombres e identificadores de aplicaciones demandantes mientras el monitoreo consciente de apps está activado. Esta función está activa inicialmente, incluye una lista local de apps conocidas y también puede detectar otras apps que superen el umbral de CPU; puede desactivarse desde Ajustes;
- perfiles, curvas, estadísticas agregadas e historial térmico.

Los perfiles por aplicación solo se conservan después de detectar una sesión demandante suficiente para el aprendizaje. El archivo principal conserva una copia local de la generación anterior y una línea de tiempo limitada de observaciones, predicciones y decisiones agregadas. Estos datos se guardan en `~/Library/Application Support/VentiladorMacOS/` y en las preferencias locales de la aplicación. Los archivos privados usan permisos restringidos cuando el sistema de archivos lo permite.

## Datos que no se recopilan

La app no registra ni transmite documentos, contenido de ventanas, teclas, portapapeles, navegación, audio, cámara, contactos, ubicación ni credenciales. No incorpora publicidad, analítica, telemetría ni SDK de terceros.

## Red

La app no necesita red para monitorear o controlar ventiladores. Cuando una compilación oficial configura el canal de actualizaciones y el usuario solicita una comprobación, descarga únicamente un manifiesto firmado y, tras confirmación, un DMG. Ambos se verifican antes de ofrecer la instalación.

## Exportación y eliminación

Las exportaciones de historial o diagnósticos son acciones explícitas. Pueden incluir métricas térmicas, modelo del Mac, versión de macOS e identificadores de aplicaciones vigiladas; el usuario decide dónde guardarlas y con quién compartirlas.

El aprendizaje puede borrarse desde la app. Los archivos locales restantes pueden eliminarse retirando la carpeta de Application Support después de cerrar Ventilador macOS.
