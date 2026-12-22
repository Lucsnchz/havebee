# Spec: Sincronización con la cuenta (C5)

Estado: **aprobado** (23/11/2026), con D-S1, D-S2 y D-S3 como se recomendaba.
- **S1 hecho:** el motor está en `ObjectSync`, con 13 tests contra el servidor falso y uno contra el de verdad en local. `havebee-api` ya manda los heads en la lista de cambios.
- **S2 hecho:** proyectos y ajustes, con tests de dos computadoras contra el servidor falso y un remoto de git real, y capturas en claro y oscuro.
- **S3 hecho:** historial y conversaciones, con tests del motor de archivos y de dos computadoras.
- **S4 hecho:** seguir una sesión en otra computadora, con tests de dos y tres computadoras.
- **S5 hecho:** Ajustes › Cuenta («Qué se guarda», cómo va), el aviso de computadoras nuevas, ocultar iCloud con la cuenta activa y qué pasa al salir.
- **Probado contra el servidor de verdad en local** (23/11/2026): historial, «Seguir acá», ida y vuelta, «Seguir igual», dos que piden a la vez, desmarcar y salir. Pasan los 7 (`StoreLiveServerTests`, con `HAVEBEE_API_URL` y `HAVEBEE_API_LOG`). En el servidor no quedó ningún texto legible de las pruebas.
  - Lo que apareció y se arregló en `havebee-api`: SQLite fallaba con «database is locked» cuando llegaban pedidos a la vez, y PHP descarta pedidos de más de 2 MB si no se sube `post_max_size`.
- **Sigue:** poner el servidor en api.havebee.com (C3) y la prueba con dos Macs de verdad (C6).

Cómo quedó S2:
- **El formato** de los documentos está en `docs/protocolo-cuenta.md`, sección 5.6.
- **Ramas de otra computadora.** Una rama con worktree que llega de otra queda «ausente» acá: la revisión de git no la saca porque falte su carpeta (si no, se borraría en todas). Deja de estar ausente cuando aparece el worktree.
- **Quitar acá es quitar en todas** (confirmado el 23/11/2026). Vale para sesiones, ramas y proyectos. El aviso de confirmación lo dice. Para que un proyecto no aparezca en una sola computadora está «Ocultar en esta computadora».
- **Lo que cambiaste acá se anota antes de juntar** lo que llega, así un cambio de otra computadora nunca pisa uno de acá que todavía no se subió.
- **Copias del estado:** una por hora como mucho, antes de aplicar cambios de otra computadora. Quedan las últimas 10 en la carpeta `backups`. Si se hiciera una por cada cambio que llega, las 10 cubrirían unos pocos minutos.
- **Ajustes:** viajan solo los que elegiste a mano. La primera vez que una computadora se suma gana lo de la cuenta, así sus ajustes de fábrica no pisan los tuyos.
  - Un ajuste nuevo puede llegar antes que la versión que lo conoce: la anterior lo guarda sin usarlo. Al actualizarla, la primera pasada lo toma de ahí, salvo que en esa computadora ya hayas elegido otra cosa (`settingsRead`).
- **El orden de las pestañas** (0.2, `docs/specs/mejoras-0.2.md`, P3) viaja en el campo `tab` de cada sesión, y vale mientras `manualTabs`, del proyecto, sea `true`.
  - Una versión anterior guarda los campos sin usarlos. Al actualizarla, la primera pasada los toma antes de anotar lo de acá: si no, parecería que ahí volviste al orden por rama.
  - Si ordenás en dos computadoras a la vez, gana la última y las dos quedan iguales. Si en una volvés al orden por rama, gana eso.
- **«Qué se guarda»** (decidido el 23/11/2026): cada computadora elige por su lado. Si desmarcás «Historial» o «Conversaciones», se borra de la cuenta lo que esa computadora había guardado; en las computadoras no se toca nada.
- **Al salir de la cuenta** (decidido el 23/11/2026): se quitan de esa computadora las sesiones que viven en otras y el historial que se bajó de ellas. Las sesiones de esa computadora quedan. Si volvés a entrar, se bajan de nuevo.

