# Estado de localización

Auditoría de Ventilador macOS **3.3.4**, revisada el **21 de agosto de 2026** sobre cadenas literales que llaman a `.localized`.

| Idioma | Seleccionable | Cobertura directa auditada |
|---|---:|---:|
| Español | Sí | Idioma fuente; las cadenas sin sustitución ya están en español |
| Inglés | Sí | Interfaz principal y funciones nuevas cubiertas; auditoría cuantitativa completa pendiente |
| Chino simplificado | Sí | 102 de 234 (43,6 %) |
| Francés | Sí | 101 de 234 (43,2 %) |
| Alemán | Sí | 101 de 234 (43,2 %) |
| Portugués | Sí | 101 de 234 (43,2 %) |
| Italiano | Sí | 102 de 234 (43,6 %) |
| Japonés | Sí | 102 de 234 (43,6 %) |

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

Las cifras pueden cambiar al añadir interfaz; deben recalcularse antes de cada publicación.
