# Estado de localización

Ventilador macOS **8.6.0** ofrece español, inglés, chino simplificado, francés, alemán, portugués, italiano y japonés.

Español es el idioma fuente. Inglés cubre la interfaz principal y funciones como la evaluación de predicciones, los informes locales, el diagnóstico y el recorrido de bienvenida. Los otros seis idiomas tienen cobertura parcial. El resumen de métricas se genera en español o inglés según el idioma de la interfaz.

La extensión WidgetKit y las acciones del sistema usan recursos localizables nativos. Su revisión visual completa en los ocho idiomas está pendiente.

La selección **Automático** sigue el idioma principal de macOS y usa inglés cuando el sistema no pertenece a la lista.

## Idioma de respaldo

- Español usa la propia clave fuente si no requiere corrección.
- Los demás idiomas consultan su diccionario y después inglés.
- Si tampoco existe una entrada inglesa, se muestra la clave española.

Esto evita textos vacíos, pero puede producir una interfaz parcialmente mixta. Por esa razón el proyecto no debe anunciar todavía ocho traducciones completas.

## Criterio para declarar un idioma completo

1. Cobertura del 100 % de las cadenas visibles auditables.
2. Revisión humana de términos térmicos, accesibilidad y formatos.
3. Prueba visual de truncamiento en las vistas principales.
4. Prueba funcional del selector y del fallback.

La revisión estática compara las claves literales únicas que llaman a `.localized` con cada diccionario. La evaluación visual y funcional debe hacerse sobre la compilación que se va a publicar.
