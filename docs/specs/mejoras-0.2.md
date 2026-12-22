# Spec: mejoras de uso, avisos y diseño

Estado: **hecho** (22/12/2026), sale con la 0.2.0; aprobado el 21/12/2026 («lo hagas todo todo completo»). Falta probar a mano lo que depende de los agentes de verdad (los siete pasos de la decisión 4, entre otras cosas). Sale de una revisión de toda la app: seis miradas (arrastre, diseño, terminal, IAs, errores y otras apps) y tres revisores que intentaron refutar cada hallazgo. Subir a GitHub y publicar la versión se pregunta aparte.

## 1. Objetivo

1. Que las pestañas de las terminales se ordenen arrastrando, con mouse o trackpad.
2. Que lo que dice Havebee de cada agente sea cierto, y que avise cuando algo te necesita o se corta.
3. Que el Inicio alcance para seguir y contestar a varios agentes.
4. Que se vea más prolija y actual, sin perder los nombres de los botones.
5. Ver dos sesiones a la vez, empezar una tarea con el pedido ya escrito y comentar un diff.

## 2. Reglas para todos los cambios

- macOS 14 como mínimo. Lo nuevo de 26 y 27 va con `#available` y una alternativa.
- Textos en español rioplatense, cortos y sin jerga. Todo control tiene ayuda y etiqueta de accesibilidad.
- «Reducir movimiento» se respeta siempre. Nada anima sin parar, salvo el aro de «Trabajando», que ya existe.
- Nada que pase por detrás abre una alerta en el medio, cambia de pantalla ni se lleva el teclado. Eso queda para lo que acabás de pedir vos.
- Un cambio por commit, con sus tests. El JSON guardado por versiones anteriores se sigue leyendo.
- `docs/README.es.md` se actualiza en el mismo commit que cambia lo que describe.

## 3. Qué se hace

### Paquete 1: pestañas

| # | Qué | Cómo |
|---|---|---|
| P1 | Arrastrar una pestaña a cualquier lugar, también entre las de otra rama | `Session.tabOrder` (número opcional). `ProjectTabs.make` es la única fuente del orden, así ⌘1…⌘9 lo siguen. Mover cambia solo el número de esa pestaña; una sesión nueva toma el último más 1. Si dos números se repiten o ya no hay lugar entre ellos, se renumera. Gesto propio que arranca a los 5 puntos, no el arrastre del sistema |
| P2 | El árbol y las pestañas se siguen | Mover una pestaña reordena su rama en el árbol, y ordenar en el árbol acomoda las pestañas de esa rama. «Volver al orden por rama» en el menú |
| P3 | El orden viaja con la cuenta | Campo `session/<id>/tab`. Una versión anterior no lo borra |
| P4 | La rueda del mouse mueve la tira | Se distingue del trackpad por la fase del gesto, con un paso mínimo (macOS manda 0,1 en un paso lento) |
| P5 | Se nota que hay más pestañas | Difuminado en el borde y un botón con la lista de todas, que avisa si una escondida te espera |
| P6 | Clic con la rueda cierra; botones laterales pasan de sesión | Las mismas acciones que ⌘W y ⇧⌘[ / ⇧⌘], solo en la ventana principal |
| P7 | «Mover a la izquierda», «a la derecha» y «Poner primera» | Reemplazan a «Subir» y «Bajar» solo en las pestañas, con ⌥⇧⌘← y ⌥⇧⌘→ y como acciones de accesibilidad |
| P8 | La rama una vez por tramo | Con más de una rama, una etiqueta al principio de cada tramo seguido de la misma rama, y el título gana ese lugar |

### Paquete 2: estados y avisos

| # | Qué | Cómo |
|---|---|---|
| A1 | Codex pide permiso: «Necesita permiso» y aviso | Leer la señal OSC 7501 que ya manda (`blocked`/`permission`). SwiftTerm la entrega en `programStatusChanged` |
| A2 | Codex se corta por un error: se avisa | La misma señal, `error` |
| A3 | Claude llega al límite: «En pausa», con la hora en que se libera | Estado propio, con reloj y sin alarma. No dice que sigue solo si faltan más de 24 h. Se conserva el trabajo pendiente |
| A4 | Otros cortes (servicio caído, sesión vencida): «Se cortó», en rojo, con qué hacer | Estado propio. Se puede responder desde el aviso |
| A5 | El límite se liberó y Claude espera un Enter: se avisa | `quota_auto_resume_stale` y `quota_auto_resume_disabled` |
| A6 | Aviso único al pasar el 90 % de un límite | Una vez por ventana |
| A7 | Un agente se cierra solo: aviso, marca y rojo | Solo si estaba trabajando o te esperaba, y no lo detuviste vos |
| A8 | «Detener» corta a uno colgado | «Deteniendo…» y corte con un plazo que le permita guardar. Detener y Reiniciar seguidos, en cualquier orden, terminan bien |
| A9 | Una rama nueva termina de prepararse: no te saca de donde estás | Si seguís en esa rama, abre. Si no, lanza la sesión de fondo, la marca y avisa |
| A10 | Un agente cambia de rama: franja en su sesión en lugar de una alerta | Con «Mover las sesiones» y «Dejar así» |

