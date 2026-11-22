# Publicación

Esta guía corresponde a **Ventilador macOS 8.6.0 (build 860)** para Apple Silicon. El empaquetado requiere el SDK de macOS 27.3 o posterior y usa macOS 27.0 como destino mínimo.

## Community Build gratuita

El canal actual usa firma ad-hoc y no requiere una cuenta Apple Developer de pago:

```sh
bash Scripts/check_quality.sh full
./build_dmg.sh
```

El empaquetado genera `VentiladorMacOS-8.6.0-AppleSilicon.dmg` y `SHA256SUMS.txt`. Comprueba ambos desde la misma carpeta.

```sh
shasum -a 256 -c SHA256SUMS.txt
Scripts/verify_release.sh VentiladorMacOS-8.6.0-AppleSilicon.dmg 8.6.0 860
```

El verificador comprueba en los binarios de la app, el helper y el widget que los tres declaren el mismo SDK, como mínimo 27.3, y que el destino mínimo sea 27.0. Durante el empaquetado también exige que el SDK declarado coincida con el seleccionado para compilar.

Monta el DMG y verifica también la app incluida:

```sh
codesign --verify --deep --strict --verbose=2 /Volumes/VentiladorMacOS/VentiladorMacOS.app
plutil -p /Volumes/VentiladorMacOS/VentiladorMacOS.app/Contents/Info.plist
```

La página de descarga debe identificar el artefacto como **Community Build sin notarizar**, adjuntar `SHA256SUMS.txt` y enlazar [INSTALL.md](INSTALL.md).

La Community Build deja deshabilitado el canal de actualización firmado porque no incorpora una identidad Developer ID. Las nuevas versiones se obtienen desde GitHub Releases.

## Preparación de GitHub Releases

1. Usa el commit verificado de la rama de publicación para la etiqueta `v8.6.0`. La rama debe partir de la historia pública y contener el código, las pruebas y los recursos revisados. Las copias de aprendizaje, los perfiles personales y las exportaciones de soporte deben quedar fuera de su árbol y su historial.
2. Crea la publicación para esa etiqueta. Usa el apartado 8.6.0 del [registro de cambios](CHANGELOG.md) y adjunta el DMG y la suma de comprobación que pasaron la verificación.
3. Para validar el control en macOS estable, prueba la instalación limpia o la actualización desde una versión pública anterior. Comprueba la autorización del helper y el regreso a Automático tras reposo o pérdida de conexión. Consulta la [validación física de esta versión](COMPATIBILITY.md).

Los controles nativos de WidgetKit solicitan Automático o Inteligente en la app y no presentan ventanas. Los enlaces URL externos conservan su revisión explícita. En la Community Build la telemetría compartida del widget sigue requiriendo una distribución Developer ID con App Group válido.

## Publicación opcional con Developer ID

Si en el futuro el proyecto obtiene un certificado `Developer ID Application`, el script permite exigir firma, notarización, stapling y un manifiesto Ed25519:

```sh
PUBLIC_RELEASE=1 \
CODESIGN_IDENTITY="Developer ID Application: Nombre (TEAMID)" \
DEVELOPER_TEAM_ID="TEAMID" \
NOTARY_PROFILE="ventilador-notary" \
UPDATE_MANIFEST_URL="https://github.com/DIEGOV956/VentiladorMacOS/releases/latest/download/VentiladorMacOS-update.json" \
UPDATE_PUBLIC_KEY_BASE64="CLAVE_PUBLICA_BASE64" \
UPDATE_PRIVATE_KEY_PATH="/ruta/local/segura/update-ed25519.key" \
UPDATE_DOWNLOAD_URL="https://github.com/DIEGOV956/VentiladorMacOS/releases/download/v8.6.0/VentiladorMacOS-8.6.0-AppleSilicon.dmg" \
./build_dmg.sh
```

Con `PUBLIC_RELEASE=1` el proceso se detiene si falta un requisito y verifica que los binarios sean `arm64`. Ninguna clave, certificado, contraseña o perfil de notarización debe guardarse en el repositorio.
