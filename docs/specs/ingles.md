# Spec: Havebee en inglés y en español

Estado: **hecho** (22/12/2026), sale con la 0.3.0; aprobado el mismo día, con I1 e I2 como se recomendaba.

## 1. Objetivo

Que quien no habla español pueda usar Havebee. La web ya está en inglés, pero la app viene solo en español.

## 2. Cómo se ve

- **Una Mac en español** la ve en español, igual que hoy. **Cualquier otra**, en inglés.
- **Ajustes › General › Idioma:** «Como la Mac», «Español» o «English». Se aplica al reiniciar Havebee, y ahí mismo hay un botón para reiniciar que avisa si algo se corta.
- **Se traduce todo lo que dice Havebee:** pantallas, menús, avisos, errores, la bienvenida, las fechas y los textos de permisos de macOS.
- **No se traduce lo tuyo:** nombres de proyectos, ramas y sesiones, lo que escribís y lo que contestan los agentes.
- **Lo que Havebee les escribe a los agentes** (por ejemplo, para resolver un conflicto) va en el idioma de la app, así te contestan en el tuyo.

## 3. Por dentro

- **Cuánto es:** unos 1.400 textos distintos, cerca de 10.000 palabras. Más de 400 llevan datos adentro («3 sesiones en “main”»).
- **La clave es el texto en español**, que queda en el código como hoy. El inglés va en un archivo aparte (`en.lproj/Localizable.strings`). Lo que no tiene traducción se ve en español, no vacío.
- **Los 437 textos que están directo en una vista** se traducen solos con ese archivo. Los demás pasan por `String(localized:)`, uno por uno.
- **Singular y plural:** cada idioma con sus reglas, no pegando una «s».
- **Comparaciones:** nada puede decidir según un texto que se muestra. Se revisa y se cambia donde pase.
- **Ensayado el 22/12/2026** con una app mínima: es-AR y es-ES en español; en-US, de-DE y pt-BR en inglés.

## 4. Decisiones

| # | Decisión | Opciones |
|---|---|---|
| I1 | Qué ven las Mac en otros idiomas | **Inglés (recomendado).** Español, como hoy |
| I2 | Qué versión lo trae | **La 0.3.0, con la app entera traducida (recomendado).** De a partes, con pantallas mezcladas |

## 5. Etapas

| Etapa | Qué | Se acepta si |
|---|---|---|
| 1 | El mecanismo, el ajuste y los controles automáticos | Un test falla si aparece un texto sin traducir, una traducción que sobra o un dato que falta («%@») |
| 2 | HiveCore: estados, errores, historial, textos para los agentes | Las pruebas de hoy siguen pasando en español, y las de texto corren también en inglés |
| 3 | HiveKit: pantallas, menús, avisos y Ajustes | Capturas de cada pantalla en inglés, en claro y oscuro, sin textos cortados |
| 4 | Lectura completa en inglés, con las mismas palabras que Claude Code y GitHub usan para lo mismo | Una segunda revisión, independiente, de todas las traducciones |

## 6. Fuera de este plan
- Otros idiomas. El mecanismo queda listo para sumarlos.
- Traducir la guía larga (`docs/README.es.md`). El README en inglés ya existe y se completa.