Cómo quedó S3:
- **El formato** está en `docs/protocolo-cuenta.md`, sección 5.7.
- **Qué sube cada computadora:** el historial de todas las sesiones que viven en ella, archivadas incluidas, y la conversación de las que usaste en los últimos 14 días. Solo la conversación actual de cada sesión, como en la pieza A; lo anterior a cada `/clear` ya está en el historial.
- **Cuándo.** En cada vuelta de la sincronización (cada 15 segundos, o a los 2 segundos de un cambio). Mientras el agente trabaja, su conversación sube como mucho cada 5 minutos, así no se junta una parte por vuelta. Al terminar el turno sube lo que falta.
- **Qué baja:** el historial de las sesiones que viven en otra computadora. Se ve debajo del aviso «En “Mac de la oficina”». Las conversaciones quedan en la cuenta para «Seguir acá» (S4).
- **Se sacan de la cuenta** (y quedan en la computadora) las conversaciones de sesiones sin usar hace 14 días y las de una conversación anterior de la sesión. De una sesión quitada se saca todo.
- **Cuenta llena:** se sacan las conversaciones más viejas de esta computadora y se vuelve a intentar. Las de otra computadora no, para que no se peleen por el lugar. **Servidor lleno:** se frenan las conversaciones; el historial sigue.

Cómo quedó S4:
- **El formato** está en `docs/protocolo-cuenta.md`, sección 5.8.
- **La pantalla.** Una sesión que vive en otra computadora muestra «Seguir acá» arriba de su historial.
  - Mientras espera, dice «Esperando a “Mac de la oficina”…». A los 30 segundos sin respuesta aparecen «Seguir igual» y «Cancelar», con lo que implica seguir igual.
  - Si no se pudo, dice por qué y ofrece «Reintentar».
  - Mientras espera, la sincronización mira cada 3 segundos en lugar de 15.
- **«Seguir acá» usa el mismo exportador e importador que la pieza A.** La otra la corta, sube el paquete y le pasa el lease. Esta lo instala: la rama, el worktree si falta, los cambios sin commitear y la conversación con las rutas de acá. Si estaba trabajando, sigue sola. Se abre si la estabas mirando; si no, cuando la abras.
- **Si la otra no puede mandarla** (por ejemplo, porque la carpeta ya no existe), lo escribe en el lease y acá aparece el motivo.
- **«Seguir igual»** arma el paquete acá, con la conversación que quedó en la cuenta y la rama en lo más nuevo que haya acá o en el remoto. Si la rama no está en ninguno de los dos, avisa que hay que hacer push en la otra.
- **Una segunda opinión sigue en solo lectura** en cualquier computadora (0.2). Lo dice el campo `opinionOf` de la sesión, que viaja cifrado como los demás, y por eso vale también con «Seguir igual». «Preguntar antes de cada cambio» viaja en el paquete, con «Seguir acá». Con «Seguir igual» no hay paquete y no se sabe con qué permisos estaba: la sesión sigue preguntando antes de cada cambio (Codex, en solo lectura), aunque en esta computadora tuviera otros. El modelo y el esfuerzo quedan en la computadora donde los elegiste.
- **Los demás permisos no viajan** (0.2), tampoco los que quedaron guardados en la conversación. La primera vez que la seguís en una computadora, el agente arranca con los permisos que tenía ahí o, si no elegiste ninguno, preguntando antes de cada cambio (Codex, en solo lectura). Los cambiás en el agente, y desde ahí valen los que elijas. Si estaba trabajando con «Editar sin preguntar», sigue sola pero puede frenarse a pedirte permiso.
- **Un pedido que no llegó a salir** (0.2) no viaja: queda como borrador en la computadora donde lo escribiste, arriba del aviso de dónde está la sesión. Cuando la sesión vuelve sigue ahí, y nunca se manda solo, tampoco con «Seguir igual»: la charla ya siguió con otra cosa.
  - Un borrador que ya estaba a la vista (un pedido que el agente no confirmó, o el texto que devolvió) sí va con «Seguir acá», cifrado en el paquete, y queda también en esta computadora. Si allá lo descartás, al volver acá lo vas a ver igual: es preferible a perderlo.
  - Si quitás la sesión (o su proyecto) en otra computadora, el borrador que quedó acá no se pierde: pasa a una sesión archivada nueva, sin la conversación, y un aviso dice dónde está. El texto sigue sin subirse; las otras computadoras ven solo la archivada, con su nombre. Al salir de la cuenta, en cambio, se va con la sesión de la otra computadora: el texto pudo venir de ahí (A5 de `seguridad-cuenta.md`).
  - Por la carpeta de iCloud, que no está cifrada, no va ningún borrador, ni el nombre de la sesión si salió de uno (tampoco después de cambiar de IA). Queda en la computadora donde lo escribiste.
