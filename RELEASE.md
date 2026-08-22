# Publicación

Esta guía corresponde a **Ventilador macOS 3.3.4 (build 334)**, construida el **21 de agosto de 2026** para Apple Silicon y macOS 27.

## Community Build gratuita

El canal actual usa firma ad-hoc y no requiere una cuenta Apple Developer de pago:

```sh
./test_stability.sh standard
./build_dmg.sh
```

El resultado es `VentiladorMacOS-3.3.4-AppleSilicon.dmg`. Antes de publicarlo:

```sh
shasum -a 256 VentiladorMacOS-3.3.4-AppleSilicon.dmg
hdiutil verify VentiladorMacOS-3.3.4-AppleSilicon.dmg
```

Monta el DMG y verifica también la app incluida:

```sh
codesign --verify --deep --strict --verbose=2 /Volumes/VentiladorMacOS/VentiladorMacOS.app
plutil -p /Volumes/VentiladorMacOS/VentiladorMacOS.app/Contents/Info.plist
```

La página de descarga debe identificarlo como **Community Build sin notarizar**, incluir el SHA-256 y enlazar [INSTALL.md](INSTALL.md). La app no debe afirmar que Gatekeeper o Apple han validado el paquete.

La Community Build deja deshabilitado el canal de actualización firmado porque no incorpora una identidad Developer ID. Las nuevas versiones se obtienen desde GitHub Releases.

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
UPDATE_DOWNLOAD_URL="https://github.com/DIEGOV956/VentiladorMacOS/releases/download/v3.3.4/VentiladorMacOS-3.3.4-AppleSilicon.dmg" \
./build_dmg.sh
```

Con `PUBLIC_RELEASE=1` el proceso se detiene si falta un requisito y verifica que los binarios sean `arm64`. Ninguna clave, certificado, contraseña o perfil de notarización debe guardarse en el repositorio.