### Paquete 3: actualización y arreglos

| # | Qué | Cómo |
|---|---|---|
| R1 | «Versión lista» al pie del riel y del árbol | Al tocarlo dice qué se corta y qué vuelve: «Reiniciar ahora», «Cuando nadie esté trabajando», «Al cerrar». «Buscar actualizaciones…» pasa a «Instalar y reiniciar» |
| R2 | El Historial no salta mientras leés | Baja solo si ya estabas al final. Si no, «↓ 2 mensajes nuevos» |
| R3 | Codex no acumula memoria | El recorte copia en vez de correr el inicio, y se deja de guardar cuando ya arrancó |
| R4 | La rueda avanza tres renglones por paso | Primero sube a 1 y después multiplica. No cambia en programas que toman el mouse. «Velocidad de la rueda» en Ajustes |
| R5 | La barra de desplazamiento aparece al acercar el puntero | Sin ocupar ancho del texto |
| R6 | La carpeta de una Terminal se sabe aunque el shell no avise | `proc_pidinfo` como respaldo |
| R7 | Si git falla, se dice | Rama, sin rama y error son tres respuestas distintas. Se conserva la última rama y aparece una franja |

### Paquete 4: Inicio y tarjetas

| # | Qué | Cómo |
|---|---|---|
| I1 | Qué está haciendo cada agente | «Editando Order.php», «Corriendo php artisan test». Sin los pasos de los subagentes, como mucho un cambio por segundo |
| I2 | El Inicio usa todo el ancho | Hasta cinco columnas, tarjeta compacta, el permiso con más peso |
| I3 | «Quedaron a medias» | Las sesiones con trabajo pendiente después de reiniciar, con «Retomar las 3». Dice que cada una gasta del límite |
| I4 | Leer la respuesta entera y contestar desde la tarjeta | Usa `ReplySender`. Nunca con un permiso pendiente |
| I5 | Respuestas guardadas y mandar a varias | Antes de mandar muestra a quiénes va |
| I6 | Modelo, esfuerzo, contexto y líneas cambiadas | Lo que Claude ya entrega. Si falta el dato, no se muestra |
| I7 | La ayuda de las pestañas y del riel dice qué pasa | Estado, qué hace o qué pide |

### Paquete 5: diseño

| # | Qué | Cómo |
|---|---|---|
| D1 | «Abierto» y «trabajando» dejan de compartir color | Lo elegido va en gris claro, igual de marcado. El color queda para los estados |
| D2 | Barra de arriba sin repetidos, **con nombres** | Ver la decisión 1 |
| D3 | Una escala de letra | Nada debajo de 11 puntos y todo desde `HiveFont`, con un test que lo cuida. Títulos de sección sin mayúsculas sostenidas |
| D4 | La terminal y sus barras como una superficie | Menos líneas y tonos. Si el tema de la terminal no coincide con el de la app, queda como hoy |
| D5 | Cartelito inmediato en el riel | Nombre y estado, sin tapar clics |
| D6 | Una sola pieza para lo que flota | Vidrio en macOS 26 o más, el material de hoy antes. El aviso de deshacer sigue oscuro |
| D7 | Arrastrar un proyecto a los fijados lo fija | Con el gesto propio de las pestañas. Sacarlo de ahí lo desfija |

### Paquete 6: terminal

| # | Qué | Cómo |
|---|---|---|
| T1 | «Ir al final», con aviso de salida nueva | Solo si subiste |
| T2 | Tus pedidos: lista en el Historial | Una línea y la hora de cada uno, y te lleva a ese momento. Sin ⌘↑ / ⌘↓ en la terminal: ver la decisión 6 |
| T3 | Una Terminal avisa cuando termina algo largo | Más de 10 segundos y sin que la mires. Dice «falló» solo si se sabe el código de salida |
| T4 | La pestaña dice qué corre | La línea del comando, no «node». Un nombre puesto a mano gana |
| T5 | Un programa que toma el mouse: aviso de ⇧ para seleccionar | Una vez. No para los agentes en pantalla completa |
| T6 | Dos sesiones, una al lado de la otra | ⌘D, ⌥clic o «Ver al lado». Una manda en la barra, y se nota cuál tiene el teclado. Las dos cuentan como vistas |