- **Al volver, si la carpeta sigue como la dejaste,** se reemplaza sin stash, como en la pieza A.
- **Cuando la otra se prende después de un «Seguir igual»,** deja de abrir la sesión y avisa con una notificación.
  - Guarda en un stash lo que tenía sin commitear solo si ninguna otra sesión de esa computadora usa la misma carpeta. Si otra la usa, los cambios pueden ser de esa sesión y quedan en la carpeta; el importador los guarda en un stash si la sesión vuelve.
  - Lo que esa computadora haya escrito en el historial sin conexión queda en una copia en `backups/history`, porque el historial que baja lo reemplaza.
- **Dos que piden la misma sesión:** la segunda ve el pedido de la primera y avisa «La está pidiendo “Mac de casa”».

Cómo quedó S5:
- **Ajustes › Cuenta › «Qué se guarda desde esta computadora»:** tres casillas, todas marcadas de entrada. Se guardan en esta computadora y no viajan.
  - **Proyectos y ajustes:** desmarcada, esta computadora recibe los cambios de las otras pero no manda los suyos. Lo que ya está en la cuenta no se borra. Al volver a marcarla, manda lo que cambió mientras tanto.
  - **Historial** y **Conversaciones:** desmarcadas, dejan de guardarse y se borra de la cuenta lo que esta computadora había guardado. En la computadora queda todo.
- **«Cómo va»:** «Todo al día · recién», «Guardando… 3 de 12 archivos» con una barra, o el error.
- **Computadoras nuevas:** cada minuto, como mucho, se mira si alguna pidió entrar. Llega un aviso del sistema, una sola vez por pedido, y tocarlo abre Ajustes › Cuenta.
- **iCloud:** con la cuenta activa se ocultan «Seguir en otro dispositivo…», «Traer de otro dispositivo…» y el aviso de sesiones que llegaron. Una sesión que ya estaba en camino por iCloud conserva «Retomar acá igual».
- **Al salir:** se quitan las sesiones de otras computadoras, su historial bajado y las ramas de otras computadoras que quedaron vacías. Del estado guardado se borra todo lo de las otras, y también las copias que guardan algo de ellas (`docs/specs/seguridad-cuenta.md`, A5).
  - Esta computadora no las marca como quitadas, así que no desaparecen en las otras.
  - Al volver a entrar, primero se anota lo que cambiaste acá mientras tanto y después se aplica lo de la cuenta. Así reaparecen con su historial.

Cómo quedó S1:
- **Borrar** deja una marca cifrada sin partes, así el reloj del objeto sigue subiendo. Solo los paquetes de traspaso se borran del servidor del todo (`docs/protocolo-cuenta.md`, sección 5.5).
- **Carrera o trampa.** Si las partes no cierran con el head, se mira si el objeto cambió mientras tanto. Si cambió, se vuelve a leer; si no, se rechaza. Es la fase C5 de `cuenta-havebee.md` y respeta todo lo que dice ese spec: el cifrado de punta a punta, las decisiones D1 a D6 y el espacio.

## 1. Objetivo

Con la cuenta activa, tus computadoras comparten:
- **tus proyectos y ajustes:** lo que cambiás en una aparece en las otras;
- **el historial de todas tus sesiones;**
- **las conversaciones de los agentes** de las sesiones que usaste en los últimos 14 días.

Además, cualquier sesión se puede **seguir en otra computadora** con «Seguir acá», como en la pieza A pero por el servidor.

## 2. Alcance

**Entra:**
- proyectos, ramas, sesiones, comandos, colores, íconos y nombres;
- los ajustes de la sección 3.4;
- el historial de Havebee de cada sesión;
- las conversaciones de Claude, Codex y Grok;
- «Seguir acá» y «Seguir igual»;
- clonar en una computadora los proyectos que tiene otra;
- en **Ajustes › Cuenta**: qué se guarda, cómo va la sincronización y el aviso de computadoras nuevas.

**No entra:**
- **El código, en forma continua.** Viaja solo al seguir una sesión: los commits sin subir y los cambios sin commitear, como en la pieza A. Para lo demás está tu remoto de git.
- **Los archivos que git ignora:** `.env`, `node_modules`, bases locales. Pueden tener secretos y quedan en cada computadora.
- **Las imágenes de ícono que elegiste a mano.** Viajan los símbolos, los emojis y los logos que están en el repo.
- **Lo que es de cada computadora:** la carpeta de cada proyecto, los alias de Herd, las bases propias de cada worktree, qué tenés seleccionado y desplegado, y los ajustes de la sección 3.4 que no viajan.
- **La app de Windows.** Acá solo queda escrito el formato para que la lea igual.

