# Instalación de la Community Build

Ventilador macOS se distribuye gratuitamente con firma ad-hoc, sin certificado Developer ID ni notarización de Apple. El código es público y el DMG incluye un hash SHA-256, pero macOS mostrará una advertencia la primera vez.

## Instalar

1. Descarga `VentiladorMacOS-3.2.0-AppleSilicon.dmg` únicamente desde [GitHub Releases](https://github.com/DIEGOV956/VentiladorMacOS/releases/latest).
2. Verifica el hash publicado:

   ```sh
   shasum -a 256 ~/Downloads/VentiladorMacOS-3.2.0-AppleSilicon.dmg
   ```

3. Abre el DMG y arrastra **Ventilador macOS** a **Aplicaciones**.
4. Intenta abrir la app desde Aplicaciones.
5. Si macOS la bloquea, abre **Ajustes del Sistema → Privacidad y seguridad**, busca el aviso de Ventilador macOS y pulsa **Abrir de todos modos**. Confirma **Abrir**.

Si macOS no muestra esa opción y verificaste que el hash coincide, elimina únicamente la cuarentena de esta app:

```sh
xattr -dr com.apple.quarantine /Applications/VentiladorMacOS.app
```

No ejecutes ese comando sobre otras aplicaciones ni sobre carpetas generales.

## Control de ventiladores

El monitoreo funciona sin privilegios. Para habilitar el control:

1. Revisa y acepta el acuerdo dentro de la app.
2. Abre Ajustes y pulsa **Autorizar control**.
3. Aprueba el servicio en macOS cuando se solicite.

El componente puede eliminarse desde Ajustes de Ventilador macOS. La app devuelve antes los ventiladores a Automático.

## Desinstalar

1. En la app, vuelve a Automático y selecciona **Eliminar componente de control**.
2. Cierra Ventilador macOS.
3. Mueve `/Applications/VentiladorMacOS.app` a la Papelera.

Los perfiles e historial local permanecen en `~/Library/Application Support/VentiladorMacOS/` hasta que el usuario decida eliminarlos.
