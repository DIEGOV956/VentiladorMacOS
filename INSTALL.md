# Instalación de la Community Build

Ventilador macOS **8.6.0 (build 860)** requiere un Mac con Apple Silicon y **macOS 27 Golden Gate**. La Community Build es gratuita, usa firma ad-hoc y requiere aprobación manual de Gatekeeper en el primer inicio.

## Instalación paso a paso

1. Descarga el DMG y el archivo `SHA256SUMS.txt` de la misma publicación. [GitHub Releases](https://github.com/DIEGOV956/VentiladorMacOS/releases/latest)
2. Comprueba la descarga desde la carpeta que contiene ambos archivos.

   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```

   Continúa cuando `VentiladorMacOS-8.6.0-AppleSilicon.dmg` aparezca con el estado `OK`.

3. Si actualizas desde una versión anterior, selecciona **Automático**, espera la confirmación y elige **Salir** en el menú de Ventilador.
4. Abre el DMG y arrastra **Ventilador macOS** a **Aplicaciones**. Finder te pedirá confirmar el reemplazo durante una actualización.
5. Intenta abrir la app desde Aplicaciones.
6. Si macOS la bloquea, abre **Ajustes del Sistema → Privacidad y seguridad**, busca el aviso de Ventilador macOS y pulsa **Abrir de todos modos**. Confirma **Abrir**.

Si **Abrir de todos modos** no aparece, revisa el motivo del aviso en Privacidad y seguridad. [Guía de Apple](https://support.apple.com/es-es/102445)

## Primer arranque

La app permanece en la barra de menús, también al iniciar sesión. Pulsa su icono para consultar el estado y abrir el panel cuando lo necesites. Cambiar a **Automático** desde la barra no abre el panel: devuelve el control a macOS.

La primera vez que abres el panel se ofrece un recorrido opcional de cinco pasos. Puedes omitirlo y repetirlo desde **Ayuda** o **Ajustes → Acerca de → Recorrido de bienvenida**. El selector de modos del recorrido es una demostración; no modifica los ventiladores.

Al actualizar se conservan el aprendizaje y los perfiles locales. Los acentos anteriores Tomate y Borgoña se convierten en Rojo y Rosa, respectivamente.

## Control de ventiladores

El monitoreo funciona sin privilegios. Para habilitar el control:

1. Revisa y acepta el acuerdo dentro de la app.
2. Abre Ajustes y pulsa **Autorizar control**.
3. Aprueba el servicio en macOS cuando se solicite.

### Si después de actualizar macOS sigue pidiendo autorización

macOS conserva el registro del daemon entre actualizaciones. Si la versión anterior tenía una firma o una ruta distinta, el registro puede quedar obsoleto aunque Ventilador aparezca activo en **Ítems de inicio**.

1. Instala el DMG más reciente y reemplaza la app anterior desde **Aplicaciones**.
2. Cierra y vuelve a abrir Ventilador macOS.
3. En la app, pulsa **Autorizar control** una vez. Ventilador intenta renovar el registro obsoleto y reconectar el servicio.
4. Si aparece **Pendiente en Ítems de inicio**, abre **Ajustes del Sistema → General → Ítems de inicio**, desactiva Ventilador macOS, vuelve a activarlo y regresa a la app.
5. Si la app muestra un diagnóstico de registro, conserva ese texto para el paquete de soporte; no es necesario ejecutar comandos `launchctl` manualmente.

El componente puede eliminarse desde Ajustes de Ventilador macOS. La app devuelve antes los ventiladores a Automático.

## Desinstalar

1. En la app, vuelve a Automático y selecciona **Eliminar componente de control**.
2. Cierra Ventilador macOS.
3. Mueve `/Applications/VentiladorMacOS.app` a la Papelera.

Los perfiles e historial local permanecen en `~/Library/Application Support/VentiladorMacOS/` hasta que el usuario decida eliminarlos.
