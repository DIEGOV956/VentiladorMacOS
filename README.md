<p align="center">
  <img src="icon.png" width="160" alt="Icono de Ventilador macOS">
</p>

<h1 align="center">Ventilador macOS</h1>

<p align="center">
  Monitoreo térmico y control seguro de ventiladores para Mac con Apple Silicon.
</p>

<p align="center">
  <a href="https://github.com/DIEGOV956/VentiladorMacOS/releases/latest"><img alt="Última versión" src="https://img.shields.io/github/v/release/DIEGOV956/VentiladorMacOS?display_name=tag&sort=semver"></a>
  <img alt="macOS 26 o posterior" src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-0A84FF">
  <a href="LICENSE"><img alt="Licencia MIT" src="https://img.shields.io/badge/licencia-MIT-green"></a>
</p>

Creada por **Diego Verdezoto**, del **Team STAT**.

Ventilador macOS es una aplicación nativa de barra de menú que muestra temperaturas y RPM en tiempo real. Cuando el usuario habilita el control, ofrece perfiles manuales, curvas térmicas y un motor adaptativo local con límites físicos, watchdog y retorno automático ante fallos.

## Capturas

### Panel térmico

![Panel térmico de Ventilador macOS](Assets/Screenshots/dashboard-physical-map.png)

### Control desde la barra de menú

<p align="center">
  <img src="Assets/Screenshots/menu-bar-control.png" width="360" alt="Control de Ventilador macOS desde la barra de menú">
</p>

## Descargar

Descarga la **Community Build** desde [GitHub Releases](https://github.com/DIEGOV956/VentiladorMacOS/releases/latest).

Requisitos:

- MacBook Neo con A18 Pro o Mac con Apple Silicon serie M.
- macOS 26.0 o posterior.
- Los equipos sin ventilador funcionan en modo de monitoreo.

La Community Build usa firma ad-hoc y no está notarizada porque el proyecto no utiliza un certificado Apple de pago. macOS pedirá una aprobación manual la primera vez; sigue únicamente las instrucciones de [INSTALL.md](INSTALL.md) y verifica el SHA-256 publicado. El código fuente no contiene certificados, claves privadas ni credenciales del desarrollador.

## Características

- Temperaturas de CPU, GPU, almacenamiento y batería, según los sensores disponibles.
- RPM actuales, límites físicos y estado de cada ventilador.
- Modos Automático, Manual e Inteligente.
- Perfiles de velocidad fija y curvas por sensor.
- Motor estadístico local con regresión online y validación prequential.
- Barra de menú, panel térmico, alertas y acciones de Atajos.
- Historial local y exportación CSV iniciada por el usuario.
- Español, inglés, chino, francés, alemán, portugués, italiano y japonés.

## Seguridad por diseño

El monitoreo no necesita privilegios. El control activo es opcional y utiliza un daemon mínimo administrado por `SMAppService`:

- XPC con interfaz cerrada y validación de firma, ruta, identificador, CDHash, usuario y Team ID.
- Índices y RPM limitados a los valores físicos informados por el SMC.
- Operaciones manuales transaccionales con rollback a Automático.
- Watchdog de 12 segundos y reconciliación después de suspensión o reinicio.
- Aislamiento inmediato de escrituras SMC durante cambios entre corriente y batería.
- Confirmación por lectura del retorno a Automático y reintentos persistentes si el SMC no responde.
- Muestreo de procesos fuera del hilo principal y sondeos cancelables durante cambios de energía.
- Sin ejecución de comandos, acceso de red ni escritura de archivos desde el helper privilegiado.

Consulta [SECURITY.md](SECURITY.md) para la arquitectura y el riesgo residual.

## Privacidad

No hay cuentas, publicidad, analítica ni telemetría. Los perfiles, reglas, historial térmico y aprendizaje permanecen en el Mac. La única conexión de red prevista es la comprobación explícita de actualizaciones firmadas cuando el canal está configurado.

Consulta [PRIVACY.md](PRIVACY.md) para conocer exactamente qué datos se procesan y dónde se guardan.

## Instalación

1. Abre el DMG de la última versión.
2. Arrastra **Ventilador macOS** a **Aplicaciones**.
3. Intenta abrirla y, si macOS la bloquea, ve a **Ajustes del Sistema → Privacidad y seguridad → Abrir de todos modos**.
4. Abre la app desde Aplicaciones; aparecerá en la barra de menú.
5. Acepta el acuerdo de seguridad únicamente si deseas habilitar control activo.
6. En Ajustes, selecciona **Autorizar control** y aprueba el componente administrado por macOS.

Consulta la [guía completa de instalación sin certificado](INSTALL.md). La autorización puede eliminarse desde la propia app y el monitoreo seguirá funcionando en modo de solo lectura.

## Compilar desde el código fuente

Requiere Xcode 27 y Swift 6.4:

```sh
swift build
./test_stability.sh standard
./build_dmg.sh
```

El último comando genera la misma Community Build ad-hoc. [RELEASE.md](RELEASE.md) documenta tanto este canal gratuito como la cadena opcional Developer ID/notarización.

El proyecto no utiliza paquetes de terceros. La aplicación, el helper, el protocolo XPC y las pruebas se compilan con Swift Package Manager.

## Compatibilidad

La detección es dinámica: la app no presupone el número de ventiladores, sus límites ni las claves disponibles. Revisa la [matriz de compatibilidad](COMPATIBILITY.md) antes de activar el control en hardware nuevo.

## Colaborar

Los reportes reproducibles y pull requests son bienvenidos. Lee [CONTRIBUTING.md](CONTRIBUTING.md) antes de enviar cambios. Para vulnerabilidades, usa las instrucciones de reporte privado en [SECURITY.md](SECURITY.md).

## Licencia

Código distribuido bajo la [licencia MIT](LICENSE). El control SMC utiliza interfaces que Apple no documenta públicamente; usa la aplicación bajo tu propia responsabilidad y vuelve a Automático ante cualquier comportamiento inesperado.
