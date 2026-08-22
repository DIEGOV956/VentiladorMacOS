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
4. Compila con macOS 27, SDK 27, Apple Swift 6.4 y modo de lenguaje Swift 6.
5. Ejecuta `swift test` y `./test_stability.sh standard`.
6. Si cambias texto visible, actualiza el diccionario y la auditoría de [LOCALIZATION.md](LOCALIZATION.md).
7. Explica los riesgos y la verificación en el pull request.

Los cambios que amplíen privilegios, escriban nuevas claves SMC o reduzcan un fail-safe deben incluir una justificación de seguridad y una ruta de rollback a Automático.