### Paquete 7: trabajar con las IAs

| # | Qué | Cómo |
|---|---|---|
| W1 | Empezar con el pedido escrito, modelo, esfuerzo y permisos | En «Nueva rama» y en una hoja de «Nueva sesión». Se guarda en la rama hasta que termina la preparación. El **+** sigue abriendo sin preguntar |
| W2 | «Pedir segunda opinión» a la otra IA | Sesión nueva en la misma rama, con el resumen de la charla y en solo lectura |
| W3 | Comentar líneas del diff y mandarlas | Un solo mensaje, y elegís a qué sesión |
| W4 | «Ya está en main» y «Terminar rama…» | Contra `origin/main` ya traído. No marca una rama sin commits. Con squash dice que no lo pudo comprobar |
| W5 | Permitir o rechazar desde la tarjeta | Solo Claude, solo «una vez», con el comando completo a la vista. Ver la decisión 4 |
| W6 | Codex sin la advertencia de opciones viejas | Solo lo que se pueda cambiar sin escribir en `~/.codex`. Ver la decisión 7 |

## 4. Decisiones tomadas

1. **La barra de arriba conserva los nombres.** La revisión propuso una sola barra de íconos. El 16/10/2026 se pidió lo contrario («puros íconos» quedaba feo), así que se sacan los repetidos (dos lupas llamadas «Buscar», el ícono del proyecto dos veces, el estado que ya está en la pestaña) y se agrupa el resto.
2. **Las pestañas se mezclan entre ramas.** «Ponerla primera» no sirve si el orden queda preso de la rama. Por eso la etiqueta de rama es por tramo.
3. **Havebee no trae cambios de git sola.** W4 usa lo último que trajiste. Traer en segundo plano puede pedir claves.
4. **Permitir desde la tarjeta viene apagado** (hecho el 22/12/2026). Está en Ajustes › Avisos hasta probarlo con Claude real. Apagado, Claude arranca con los mismos hooks de antes y Havebee no escucha nada.
   - **Cómo funciona.** Las sesiones de Claude que abras o reinicies después de prenderlo llevan un segundo hook de `PermissionRequest`. Le pasa el pedido a Havebee por un socket y espera ahí hasta 590 segundos (Claude lo corta a los 600). La respuesta vuelve por esa misma conexión: no hay archivos donde otro programa pueda dejar una de antemano. Cada pedido tiene un identificador al azar, y el hook solo entiende «permitir» o «rechazar» el suyo. Nunca cambia el comando ni guarda una regla.
   - **Ante la duda, la terminal.** Si Havebee está cerrada, el hook termina en el momento; si está colgada, a los 3 segundos; si se cierra mientras espera, también termina. Si la Mac no tiene lugar para otra conexión, ese pedido queda en la terminal, los que ya esperaban siguen igual y a los 2 segundos vuelve a recibir. Terminar sin escribir nada es «sin decisión» según la documentación, y Claude sigue como siempre. Si abrís la sesión, volvés a la app con ella delante o escribís ahí, Havebee suelta el pedido y se contesta en la terminal. Lo mismo con las preguntas, los planes, lo que pasa de 10.000 letras o 400 renglones y lo que venció.
   - **Con varios pedidos a la vez.** Cada subagente pide lo suyo. La tarjeta los cuenta todos («1 de 2»), también los que van en la terminal, y al contestar uno la sesión sigue en «Necesita permiso» con el que falta. Si contestás con el teclado en la terminal, Havebee da por atendido lo que había: el diálogo que sigue lo tenés delante.
   - **Contra los accidentes.** Los botones no toman el teclado, no andan hasta que la tarjeta lleva medio segundo quieta en una ventana activa, y no cuentan el segundo clic de un doble clic. «Permitir una vez» espera a que todo el pedido haya estado a la vista; saltar al final no alcanza. Los caracteres invisibles o que dan vuelta el texto se muestran con su código. «Responder a varias» no contesta permisos.
   - **Qué no protege.** Un programa que ya corre con tu usuario puede reemplazar el socket, los ajustes o a Claude mismo, y también mostrarte un pedido inventado (contestarlo no le permite nada a Claude). Las letras de otro alfabeto que se parecen a las nuestras no se marcan. Y el comando que ves no dice qué hace por dentro un script que ya está en el disco.
   - **Qué no dice la documentación.** Que el hook corra a la par del diálogo está escrito para los programas que usan a Claude por dentro, no para la terminal. En la terminal se vio con Claude Code 2.1.354 contra un servidor de prueba: el diálogo estaba a la vista mientras el hook esperaba, y se cerró cuando el hook permitió. Tampoco dice qué pasa con el hook si contestás en la terminal: Havebee aguanta las dos cosas, que lo corte o que lo deje esperando. Y si alguna versión esperara al hook antes de mostrar el diálogo, abrir la sesión lo suelta y el diálogo aparece ahí.
   - **Cómo probarlo con Claude real** (falta: se probó el hook de verdad, pero con pedidos inventados). Prendé el ajuste, abrí una sesión de Claude en un proyecto de prueba y volvé al Inicio después de cada pedido.
     1. Pedile «corré `touch prueba.txt`». La tarjeta tiene que mostrar el comando entero. «Permitir una vez»: el archivo aparece y la sesión sigue trabajando.
     2. Pedile otro `touch`. Tiene que volver a preguntar. «Rechazar»: no se crea, y Claude lo cuenta.
     3. Pedile otro y, cuando la tarjeta lo muestre, abrí la sesión. El diálogo tiene que estar ahí y contestarse con el teclado sin demora. Al volver al Inicio, la tarjeta ya no ofrece nada.
     4. Pedile un comando de más de 20 renglones: «Permitir una vez» no anda hasta que lo recorras.
     5. Pedile un plan, y que te haga una pregunta: la tarjeta avisa, sin botones.
     6. Con un permiso esperando, apagá el ajuste: los botones se van y se contesta en la terminal.
     7. Prendelo de nuevo y pedile dos subagentes a la vez, cada uno con un `touch` distinto. La tarjeta dice «1 de 2»; al contestar uno queda el otro, y recién con el segundo pasa a «Trabajando».

     Si en el paso 3 el diálogo no aparece, o en el 1 el comando no corre, dejalo apagado y avisá.
