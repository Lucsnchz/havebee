# Spec: trabajo de noche, carrera entre IAs y revisor automático

Estado: **aprobado** (22/12/2026), con V1 y V2 como se recomendaba. Sale en la 0.4.0: la 0.3.0 queda como está, para que la pruebes sin nada nuevo encima.

## 1. Objetivo

Que Havebee haga trabajar a los agentes entre sí, y no solo te los muestre juntos:
- **Trabajo de noche:** dejás una lista de tareas y a la mañana están hechas.
- **Carrera:** el mismo pedido a dos o tres IAs, y te quedás con el mejor resultado.
- **Revisor automático:** cuando una IA termina, otra revisa lo que hizo y se lo devuelve.

## 2. Cómo se usa

### 2.1 Trabajo de noche

1. En el Inicio, «Trabajo de noche» abre la lista. Cada tarea lleva el pedido, el proyecto y la IA (Claude, Codex o Grok), con la misma hoja de «Nueva sesión con un pedido». Se ordenan arrastrando.
2. «Empezar» las hace **de a una**. Cada una va en su propia rama y su propia copia del proyecto, así no se pisan entre ellas ni con lo tuyo.
3. A la mañana, el Inicio muestra «Lo de anoche»: qué se hizo, qué quedó trabado y por qué, los archivos que cambió cada una y cuánto límite se usó. Desde ahí ves los cambios o le contestás a la IA.

| Si pasa esto… | Havebee hace esto |
|---|---|
| La IA pide permiso o te pregunta algo | No contesta por vos. La tarea queda esperándote y sigue la próxima |
| La IA nunca trabajó en ese proyecto | Claude y Codex preguntan primero si confiás en la carpeta. Se avisa antes de empezar; si igual empieza, la tarea queda esperándote |
| Claude llega al límite | Esa tarea espera y sigue sola cuando se libera. Las que faltan empiezan con la otra IA, si lo marcaste |
| Usaste el 80 % del límite semanal | No empieza más tareas, así no te levantás sin límite. El número se cambia |
| No se sabe cuándo se libera el límite | Espera hasta 12 horas desde que empezó la noche |
| La IA se queda callada sin decir que terminó (al despertar la Mac, por ejemplo) | No la da por lista. Si en 10 minutos no sigue, queda esperándote y sigue la próxima |
| La frenás vos, o no se le puede escribir que siga | Queda esperándote, nunca como lista |
| Una tarea lleva 2 horas | La frena y sigue con la próxima. No se pierde lo hecho |
| Se cierra Havebee | Con «Que sigan trabajando sin Havebee» prendido, termina la que está en curso. Las demás esperan a que la abras |
| La Mac se quiere dormir | No la deja mientras haya tareas, si está enchufada. Con batería no empieza ninguna |

**Nunca** sube código, junta ramas ni borra nada: eso lo decidís vos a la mañana.

### 2.2 Carrera

1. «Nueva carrera…» usa la misma hoja, y marcás dos o tres IAs. También puede ser la misma con dos modelos.
2. Todas arrancan del mismo commit, cada una en su copia, y trabajan a la vez.
3. Se comparan lado a lado: cuánto tardó cada una, qué archivos tocó y los cambios. Si elegís un comando (`php artisan test`, por ejemplo), Havebee lo corre en cada copia y dice cuál pasa.
4. «Quedarme con esta» deja esa rama lista para seguir. Las otras se archivan. Sus copias se borran solo si lo confirmás, con el mismo cuidado que hoy al quitar una rama.

### 2.3 Revisor automático

- Se prende **por proyecto**, en su Resumen: «Que otra IA revise al terminar». Viene apagado.
- Cuando la IA termina un pedido **y cambió archivos**, la otra lee los cambios en solo lectura, en una pestaña a la vista.
- Si encontró algo, se lo manda a la primera para que lo corrija. **Una sola vuelta por pedido**, para que no queden discutiendo entre ellas y gastando tu límite.
- Si la primera te había preguntado algo, no se le manda nada: ves lo que encontró el revisor y decidís vos.
- La tarjeta lo resume: «Codex encontró 2 cosas, ya atendidas». No dice «corregidas» porque la primera puede contestar que algo no era un error.
- Revisa lo que cambió en la carpeta desde que empezó el pedido. Si ahí también tocaste algo vos u otra sesión, puede entrar en la revisión: se le avisa a las dos IAs.
- Si la cortás, no se revisa a medias: se revisa cuando termine, junto con lo que le pidas después.
- Se puede usar también en el trabajo de noche: la tarea termina cuando terminan de revisarla.
- En una carrera no se usa: ahí cada IA ya compite con la otra.

