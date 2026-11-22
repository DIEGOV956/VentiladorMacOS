# Contribuir

Gracias por ayudar a mejorar Ventilador macOS.

## Reportes

Antes de abrir un issue, busca reportes existentes. Incluye:

- modelo de Mac y chip;
- versión y build de macOS;
- versión de Ventilador macOS;
- modo activo y pasos mínimos de reproducción;
- resultado esperado y observado.

No adjuntes sysdiagnose completos ni información privada a un issue público. Usa el paquete de soporte generado por la app y revisa su contenido antes de compartirlo.

## Cambios de código

1. Crea una rama desde `main`.
2. Mantén el helper privilegiado mínimo y sin red.
3. Añade pruebas para cualquier cambio en límites, perfiles, IPC o estados de seguridad.
4. Compila con macOS 27, SDK 27.3 o posterior, Apple Swift 6.4 y modo de lenguaje Swift 6.
5. Ejecuta `bash Scripts/check_quality.sh`; antes de entregar cambios de concurrencia, persistencia, límites o control, ejecuta `bash Scripts/check_quality.sh full`.
6. Si cambias texto visible, actualiza el diccionario y la auditoría de [LOCALIZATION.md](LOCALIZATION.md).
7. Explica los riesgos y la verificación en el pull request.

Los cambios que amplíen privilegios, escriban nuevas claves SMC o reduzcan un fail-safe deben incluir una justificación de seguridad y una ruta de rollback a Automático.

La comprobación estándar incluye sintaxis de scripts, SwiftLint, formato incremental, escenarios aislados de publicación y privacidad del paquete, integridad del grafo de Core AI y pruebas Swift y Python. La completa añade compilación Release, benchmarks locales, consumo de la demostración oculta y Thread Sanitizer. Ambas configuran las macros de SwiftUI y compilan con concurrencia estricta y advertencias de Swift tratadas como errores. `VENTILADOR_BUILD_JOBS` permite ajustar el paralelismo.

## SwiftLint

Instala la herramienta una vez con `bash Scripts/bootstrap_tools.sh`. El script descarga SwiftLint 0.65.1 desde la release oficial, comprueba un SHA-256 fijo y lo guarda en la caché local de desarrollo. No requiere Homebrew ni modifica las dependencias o el ejecutable de la app.

`bash Scripts/check_lint.sh` comprueba todos los Swift de Sources, Tests y Scripts, además de Package.swift. Las 18 reglas de [`.swiftlint.yml`](.swiftlint.yml) se centran en corrección y ciclos de vida: observadores descartados, tareas con errores sin gestionar, conversiones forzadas y condiciones o claves duplicadas. Las infracciones son errores; no se aplica autocorrección. Las comprobaciones habituales funcionan sin red y no descargan herramientas.

`VENTILADOR_TOOLS_DIR` permite cambiar la caché por una ruta absoluta y `SWIFTLINT_BIN` seleccionar otro ejecutable de la misma versión. El script selecciona Xcode completo para que SourceKit utilice una toolchain compatible. La configuración y el procedimiento se basan en la [documentación de SwiftLint](https://github.com/realm/SwiftLint).

## Formato Swift incremental

Usa `swift-format` de la toolchain de Xcode 27; no requiere instalar un formateador con Homebrew. La configuración compartida de [`.swift-format`](.swift-format) establece cuatro espacios y líneas de hasta 120 columnas.

`bash Scripts/check_format.sh` verifica únicamente las políticas, los helpers de presentación y los comandos enumerados en el script. Este alcance inicial forma parte de `check_quality.sh`; no implica que el resto del proyecto ya cumpla el formato. Añade cada helper nuevo a esa lista para mantener la comprobación al ampliar el código.

Para revisar o corregir otros archivos de forma deliberada:

```bash
bash Scripts/check_format.sh Sources/VentiladorMacOS/Views/SensorBrowserQuery.swift
bash Scripts/check_format.sh --fix Sources/VentiladorMacOS/Views/SensorBrowserQuery.swift
bash Scripts/check_format.sh --all
```

`--fix` modifica solo los archivos seleccionados y vuelve a comprobarlos. `--all` permite auditar toda la deuda de formato sin reescribir archivos; evita aplicar `--fix --all` en cambios funcionales. Las rutas relativas parten de la raíz del repositorio, incluso si ejecutas el script desde otro directorio. Si tienes varias versiones de Xcode, selecciona la misma toolchain con `DEVELOPER_DIR` para obtener resultados consistentes.

## Medir con Instruments

`bash Scripts/profile_preview.sh` compila Release y graba 12 segundos con Time Profiler en el panel de sensores. Usa exclusivamente `--ui-preview`, con datos sintéticos y sin sesión de control SMC. Las capturas se guardan en un directorio privado temporal junto a la tabla de contenidos y los eventos de posibles bloqueos.

La comprobación de calidad incluye seis fixtures de este script que no lanzan la app. El perfilador valida la finalización de la captura exportada, incluido el caso en que xctrace devuelve 54 después de alcanzar el límite de tiempo; una interrupción o salida anticipada conserva su condición de error.

```bash
bash Scripts/profile_preview.sh --template SwiftUI --view history --seconds 20
bash Scripts/profile_preview.sh --binary /ruta/al/binario/Release/VentiladorMacOS --output /tmp/mi-captura-nueva
```

También se admite la plantilla `Swift Concurrency`. `--output` exige un directorio nuevo; las capturas anteriores no se reemplazan. Abre `preview.trace` en Instruments para inspeccionar pilas, actualizaciones de vistas y actividad de tareas. Las trazas contienen metadatos locales del equipo y, por defecto, se guardan fuera del repositorio; el script no las sube. La metodología sigue la [guía de rendimiento SwiftUI de Apple](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance).

Compara algoritmos con `bash test_stability.sh performance`. Los benchmarks usan entradas deterministas, equivalencia con una referencia y mediana de cinco ensayos medidos después del calentamiento. No conviertas una mejora de una función aislada en una afirmación de aceleración de toda la app.

## Analizar un historial guardado

`python3 Scripts/analyze_thermal_history.py --history /ruta/al/thermal_history.csv` produce JSON agregado de los últimos 30 días sin iniciar la app ni modificar datos. `--now` acepta una fecha ISO 8601 con zona para repetir el análisis y `--output` exige un archivo nuevo. El CSV está limitado a 32 MiB; los huecos superiores a 90 segundos no se interpretan como tiempo observado. La salida distingue estadísticas por filas y por duración. No reentrena modelos ni inventa las entradas neuronales ausentes; tampoco establece resultados de refrigeración o ruido para RPM hipotéticas.