5. **El gasto en dólares no se muestra.** Es una estimación a precio de lista y con suscripción confunde.
6. **La terminal no tiene ⌘↑ / ⌘↓ para ir de pedido en pedido** (22/12/2026). Se probó poner la marca `133;P;k=i` al mandar Enter, con Claude Code 2.1.354 y Codex 0.179.0 contra un servidor de prueba. No mueve el cursor ni cambia lo que dibujan, pero no se queda en el pedido. En Claude, si cambia el tamaño de la ventana con el pedido a la vista, terminó hasta 20 renglones más arriba, en medio de otra respuesta. En Codex queda siempre en su cuadro de escritura. Para volver a un pedido está el Historial. `TerminalPromptMarkTests` muestra los dos casos.
7. **Codex arranca sin la advertencia, y casi todos los `-c` quedan** (22/12/2026). La advertencia de cada arranque no era por las opciones viejas: era que con cualquier `-c` Codex no usa su servidor compartido. Con `--no-daemon` dice lo mismo sin advertir, y el aviso de fin de turno y la señal de estado llegan igual (probado con Codex 0.179.0, una carpeta propia en lugar de `~/.codex` y un servidor de prueba). Va solo si `codex --version` contesta 0.156 o más: con una opción que no conoce, Codex no arranca. `--no-alt-screen` reemplaza a su `-c`. Los demás no tienen opción propia y quedan; por qué, en `MEJORAS.md`. Si elegís el esfuerzo al crear una sesión, Codex todavía advierte esa vez.

## 5. Fuera de alcance

- Que las sesiones sobrevivan a cerrar Havebee (idea 1 de `MEJORAS.md`): pediste no arrancarla todavía.
- Un chat propio que reemplace la terminal, y reordenar proyectos por avisos.

## 6. Orden y aceptación

| Tanda | Paquetes | Se acepta si |
|---|---|---|
| 1 | Pestañas · Estados y avisos · Actualización y arreglos | Cada punto con su test. Pasa toda la suite |
| 2 | Inicio · Diseño · Terminal T1 a T5 | Ídem, y capturas en claro y oscuro revisadas |
| 3 | T6 · W1, W2 y W4 · W3 | Ídem |
| 4 | D2 · W5 · W6 | Ídem. W5 probado contra un servidor falso (se hizo con el hook de verdad y pedidos inventados; lo que falta, en la decisión 4) |
| Final | Revisión de todo junto, guía y notas de la versión | Cero advertencias, suite completa y app armada |