## 3. Cómo se usa

### 3.1 Al activar la cuenta
- **En la primera computadora** se sube todo en segundo plano. Ajustes › Cuenta muestra el avance, por ejemplo «Subiendo: 1,2 GB de 3,4 GB». Podés seguir trabajando.
- **En una computadora que ya tenía Havebee,** lo de las dos se junta:
  - los proyectos del mismo repo (con el mismo remoto) quedan como uno solo, con las sesiones de las dos;
  - los demás se suman;
  - no se borra nada de ninguna de las dos.
- **Proyectos que no están en esta computadora.** Aparecen con la marca «No está en esta computadora». Al abrir uno elegís:
  - **«Clonar»:** va a la misma carpeta relativa a tu carpeta personal, por ejemplo `~/Herd/tienda`;
  - **«Ya lo tengo…»:** elegís la carpeta donde está;
  - **«Ocultar en esta computadora»:** deja de aparecer acá, pero sigue en las otras.

  Si el proyecto no tiene remoto, solo se puede elegir la carpeta.

### 3.2 Todos los días
- **Los cambios llegan solos.** Proyectos, ramas, nombres, colores, comandos y el orden de las pestañas llegan a las otras computadoras en unos 15 segundos mientras Havebee está abierta, y al traerla al frente.
- **Cada sesión vive en una computadora.** En las demás se ve con la marca «En “Mac de la oficina”», con su historial completo y lo último que respondió. Ahí no se lanza.
- **Las sesiones nuevas** viven en la computadora donde las creaste.

### 3.3 Seguir una sesión en otra computadora
**«Seguir acá».** Abrís la sesión en la computadora donde querés seguir y tocás «Seguir acá».
1. La otra se entera, en hasta 15 segundos, y corta la sesión como si cerraras Havebee.
2. Sube cifrado lo mismo que manda la pieza A: la conversación, el historial, los commits sin subir y los cambios sin commitear.
3. Esta computadora lo baja y lo instala: la rama, el worktree si hace falta y la conversación con las rutas de acá.
4. La sesión sigue donde quedó. Si estaba trabajando, sigue trabajando.

**«Seguir igual».** Si la otra no responde en 30 segundos porque está apagada o sin conexión, aparece «Seguir igual».
- La sesión sigue acá con la última conversación que se guardó.
- Los cambios sin commitear de la otra quedan allá.
- Cuando la otra se prende, guarda esos cambios en un `git stash` y te avisa (la regla de la pieza A).

**Si las dos piden la misma sesión a la vez,** gana una y la otra te avisa.

### 3.4 Ajustes › Cuenta
- **«Qué se guarda»:** tres casillas, todas marcadas de entrada:
  - proyectos y ajustes;
  - historial;
  - conversaciones.

  Sin conversaciones, «Seguir acá» funciona solo si la otra computadora está prendida, porque la conversación se sube recién en ese momento.
- **Cómo va:** «Todo al día», «Subiendo…» con el avance, o el error y qué hacer.
- **Computadoras nuevas:** además del pedido en Ajustes, llega un aviso del sistema que abre Ajustes › Cuenta.

**Qué ajustes viajan (D-S2):**
- apariencia;
- terminal: letra, tamaño, cursor, tema y tecla Option;
- historial y agentes: Claude y Codex en la terminal normal, avisarle a la IA que existe el historial y el uso de Claude en su barra;
- el sonido de los avisos;
- avisar cuando termina algo en una Terminal (0.2).

**Cuáles no viajan:**
- las actualizaciones;
- el editor para abrir archivos, porque puede no estar instalado en la otra;
- la vista en árbol o compacta;
- la carpeta de «Seguir en otro dispositivo».

## 4. Por dentro

### 4.1 Qué se guarda en el servidor
Todo va en objetos cifrados con el formato de `docs/protocolo-cuenta.md` (sección 5).