## 3. Por dentro

- **Ya existe:** crear la rama con su copia y su primer pedido, saber si una IA trabaja, terminó, pide permiso o está en pausa por el límite, leer cuánto límite queda, la segunda opinión en solo lectura, contestar a una sesión y quitar una rama con sus controles.
- **La pieza nueva es el «encargo»:** un pedido, dónde se hace y cómo terminó. El trabajo de noche los corre en fila, la carrera a la vez, y el revisor se engancha al terminar los de la noche.
- **Las reglas** (qué sigue, cuándo frenar) son funciones puras en HiveCore, con pruebas y un reloj falso: una noche entera se prueba en segundos.
- **Se guarda en esta Mac** y no se sincroniza con la cuenta. Si Havebee se cae, al abrir sabe en qué tarea iba y no repite ninguna.
- **Terminada es la que lo dijo:** quedarse quieta, cortarse, que la frenes o que se libere el límite no cuentan como terminar.
- **El tope semanal** solo actúa con las IAs que dicen cuánto usaste. Grok no lo dice: la hoja lo avisa.
- **Gemini queda afuera:** no avisa cuándo termina ni cuándo pide permiso.
- **Lo que escribe el revisor** le llega a la otra IA marcado como revisión, no como si lo hubieras escrito vos, y no le cambia los permisos.

## 4. Decisiones

| # | Decisión | Opciones |
|---|---|---|
| V1 | Permisos de noche | **La IA resuelve lo seguro con su propio control automático, y lo dudoso te espera (recomendado).** Solo editar archivos: más cerrado, pero se traba en el primer comando, también al correr los tests |
| V2 | Qué hace el revisor con lo que encuentra | **Se lo manda solo, una vuelta (recomendado).** Te lo muestra y lo mandás vos |

«Saltear todos los permisos» no se ofrece, como hoy.

## 5. Etapas

| Etapa | Qué | Se acepta si |
|---|---|---|
| 1 | El encargo y la lista de noche, sin pantalla | Una noche simulada con límite, permiso, tarea eterna, caída y Mac dormida termina como dice la tabla, sin repetir ni saltear tareas |
| 2 | La pantalla de la lista y «Lo de anoche» | Capturas en los dos idiomas, en claro y en oscuro |
| 3 | Una prueba corta con Claude y Codex de verdad, en un proyecto de prueba | Tres tareas chicas terminan solas. Gasta un poco de tu límite: te aviso antes |
| 4 | La carrera | Los dos resultados salen del mismo commit y elegir uno no toca los demás sin confirmar |
| 5 | El revisor | Nunca hace más de una vuelta, no contesta una pregunta que era para vos y el revisor no puede cambiar archivos |
| 6 | Revisión independiente de todo, y la 0.4.0 armada para que la pruebes | Sin hallazgos graves abiertos |

Al 23/12/2026 están todas. La revisión independiente de la 6 encontró 26 cosas, 10 graves, todas atendidas y casi todas con su prueba.

La 3, con Claude Code 2.1.357 y Codex 0.179.0, sin nada para corregir:
- **De noche, Claude:** hizo el cambio y cerró con una pregunta. Quedó como «te pregunta algo», no como terminada. Codex revisó y no encontró nada.
- **De noche, Codex:** cambió un nombre que rompía las pruebas. Claude lo encontró, Codex lo corrigió, y no hubo una segunda vuelta.
- **Carrera:** los dos hicieron la función con su prueba, cada uno en su copia, y el comando de las pruebas pasó en los dos.

No se probó con IAs de verdad qué pasa al llegar al límite ni una noche entera: eso está solo en las pruebas simuladas.

## 6. Riesgos

- **Gastar el límite sin querer.** Por eso el tope semanal, una tarea a la vez, una sola vuelta del revisor, y que la carrera y el revisor digan que gastan de las dos IAs.
- **Una IA suelta de noche.** Trabaja en una copia aparte y Havebee no sube nada. Pero un comando que ella corra puede tocar cosas de afuera de esa copia, como la base de datos local. La hoja lo dice antes de empezar.
- **Disco.** Cada tarea es una copia del proyecto. «Lo de anoche» ofrece quitar las que no uses.
