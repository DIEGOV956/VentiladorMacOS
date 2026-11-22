# Estado de localización

La versión 7.2.0 añade traducción inglesa a la evaluación de predicciones, informes locales, comparación de Core AI y revisión de solicitudes externas. Los otros seis idiomas conservan el fallback inglés. Los títulos de la extensión WidgetKit y las acciones del sistema usan recursos localizables nativos; su revisión completa en los ocho idiomas queda pendiente. El resumen de métricas se genera en español o inglés según el idioma de la interfaz.

La mejora del 8 de noviembre de 2026 presenta el horizonte de la predicción como «Ventana de %ds», con traducción inglesa y fallback inglés para los otros seis idiomas. Sustituye la etiqueta de tiempo aproximado al pico: la duración media de las observaciones históricas no mide cuándo ocurrirá un pico futuro.

La revisión del aprendizaje del 31 de octubre de 2026 distingue el progreso de muestras, el RMSE acumulado y la confianza ajustada por error. Las tres cadenas nuevas tienen traducción inglesa y conservan el fallback habitual para los otros idiomas. El texto de ayuda aclara que la confianza es orientativa y no una probabilidad de acierto.

La revisión de ingeniería del 15 de octubre de 2026 añade traducción al inglés para los cuatro errores de transferencia de actualizaciones, incluido el tamaño recibido distinto al anunciado. Español conserva las cadenas fuente; los otros seis idiomas usan el fallback inglés existente para estos mensajes. La auditoría histórica siguiente mantiene su alcance de la versión 6.5.1.

Auditoría de Ventilador macOS **6.5.1**, revisada el **12 de octubre de 2026** sobre cadenas literales que llaman a `.localized`.

| Idioma | Seleccionable | Cobertura directa auditada |
|---|---:|---:|
| Español | Sí | 329 de 329 (100 %); idioma fuente |
| Inglés | Sí | 292 de 329 (88,8 %) |
| Chino simplificado | Sí | 109 de 329 (33,1 %) |
| Francés | Sí | 109 de 329 (33,1 %) |
| Alemán | Sí | 108 de 329 (32,8 %) |
| Portugués | Sí | 108 de 329 (32,8 %) |
| Italiano | Sí | 109 de 329 (33,1 %) |
| Japonés | Sí | 109 de 329 (33,1 %) |

La selección **Automático** sigue el idioma principal de macOS y usa inglés cuando el sistema no pertenece a la lista.

## Fallback

- Español usa la propia clave fuente si no requiere corrección.
- Los demás idiomas consultan su diccionario y después inglés.
- Si tampoco existe una entrada inglesa, se muestra la clave española.

Esto evita textos vacíos, pero puede producir una interfaz parcialmente mixta. Por esa razón el proyecto no debe anunciar todavía ocho traducciones completas.

## Criterio para declarar un idioma completo

1. Cobertura del 100 % de las cadenas visibles auditables.
2. Revisión humana de términos térmicos, accesibilidad y formatos.
3. Prueba visual de truncamiento en las vistas principales.
4. Prueba funcional del selector y del fallback.

Las cifras cuentan las claves literales únicas que llaman a `.localized` y su intersección con cada diccionario. Pueden cambiar al añadir interfaz; deben recalcularse antes de cada publicación.