| Tipo | Cuántos | Qué tiene | Cómo cambia |
|---|---|---|---|
| `settings` | Uno por cuenta | Los ajustes que viajan | Se reemplaza, con mezcla por campo |
| `project` | Uno por proyecto | Nombre, remotos, color, ícono, comandos, fijado, ramas y sesiones (sin el contenido) | Se reemplaza, con mezcla por campo |
| `history` | Uno por archivo del historial de cada sesión | El historial de Havebee | Crece por el final |
| `conversation` | Uno por archivo de conversación del agente | La conversación de Claude, Codex o Grok | Crece por el final |
| `lease` | Uno por sesión | Qué computadora la tiene y si alguien la pidió | Se reemplaza con la versión del servidor |
| `transfer` | Uno por traspaso | El paquete de la pieza A para seguir la sesión | Se borra al instalarse |

### 4.2 Ids sin índice
- **El id.** El de cada objeto sale de la clave de la cuenta: los primeros 16 bytes de HMAC-SHA256(clave, "havebee/v1/object-id" ‖ tipo ‖ id de Havebee).
- **Ventajas.** Todas las computadoras calculan el mismo id sin preguntar, y el servidor ve ids al azar.
- **Qué es cada objeto.** Lo dice la parte cifrada del head: el tipo y el id del proyecto, la sesión o el archivo.
- **Cambio en el spec de la cuenta.** Reemplaza al «índice cifrado» de la sección 4.2 de `cuenta-havebee.md`: no hace falta un objeto que todos tengan que tocar.

### 4.3 Proyectos y ajustes: cómo se juntan los cambios
- **Gana el último cambio, campo por campo.** Cada campo lleva un reloj: la hora, un contador y la computadora (un reloj lógico híbrido). Al recibir otra versión, en cada campo queda el del reloj más alto. Así, si cambiás el color en una y el nombre en otra, quedan los dos.
- **Ramas y sesiones se juntan por id.** Lo que se borra queda como una marca con su reloj, para que no reaparezca. La marca se limpia a los 90 días.
- **Sin pisarse en el servidor.** Cada escritura dice qué versión tenía. Si otra computadora escribió antes, se baja la nueva, se junta y se vuelve a intentar.
- **Lo que es de cada computadora queda en su estado local:**
  - la carpeta del proyecto;
  - los alias de Herd, las bases propias y la preparación pendiente;
  - la selección y lo desplegado.

  De los worktrees viaja la ruta relativa a tu carpeta personal, como en la pieza A.
- **Antes de aplicar cambios de otra computadora** se guarda una copia del estado local. Quedan las últimas 10, para volver atrás si algo sale mal.

### 4.4 Historial y conversaciones: archivos que crecen
- **Se sube solo lo nuevo.** Si el archivo creció, se suben las partes nuevas.
- **Si cambió por dentro,** se sube entero otra vez como generación nueva. Eso pasa, por ejemplo, con una reparación del historial o con el `/clear` de Codex, y se detecta comparando el hash de lo que ya se subió.
- **Cuándo se sube.** Al terminar un turno del agente, agrupando cambios: el historial a los 10 segundos y las conversaciones a los 30.
- **Partes chicas.** Muchas subidas chicas dejan muchas partes. Cuando un objeto pasa de 64, se vuelve a subir entero en partes de 4 MB.
- **Las conversaciones van como subidas `bulk`.** Si el servidor se queda sin lugar, se frenan solo ellas: el historial y la configuración siguen andando.

### 4.5 Enterarse de los cambios
- **Cuándo.** Cada 15 segundos y al traer Havebee al frente, pregunta qué cambió (`GET /v1/objects?since=`).
- **Cambio en el servidor.** La lista va a traer los heads cifrados de cada objeto, de hasta 64 KB cada uno. Así la app no los pide de a uno, lo que para la primera sincronización serían cientos de pedidos.
- **El mismo pedido** trae los pedidos de computadoras nuevas, para el aviso del sistema.

### 4.6 Seguir una sesión: quién la tiene
- **El `lease`.** Cada sesión tiene uno, que dice qué computadora la tiene. Cambiarlo es una escritura con la versión que se tenía: si dos lo cambian a la vez, el servidor acepta una sola.
- **«Seguir acá».**
  1. B escribe en el lease el pedido: «la pide B».
  2. A lo ve, corta la sesión, sube el `transfer` y escribe «la tiene B, en el transfer tal».
  3. B lo baja, lo instala con el importador de la pieza A y borra el transfer.
- **«Seguir igual».**
  - B escribe «la tiene B» sin esperar.
  - Cuando A se prende, ve que ya no la tiene y no la lanza. Si su carpeta tiene cambios sin commitear, los guarda en un stash y te avisa.
- **El transfer.**
  - Lleva el paquete de la pieza A: la lista de archivos va en la parte cifrada del head, y los archivos van uno detrás del otro.
  - Si nadie lo instala, la computadora que lo subió lo borra a los 7 días.
  - Del lado que lo instala queda el respaldo de 14 días de la pieza A.

### 4.7 Espacio (D4)
- **Conversaciones de sesiones sin usar hace 14 días.** Se borran del servidor y quedan en la computadora. Si volvés a usar la sesión, se sube de nuevo.
- **Si el servidor dice que la cuenta está llena,** se borran primero las conversaciones más viejas y se vuelve a intentar.
- **El historial y la configuración no se borran nunca** por falta de lugar.

### 4.8 Seguridad
- **El servidor no puede leer, cambiar ni devolver algo viejo:**
  - todo usa el formato del protocolo: cifrado, cadena de hashes y versiones;
  - el servidor no sabe qué es cada objeto;
  - las rutas de tu computadora, que incluyen tu usuario, van cifradas adentro.
- **Nada se ejecuta solo.**
  - Lo que llega de otra computadora nunca corre sin que lo pidas: los comandos guardados llegan como texto y corren solo si los tocás.
  - Clonar y preparar un proyecto pasa solo cuando tocás «Clonar» o «Seguir acá».
- **Qué queda en esta computadora.** Lo que hace falta para sincronizar va en `~/Library/Application Support/Hive/sync/`: lo último que se vio de cada objeto, para detectar que el servidor devuelva algo viejo, y hasta dónde se subió cada archivo. No hay claves ni contenido.

### 4.9 «Seguir en otro dispositivo» por iCloud (D-S1)
Con la cuenta activa, el camino por iCloud de la pieza A se oculta, porque cada sesión se sigue con «Seguir acá». Sin cuenta, sigue igual que ahora.

### 4.10 Windows
El formato de cada tipo de objeto queda en `docs/protocolo-cuenta.md`, con ejemplos de prueba: el JSON de proyectos y ajustes, los relojes, los ids y el paquete del transfer.

## 5. Decisiones

| | Pregunta | Decidido |
|---|---|---|
| D-S1 | Con la cuenta activa, ¿se oculta «Seguir en otro dispositivo» por iCloud? | Sí, se oculta |
| D-S2 | ¿Qué ajustes viajan? | Los de la sección 3.4 |
| D-S3 | Al sumar una computadora que ya tenía Havebee, ¿cómo se juntan los proyectos? | Solos, los del mismo remoto |

## 6. Plan

| Fase | Qué | Cómo se prueba |
|---|---|---|
| S1. Motor | Ids, tipos, subir y bajar (reemplazo, crecimiento, compactación), lista de cambios con heads (cambio chico en `havebee-api`), estado local y detección de vueltas atrás | Dos computadoras simuladas contra el servidor falso. Que el servidor devuelva algo viejo o mezclado se detecta. Un test contra el servidor local |
| S2. Proyectos y ajustes | Mezcla por campo, carpetas de cada computadora, juntar al sumar, «No está en esta computadora» con Clonar, Ya lo tengo y Ocultar, copias del estado | Cambios a la vez en dos computadoras, borrados que no reaparecen, juntar dos instalaciones. Capturas en claro y oscuro |
| S3. Historial y conversaciones | Subida por partes, regla de 14 días, cuenta llena, sesiones de otra computadora con su historial | Archivos que crecen, que cambian por dentro y que se compactan. Cuenta llena |
| S4. Seguir una sesión | Lease, «Seguir acá» y «Seguir igual», el exportador y el importador de la pieza A, el stash al volver | Dos computadoras, como en los tests de la pieza A. Dos que piden la misma sesión a la vez. La otra apagada |
| S5. Ajustes y avisos | «Qué se guarda», estado y avance, aviso del sistema de computadoras nuevas, ocultar iCloud | Tests del store. Capturas en claro y oscuro |

Después siguen C3 (poner el servidor en marcha) y C6 (la prueba en tus dos Macs).

## 7. Riesgos
- **Tamaño.** Es la fase más grande de la cuenta: varias semanas.
- **Perder configuración por un error al juntar.** Para eso están los tests de mezcla y las copias del estado local antes de aplicar cambios.
- **El disco del servidor.** Las conversaciones son lo que más ocupa. Las reglas de la sección 5 de `cuenta-havebee.md` frenan solo las conversaciones si se llena.
- **Pedidos.** Cada computadora abierta pregunta cada 15 segundos. Es un pedido chico, y el límite del servidor es 600 por minuto.
