# Havebee

[English overview](../README.md) · [Cómo contribuir](../CONTRIBUTING.md) · [GPLv3](../LICENSE)

Gestor de sesiones de IA para programar en macOS. Organiza todo en **Proyectos → Ramas → Sesiones** y cada sesión es una terminal real con Claude Code, Codex, Gemini, Grok o tu shell.

![Inicio: una sesión pide permiso, tres te esperan y dos están trabajando](images/home-es.png)

![Claude Code y Codex trabajando a la vez en el mismo proyecto](images/side-by-side-es.png)

Qué se decidió y qué cambió en la 0.2: [docs/specs/mejoras-0.2.md](specs/mejoras-0.2.md). El registro de la ronda anterior, de octubre de 2026: [docs/MEJORAS.md](MEJORAS.md).

## Instalar

```bash
scripts/build-app.sh --install   # compila y copia Havebee.app a /Applications
```

Sin `--install` solo deja la app en `build/Havebee.app`. Para instalar una versión nueva, primero cerrá la app. La app antes se llamaba Hive. Si tenías esa instalación (`Hive.app`), se reemplaza por `Havebee.app`: tus sesiones, ajustes e historial siguen en la misma carpeta (`~/Library/Application Support/Hive`), que conserva el nombre.

## Actualizaciones y descargas

La app se actualiza sola con [Sparkle](https://sparkle-project.org): una vez por día lee
`https://havebee.com/downloads/appcast.xml`, baja la versión nueva en segundo plano y la instala al
cerrar Havebee. Cuando ya está bajada aparece «Versión lista» al pie del riel o del árbol: dice qué se
corta y qué vuelve, y se elige «Reiniciar ahora», «Cuando nadie esté trabajando» o «Al cerrar». La
segunda espera diez segundos sin agentes trabajando o pidiendo permiso, comandos, clones ni envíos en
curso, y sin un pedido a medio escribir. Con Havebee al frente espera dos minutos sin que toques nada.
Se puede cancelar.
Con una versión lista, el menú dice «Instalar y reiniciar» en lugar de «Buscar actualizaciones…», y
pregunta antes si eso corta algo. Cada descarga se verifica con la clave pública EdDSA de `Resources/Info.plist`; la
clave privada está en el llavero de la Mac que publica (cuenta `havebee`). Desde el menú Havebee →
«Buscar actualizaciones…» se busca a mano, y en Ajustes → General se apagan las búsquedas o la
instalación automática.

En el servidor (`forge@137.184.243.149`, carpeta `/home/forge/havebee.com/downloads`, que la web
sirve como `https://havebee.com/downloads/`) quedan:

- `Havebee-<versión>.dmg`: cada versión publicada.
- `Havebee.dmg`: enlace a la última (el botón de descarga de la web).
- `appcast.xml`: el canal de Sparkle, con todas las versiones.
- `latest.json`: la última versión, para la web (`version`, `build`, `url`, `size`, `sha256`,
  `minimumSystemVersion`, `publishedAt`, `notes`).
- `ping`: un archivo vacío, para que el aviso anónimo de uso quede en el registro (ver «Datos»).

### Publicar una versión

1. Subí `CFBundleShortVersionString` en `Resources/Info.plist` (por ejemplo, de 0.2.0 a 0.2.1) y
   commiteá. El número de build sale solo de la cantidad de commits, así que siempre crece.
2. Corré:

   ```bash
   scripts/release.sh --notes "Qué cambió" --publish
   ```

   Las notas pueden ir en un archivo con `--notes-file`; las líneas que empiezan con «- » se
   muestran como lista. Sin `--publish` deja todo en `build/release/` para revisarlo.

El script compila la app para Apple Silicon e Intel, la firma con hardened runtime, la notariza con
Apple y le graba el ticket. Después arma el DMG, lo firma, lo notariza y calcula su firma EdDSA para
Sparkle. Con `--publish` sube primero el DMG y recién después el appcast y `latest.json`, así nadie
ve una versión que todavía no terminó de subir. Al final crea la etiqueta `v<versión>`; subila con
`git push origin v<versión>`.

**Una sola vez, antes de la primera versión pública:**

1. **Certificado Developer ID:** Xcode → Settings → Accounts → tu cuenta → Manage Certificates →
   «+» → **Developer ID Application**. Tiene que aparecer en
   `security find-identity -v -p codesigning` como
   `Developer ID Application: Luciano Sanchez (L3VMKAPR6J)`.
2. **Perfil de notarización:** creá una contraseña específica para apps en
   [appleid.apple.com](https://appleid.apple.com) (Inicio de sesión y seguridad → Contraseñas
   específicas para apps) y guardala en el llavero:

   ```bash
   xcrun notarytool store-credentials havebee --apple-id TU_APPLE_ID --team-id L3VMKAPR6J
   ```

3. **Respaldo de la clave de Sparkle:** si se pierde, las apps instaladas no aceptan más
   actualizaciones. Exportala y guardala en un lugar seguro (por ejemplo, 1Password):

   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys --account havebee -x havebee-sparkle.key
   ```

Para probar sin certificado: `scripts/release.sh --unsigned --notes "prueba"` firma ad hoc y no se
puede publicar. Ad hoc no lleva hardened runtime: la validación de librerías exige que la app y
Sparkle compartan un Team ID, y una firma ad hoc no tiene. Con `--skip-notarize` y
`DEVELOPER_ID="Apple Development: …"` se prueba la firma con hardened runtime sin notarizar.
`HAVEBEE_BUNDLE_ID` cambia el identificador de una copia de prueba, para que no comparta ajustes con
la app instalada, y `--base-url` apunta las descargas a un servidor local.

## Cómo se usa

- **Proyecto**: la carpeta de un repo git (⌘O o «Agregar proyecto», podés elegir varias). Al agregarlo se suma la rama actual; si elegís la carpeta de un worktree, se agrega el repo principal. Si git falla (por ejemplo, falta aceptar la licencia de Xcode), vale la última rama conocida y una franja «git no responde» muestra el error, en qué proyecto (si no es en todos) y, si se sabe, el comando que lo arregla.
- **Rama**: una branch de git (⇧⌘N). Al crearla elegís dónde vive:
  - **Worktree**: carpeta propia, así varias sesiones trabajan en ramas distintas al mismo tiempo. Va **junto al proyecto** (`<repo>-<rama>`, sin `feature/` ni `fix/`; si Herd sirve la carpeta de arriba, queda en `https://<repo>-<rama>.test`) o en `<repo>.worktrees/<rama>`.
  - **Carpeta principal**: usa la carpeta del repo con `git switch`. Solo una rama activa a la vez; si abrís otra, Havebee te pide confirmar y te avisa si hay cambios sin commitear o sesiones abiertas.
- **Sesión**: Claude Code, Codex, Gemini, Grok o Terminal, en la carpeta de su rama (⌘T, o clic derecho en una rama → «Nueva sesión…»). Si el agente no está instalado, Havebee te dice cómo instalarlo en lugar de abrir una sesión que no arranca. Las de Claude, Codex y Grok se nombran solas con tu primer pedido. Una Terminal que no renombraste muestra lo que está corriendo («npm run dev»), cortado en la primera opción y sin nada que parezca una clave; no se guarda en ningún lado. Si el agente se pasa a otra rama, la pestaña lo muestra (por ejemplo, «→ mensajes»). Puede ser otro worktree del proyecto, con `cd` o EnterWorktree, o un checkout en la carpeta principal. La barra de abajo y Cambios muestran esa carpeta. La sesión sigue guardada en su rama y vuelve a ella si la reiniciás. Si lo que cambió es la rama de la carpeta principal, una franja en la sesión ofrece «Mover las sesiones» a la nueva, «Dejar así» (no vuelve a preguntar por ese cambio) o volver a la de antes.
- **Sesión con un pedido**: «Nueva sesión con un pedido…» (⇧⌘T, o al final del menú del +) abre una hoja para escribir la tarea y elegir modelo, esfuerzo y permisos de Claude, Codex o Grok. Lo que no toques va «Como siempre», con lo que ya tenés configurado en ese agente, y si un modelo no está en la lista lo escribís con «Otro…». «Nueva rama» tiene lo mismo para su primera sesión. El + y ⌘T siguen abriendo una sesión vacía sin preguntar. El pedido sale una sola vez, cuando arranca el agente; mientras tanto se guarda en esta computadora (también si cerrás Havebee) y no se sincroniza con la cuenta. No pongas claves en él: va en los argumentos del agente, y otros programas de esta Mac los pueden ver mientras la sesión está abierta (en una segunda opinión, también los últimos mensajes de la otra charla). Si la rama necesita un checkout y lo cancelás, el pedido te espera en la misma hoja de esa rama hasta que cierres Havebee. Si el agente se cierra sin confirmar que lo recibió, queda arriba de la terminal para copiarlo. Si la sesión sigue en otra computadora antes de que el pedido salga, también queda ahí, en la computadora donde lo escribiste: no se manda solo cuando la sesión vuelve. Los borradores viajan solo cifrados, por tu cuenta, y nunca por la carpeta de iCloud.
- **Segunda opinión**: clic derecho en la sesión (o «Acciones» en su barra) → «Pedir segunda opinión a Codex…» (o a Claude; aparece si ya hablaste en esa sesión y la otra IA está instalada). Abre la misma hoja con un pedido ya escrito, que podés cambiar, y crea una sesión «Segunda opinión» en la misma rama (o en la que esté trabajando el agente, si se pasó a otra). La otra IA recibe los últimos mensajes de la charla y dónde leer el resto; la sesión original no se corta ni cambia. Va en solo lectura: Codex no puede cambiar archivos sin que se lo permitas, y Claude arranca en modo plan, sin sus herramientas de edición, y te pide permiso para cualquier comando que no sea de lectura (salvo los que ya tengas permitidos en sus ajustes). Si la seguís en otra computadora, allá también va en solo lectura.

El resumen muestra primero la carpeta principal y los worktrees, y después las ramas locales sin worktree y las remotas sin copia local. «Crear worktree…» abre la preparación con esa rama seleccionada y conserva sus commits y sesiones de Havebee.

Cuando todos los commits de una rama ya están en la principal, su tarjeta dice «Ya está en main» (o «en tu main, sin publicar» si solo la mergeaste en tu copia) y ofrece «Terminar rama…», que abre la hoja de cierre: no se borra nada solo. Compara con lo último que trajiste del remoto, sin conectarse; si pasó más de un día, dice cuándo fue. Una rama sin commits propios no se marca. Si la rama remota ya no existe pero sus commits no figuran (pasa cuando el MR los junta en uno, squash), dice «No pude comprobar si está en main». Mientras la rama siga en el remoto, un squash no se distingue de un trabajo sin terminar: no se marca, y la hoja de cierre avisa que puede ser cualquiera de las dos cosas.

Un worktree nuevo copia los archivos locales ignorados (`.env`, `.mcp.json`, `auth.json`, permisos de Claude, `local.properties`, keystores, o lo que indique `.worktreeinclude`). En Laravel, «Dejar Laravel listo para usar» prepara las carpetas de storage, instala Composer, genera APP_KEY solo si falta, crea el enlace de storage e instala y compila los assets. Usa `.env.example` cuando no tiene `.env`. Si usa SQLite, o MySQL o MariaDB en esta Mac, copia la base para la rama («Base de datos propia», se puede apagar; se borra con el worktree); si no, conserva la conexión. No ejecuta migraciones.

Con Herd instalado registra un sitio propio, conserva la versión PHP y HTTPS del principal y ajusta APP_URL y los dominios de sesión. Los MCP del proyecto reciben rutas del worktree; los de PHP usan su versión de Herd. La primera sesión espera a que la preparación termine bien. Si seguís en esa rama, se abre; si te fuiste a otra cosa, se lanza de fondo, queda marcada sin ver y te llega una notificación, sin sacarte de donde estás (si el agente no se pudo abrir, dice por qué). Si le dejaste un pedido, te avisa cuando el agente lo empieza y queda sin ver recién cuando termina; si antes se queda preguntando algo, también te lo dice. Si falla, también te avisa, y se conservan la rama y los archivos, con salida visible y «Reintentar», incluso después de reabrir Havebee. Los scripts de `polyscope.json` o `conductor.json` tienen prioridad y se pueden revisar o editar antes de crear.

«Terminar rama…» (también con clic derecho en la rama) cierra un worktree: elegís conservar su carpeta o borrarla y, por separado, eliminar también la rama local. Havebee muestra los commits pendientes de integrar en main (la tuya o la que trajiste del remoto) y los archivos sin commit. Para borrar una rama o descartar cambios hay que escribir exactamente su nombre; main, master y la rama por defecto están protegidas. El estado se vuelve a comprobar antes del borrado. Las ramas remotas se conservan. Antes de borrar se ejecuta el script de cierre del proyecto, si hay; después se retira el alias de Herd creado por Havebee si todavía apunta a ese worktree.

Los worktrees que ya existían (creados por Warp, Claude, a mano…) se detectan solos. Si quitás uno de Havebee sin borrarlo, no vuelve a aparecer. Si borrás uno por fuera, desaparece solo de Havebee, salvo que tenga algo corriendo: ahí avisa y se va cuando termina.

Sin nada elegido se ve el **Inicio**: las sesiones que necesitan permiso, las que se cortaron o se cerraron solas, las que quedaron a medias al cerrar Havebee, las que te esperan (también una Terminal donde terminó algo largo sin que la miraras: la tarjeta dice qué fue y si falló), las que trabajan, las que están en pausa por el límite de uso y las recientes. Usa todo el ancho de la ventana, con hasta cinco tarjetas por fila; las que piden permiso o se cortaron van con el fondo de color y dicen qué pasa en hasta tres renglones. En las sesiones abiertas, la última línea dice con qué modelo y esfuerzo va, cuánto contexto ocupa y cuántas líneas agregó y sacó («Sonnet 5.6 medio · contexto 62 % · +120 −30»): es lo que informa Claude desde que abriste la sesión (Codex, solo el contexto) y lo que falta no aparece. Tocar una tarjeta abre la sesión; «Responder» la despliega ahí mismo. Sin proyectos, una bienvenida donde podés soltar carpetas.

## Dos vistas

Se cambia desde *Visualización → Vista*, con el botón de arriba a la izquierda («Vista de árbol» o «Vista compacta») o, con una sesión abierta, desde «Acciones».

- **Árbol**: la barra lateral con Proyectos → Ramas → Sesiones.
- **Compacta**: una barra angosta con los íconos de los proyectos en grande y, arriba de todo, «Inicio». Al pasar el puntero por un ícono aparecen enseguida su nombre, qué está pasando («1 necesita permiso · 2 trabajando») y su atajo. Al tocar un proyecto se abre en su última sesión activa. Arriba, las sesiones del proyecto como pestañas que aprovechan el ancho disponible para mostrar sus títulos (con más de una rama, el nombre de cada una va una sola vez, delante de sus pestañas), una pestaña «Resumen» con las ramas y un **+ Nueva** para crear sesiones en la rama actual o en otra (si a los títulos les sobra lugar, dice «Nueva sesión»). Arrastrá una pestaña para ponerla donde quieras, también entre las de otra rama: las demás le hacen lugar, contra un borde la tira avanza sola y Esc cancela. Cuando hay muchas, la tira se mueve de costado con la rueda del mouse o con dos dedos en el trackpad, el borde se difumina del lado donde hay más y aparece «Todas», con la lista completa y el estado de cada una; si una que no se ve te espera, ahí mismo sale el globito. Con una sesión abierta, las barras de arriba, las pestañas, los paneles y la barra de abajo toman el fondo de la terminal (si elegís para la terminal un tema distinto al de la aplicación, cada barra queda con el suyo).

En las dos, los proyectos van en el mismo orden (el mismo de ⌃⌘1…⌃⌘9): arriba los fijados (clic derecho → «Fijar arriba», o arrastrándolos hasta ahí en el riel) y un divisor fino; después los activos, que tienen algo prendido (un agente trabajando o esperándote, una Terminal con un proceso, un comando corriendo) o se usaron hoy (le escribiste a un agente o creaste una sesión: abrir un proyecto no cuenta, así no salta de lugar con el clic); después los apagados, atenuados; y al final «Terminales». Dentro de cada grupo manda el orden que elegís (arrastrando en el árbol o en el riel, o con «Subir» y «Bajar»), así un proyecto no salta de lugar por usarlo. En el riel, soltar un proyecto entre los fijados lo fija en ese lugar y sacarlo de ahí lo desfija (si no hay ninguno, mientras arrastrás aparece «Fijar acá»); soltarlo afuera o apretar Esc no cambia nada, y entre activos y apagados sigue decidiendo el uso. Al cambiar el día, lo de ayer pasa solo a los apagados. Mientras tenés el puntero sobre el riel o el árbol, los proyectos no cambian de lugar solos (se acomodan al sacarlo), y si el orden recién cambió, ⌃⌘1…⌃⌘9 sigue un segundo con el que estabas mirando.

El ícono de cada proyecto tiene un solo aro, y es de estado: un arco que gira si alguna sesión está trabajando, naranja si alguna necesita permiso, rojo si alguna se cortó o se cerró sola y todavía no la viste y verde si alguna terminó y te espera. Un globito dice cuántas sesiones te esperan; si alguna pide permiso es naranja y cuenta solo esas, con «!» delante, y si alguna se cortó hace lo mismo en rojo (es igual en el árbol y en la vista compacta, y el detalle completo aparece al dejar el puntero encima).

La vista de cada rama muestra botones para crear sesiones, una tarjeta por sesión (estado, hace cuánto se usó y lo último que respondió la IA, o qué está haciendo mientras trabaja, o lo que pide si necesita permiso, o por qué se cortó y qué hacer, o cuándo se libera el límite), los cambios, los últimos commits y las archivadas. En el encabezado, «Abrir sitio» y el menú del remoto. Si la rama está inactiva, a mitad de un rebase o sin carpeta, la vista lo dice y solo ofrece lo que se puede hacer.

## Más funciones

- **Buscador (⌘K o «Buscar», arriba a la izquierda)**: escribí parte del nombre de un proyecto, rama, sesión o comando y abrilo con Enter. A una Terminal también la encuentra por lo que está corriendo. También encuentra las sesiones archivadas (al final): al elegir una ves su historial y la podés restaurar. Empezá con `>` para ver acciones: `>nueva claude` crea una sesión de Claude en la rama que elijas, y también hay «Nueva rama en…», «Agregar proyecto…», «Cambiar a vista compacta» y «Ajustes…». Empezá con `?` para buscar en lo que hablaste con Claude, Codex y Grok en todas las sesiones (también las archivadas): `?migración` y Enter abre la sesión con el historial en ese mensaje.
- **Responder desde el aviso**: cuando un agente termina su turno o se corta por un error, la notificación tiene «Responder». Lo que escribís va directo a la sesión, como si lo tipearas, y la sesión pasa a «Trabajando». Si la sesión no está corriendo (o si mientras tanto pasó a pedir permiso o quedó en pausa por el límite de uso, para no elegir nada sin querer, o si le dejaste algo a medio escribir en la terminal, para no mandarlo pegado), Havebee la abre y deja tu respuesta en el portapapeles. Los avisos de permiso solo tienen «Abrir».
- **Responder desde el Inicio**: en las sesiones donde es tu turno o que se cortaron, «Responder» despliega la tarjeta con la última respuesta entera y un campo para contestar (Enter manda, ⇧Enter baja de renglón, Esc la pliega). Mientras está desplegada, las demás se quedan en su lugar aunque cambien de estado (cada una muestra el suyo), y recién al plegarla van a su grupo. La sesión sigue sin que la abras. No se puede si está pidiendo permiso, en pausa, trabajando, recién abierta o con algo a medio escribir en la terminal, ni en Gemini o un Codex viejo, que no avisan cuando piden permiso: la tarjeta dice por qué. Si eso pasa mientras escribís, no se manda nada y tu texto queda ahí, también si salís del Inicio («Seguir escribiendo»). En una sesión cerrada, «Leer» muestra su última respuesta.
- **Permitir o rechazar desde el Inicio** (solo Claude; viene apagado, se prende en Ajustes → Avisos): la tarjeta que pide permiso muestra el pedido entero, con «Permitir una vez» y «Rechazar». Si no entra, «Permitir una vez» recién anda cuando lo recorriste todo. Los botones no responden al teclado ni en el primer medio segundo. Vale solo para ese pedido: si ya se contestó en la terminal, venció (10 minutos) o abriste la sesión, la tarjeta lo dice y se contesta ahí. Las preguntas, los planes y lo muy largo van siempre en la terminal. Si la sesión te espera por más de una cosa, la tarjeta dice «1 de 2» y sigue pidiendo hasta que no quede ninguna. «Rechazar» no corta el turno: Claude sigue sin eso.
- **Respuestas guardadas y mandar a varias**: al lado del campo, «Guardadas» tiene las que usás seguido (trae algunas, como «Dale, seguí.»): elegir una la escribe en el campo sin mandarla, y ahí mismo guardás lo que escribiste o borrás las que no uses. Con más de una sesión que pueda recibirla, «Responder a varias» manda el mismo texto a las que marques. Antes de mandar ves a cuáles va (vienen marcadas las que esperan tu turno, no las que se cortaron) y cuáles no la pueden recibir, con el motivo.
- **Terminales**: abajo de todo, un «proyecto» con terminales y agentes sueltos que arrancan en tu carpeta personal, fuera de cualquier repo.
- **La terminal**: ⌥ escribe ñ, tildes, @ y corchetes (se cambia en Ajustes), Shift+Enter hace salto de línea en los agentes, podés soltar o pegar archivos y capturas (se pega la ruta), ⌘clic en una ruta como `app/Models/Order.php:42` la abre en tu editor en esa línea (o la URL en el navegador), ⌘F busca, al acercar el puntero al borde derecho aparece la barra de desplazamiento para arrastrarla, si subiste a leer aparece «Ir al final» (dice «Hay salida nueva» si llegó algo mientras tanto), y el clic derecho tiene Copiar, Pegar, Limpiar, enlaces y tamaño de letra. Si un programa usa el mouse (vim, htop, tmux), se selecciona arrastrando con ⇧; Havebee lo recuerda la primera vez que arrastrás en cada uno.
- **La sesión**: la barra de arriba tiene tres grupos, todo con su nombre: con quién hablás (la IA, que ahí mismo cambiás para seguir la conversación con Claude, Codex o Grok, y cuánto contexto lleva), qué mirás (Historial y Cambios) y qué hacés (Comandos, «Abrir sitio», el remoto y «Acciones»). En «Acciones» está lo demás, con su atajo: nueva sesión, reiniciar, buscar en la terminal, copiar o guardar el texto, abrir en otra app, detener, archivar y cambiar de vista. Si la ventana es angosta, los botones que no entran pasan ahí, primero los que menos se usan. El estado está en la pestaña; con el árbol, que no tiene pestañas, va en la barra, junto con «Nueva sesión» (con la flechita elegís otro agente). Abajo, una barra con la rama, ↑↓, los cambios y los comandos que corren.
- **Comandos por proyecto**: en el Resumen del proyecto guardás comandos como `npm run dev` o `php artisan serve`. Havebee sugiere los del `package.json`, `artisan` (servidor, cola, `php artisan test` y `pail`), `composer.json`, `docker-compose` y Gradle (compilar, instalar en el teléfono, tests, lint y logcat de la app). Corren en la rama abierta: dentro de una sesión aparecen en la barra de abajo (un clic muestra su salida) y en el Resumen o la rama, en la esquina de abajo a la derecha. Desde ahí ves la salida, los detenés o los reiniciás.
- **Laravel y agentes**: en el Resumen de un proyecto Laravel, dice qué le falta para que los agentes trabajen bien (Boost y sus guías al día, PAO, los MCP de Nightwatch y Herd, «Tests afectados»). Viene todo tildado: destildá lo que no quieras. Lo que se instala corre en una terminal a la vista.
- **Sitio y GitLab**: «Abrir sitio» abre la rama en el navegador (Herd o `polyscope.json`). El menú del remoto tiene «Traer cambios», «Publicar rama», «Crear MR en GitLab» (publica si hace falta y abre el MR), los MR de la rama y los pipelines (en GitHub, PR y Actions). Publicar y traer se cancelan con la ✕ junto al spinner.
- **Uso y límites**: cuánto contexto ocupa cada sesión de Claude y Codex (una tortita en la barra, «Conviene usar /compact» desde 80 %) y qué porcentaje usaste de los límites de 5 horas y semanal, al pie del sidebar y del riel. Un clic en esos indicadores abre «IAs y uso», con Claude, Codex, Gemini y Grok, su estado de instalación y los límites y reinicios disponibles. Gemini y Grok aparecen aunque Havebee todavía no lea sus límites. Al lado, «Sesiones abiertas» lista las que están corriendo con su modelo, esfuerzo, contexto y líneas cambiadas, primero las que tienen el contexto más lleno; tocar una la abre. Sin porcentajes queda un botón «IAs» para abrir el mismo panel. Al pasar el 90 % de un límite llega una notificación, una sola vez hasta que se reinicie (ninguna si Claude ya está en pausa por ese límite).
- **Diff**: clic en un archivo de «Cambios» y ves qué cambió, con la lista de archivos al costado (↑/↓ para pasar de uno a otro). En un conflicto, «Usar la mía», «Usar la de ellos» y «Marcar resuelto» piden confirmación en la misma barra.
- **Comentar el diff**: clic en el número de una línea (o arrastrá sobre varias, o ⇧clic) y escribí qué hay que cambiar. Podés juntar comentarios de varios archivos: abajo elegís a qué sesión van y salen todos en un solo mensaje, con archivo, línea y código. Se ofrecen las sesiones de Claude, Codex y Grok que trabajan en esa carpeta; Gemini no avisa cuando pide permiso, así que para él está «Copiar». Si la elegida pide permiso, está en pausa, está cerrada o se pasó a otra carpeta, no se manda nada y te dice por qué. Tampoco si se acaba de abrir, hasta que avise que arrancó: puede estar preguntando si confiás en la carpeta; si pasa un rato y no avisa, podés mandarlos igual. Si pide permiso justo antes del Enter, quedan escritos en la sesión sin mandar y también te lo dice, para que no lleguen dos veces. Al cerrar con comentarios sin mandar pregunta si los descarta o los guarda para después (hasta que cierres Havebee). Si el archivo cambia, el comentario conserva la línea y el código que viste.
- **Dos sesiones, una al lado de la otra**: ⌘D, ⌥clic en una pestaña (o en su fila del árbol) o clic derecho → «Ver al lado» parten el lugar de la terminal en dos. El segundo panel tiene arriba la IA, el nombre y el estado, y las dos quedan marcadas como abiertas, con un ícono que dice de qué lado está cada una. La que tiene el teclado lleva un borde gris claro, y de ella hablan la barra de arriba (que dice cuál es: el lado y el nombre), los atajos, Historial, Cambios y la barra de abajo: se pasa a la otra con un clic en su panel o con ⌥⌘← y ⌥⌘→. Elegir una tercera la pone en el panel que tenía el teclado. El divisor se arrastra (los paneles se acomodan al soltarlo) y recuerda el ancho. La ✕ del segundo panel o ⌘D otra vez lo cierran sin detener ni archivar nada, y ⌘D lo vuelve a abrir. Si no entran las dos (la ventana es angosta o está abierto el Historial), se ve la del teclado y una franja dice cuál falta y por qué; vuelve sola cuando hay lugar. Cada proyecto recuerda su par, también al reabrir la app. Van juntas solo sesiones del mismo proyecto.
- **Archivar**: la ✕ de una pestaña (o ⌘W, o un clic con la rueda del mouse en la pestaña) archiva la sesión: deja de correr pero conserva su conversación. Las archivadas están al final de la vista de la rama, con «Restaurar» y «Ver historial», y también en el buscador.
- **Antes de cortar, pregunta**: ⌘W, ⌘R, ⌘. y ⌘Q piden confirmación si un agente está trabajando o esperando permiso, o si una Terminal tiene un proceso corriendo (`npm run dev`, un build). ⌘Q también pregunta si dejaste algo escrito sin mandar, y te dice dónde.
- **Que sigan trabajando sin Havebee** (viene apagado: Ajustes → General → Agentes): al actualizar o reiniciar Havebee no se corta nada, y cada terminal vuelve como estaba. Con ⌘Q y algo trabajando, elegís «Dejarlos trabajando» o «Cortar todo». Mientras algo sigue con Havebee cerrada, un ícono en la barra de menú dice cuántos trabajan y cuántos te esperan; desde ahí la abrís o cortás todo. Vale para lo que abras o reinicies después de prenderlo. Si apagás la Mac o salís de tu sesión, se corta igual.
- **Deshacer**: archivar, quitar un proyecto, borrar un comando o quitar un MCP muestran «Deshacer» unos segundos abajo, y también vale ⌘Z.

## Atajos

Todo Havebee se maneja con el teclado. Los atajos están en los menús **Sesión** e **Ir** (y algunos en Edición y Visualización).

| Atajo | Qué hace |
|---|---|
| ⌘T | Nueva sesión del mismo agente que la abierta (o Claude) en la rama actual |
| ⇧⌘T | Nueva sesión con un pedido… (y modelo, esfuerzo y permisos) |
| ⇧⌘N | Nueva rama… |
| ⌘R | Reiniciar la sesión (o reanudarla si terminó); pregunta si está en algo |
| ⌘. | Detener la sesión (en una hoja, como el buscador, cancela); pregunta si está en algo |
| ⌘W | Archivar la sesión abierta (en Ajustes o en otra ventana, cierra); pregunta si está en algo |
| ⇧⌘W | Cerrar la ventana |
| ⌥⌘1 / ⌥⌘2 | Mostrar u ocultar el Historial / los Cambios |
| ⇧⌘H | Inicio |
| ⌘K | Buscar (con `>`, acciones; con `?`, en el historial de todas las sesiones) |
| ⌘J | Siguiente que te espera: primero la que pide permiso, después la que terminó hace más |
| ⌘1 … ⌘9 | Pestaña 1 a 9 del proyecto abierto |
| ⌃⌘1 … ⌃⌘9 | Proyecto 1 a 9, en el orden en que se ven (fijados, activos, apagados y «Terminales») |
| ⇧⌘] / ⇧⌘[ | Sesión siguiente / anterior (da la vuelta) |
| ⌘D | Ver otra sesión al lado (la última que usaste, o la que habías cerrado), o cerrar el panel que no tiene el teclado |
| ⌥⌘← / ⌥⌘→ | Pasar el teclado al panel izquierdo / derecho |
| ⌥⇧⌘← / ⌥⇧⌘→ | Mover la pestaña abierta un lugar (vista compacta) |
| ⌥⌘↓ / ⌥⌘↑ | Proyecto siguiente / anterior, en el mismo orden (da la vuelta) |
| ⌘F, ⌘G, ⇧⌘G, ⌘E | Buscar en la terminal, siguiente, anterior y usar la selección |
| ⌥⌘K | Limpiar la terminal (en los agentes se usa `/clear`) |
| ⌘+ (o ⌘=), ⌘−, ⌘0 | Agrandar, achicar y volver al tamaño normal del texto de las terminales |
| ⌘O | Agregar proyecto |
| ⌘Z | Deshacer lo último (archivar, quitar un proyecto, borrar un comando o quitar un MCP) |

Con el mouse, los botones laterales hacen lo mismo que ⇧⌘[ y ⇧⌘]: el de atrás va a la sesión anterior y el de adelante a la siguiente.

En la terminal: ⌥ más una letra compone ñ, tildes y @; ⌥←/⌥→ saltan de a palabras; Shift+Enter (o ⌥Enter) hace salto de línea en un agente; Esc frena el turno de un agente; ⌘clic abre la ruta o el enlace bajo el puntero.

Al saltar a una sesión con el teclado, el árbol se despliega hasta ella y la terminal toma el foco. En la vista compacta, al dejar el puntero encima de una pestaña se ve qué está haciendo o qué pide y su atajo, y en un proyecto, el atajo junto a su nombre; doble clic en una pestaña la renombra, y podés soltar carpetas en la barra de proyectos para agregarlas.

## Ajustes

*Havebee → Ajustes* tiene cuatro pestañas:

- **General**: apariencia de toda la app (seguir al sistema, oscuro o claro), idioma (como la Mac, español o English; se aplica al reiniciar Havebee, y lo que Havebee les escribe a los agentes va en ese mismo idioma), Claude, Codex y Grok en la terminal normal (para que la charla quede en el scroll), avisarle a la IA que existe el historial, mostrar el uso de Claude en su barra (de ahí salen también el modelo, el contexto y los límites de Claude que muestra Havebee, y el aviso del 90 %), un aviso si tu `notify` de Codex tiene un formato que Havebee no entiende y las actualizaciones (buscarlas y descargarlas solas).
- **Terminal**: fuente, tamaño (9 a 28 pt, también con ⌘+ y ⌘−), cursor, tema (seguir a la aplicación, oscuro o claro), qué hace la tecla ⌥ (escribir caracteres o funcionar como Meta), cuántos renglones avanza cada paso de la rueda del mouse (3 si no lo cambiás; el trackpad y los programas que usan el mouse quedan igual) y con qué editor se abren los archivos (Android Studio y Xcode se eligen solos según el proyecto). La apariencia de la app y la terminal se aplican al instante y pueden elegirse por separado.
- **Avisos**: si macOS tiene los avisos permitidos (con un botón a Ajustes del Sistema si no), si suenan (todos o ninguno), y si te avisa cuando termina algo en una Terminal: solo lo que tardó más de 10 segundos y terminó sin que la miraras. Dice qué fue y cuánto tardó, y «Falló» si se conoce el código de salida. Lo que cerrás vos (vim, less, ssh, Ctrl+C) no avisa. Abajo, «Contestar permisos de Claude desde el Inicio» (apagado): se aplica al abrir o reiniciar cada sesión de Claude.
- **Privacidad**: el aviso anónimo de uso (ver «Datos») y un botón que muestra en Finder la carpeta con tus datos.

## Historial que sobrevive a /clear

- **Cambiar de IA**: tocá el nombre de Claude, Codex o Grok en la barra y elegí «Continuar esta conversación con». Se conserva la misma pestaña, nombre e historial. Los mensajes anteriores se recuperan arriba en el scroll de esa misma terminal, también al reabrir Havebee; cada respuesta conserva su autor y queda una marca del cambio. Havebee detiene el agente anterior, guarda su conversación completa y abre la otra IA con un extracto reciente y acceso al historial completo; podés decirle «revisá el historial y seguí». Si el agente está trabajando, pregunta antes de cortarlo. El traspaso explícito comparte el contexto aunque el aviso general de historial esté desactivado y usa la terminal normal para mantener accesible el scroll. Por ahora está disponible entre Claude, Codex y Grok; Gemini todavía no le avisa a Havebee lo que habla.
- **Si Codex falla al consultar la cuenta durante el arranque**: Havebee reconoce el timeout de `account/read`, ofrece reintentar en el mismo chat y conserva el texto que Codex devuelve como «Unsent draft». El borrador sobrevive al reintento y al cierre de Havebee; podés copiarlo o descartarlo. No se incorpora al historial ni se manda solo.
- **Reanudar Codex**: los títulos y resúmenes automáticos no cambian el ID del chat ni aparecen como respuestas. Antes de abrirlo, Havebee comprueba que su conversación existe; si una versión anterior guardó un ID temporal, recupera la última conversación nativa registrada en ese mismo chat. Si ya no existe ninguna, conserva el historial y abre Codex con ese contexto, sin mandarle ninguna tarea. De cada turno se guarda solo su pedido: el aviso de Codex repite todos los anteriores que siguen en su contexto. Los registros auxiliares y esos pedidos repetidos que guardaban las versiones anteriores se limpian con una copia de respaldo.
- **En la terminal**: Claude, Codex y Grok corren en la terminal normal (no en su pantalla completa), así que después de `/clear` lo anterior sigue arriba en el scroll para leerlo y copiarlo. Al reanudar, Havebee repone lo anterior al último cambio de IA o `/clear`, y el agente dibuja su conversación actual. Los borrados de arranque no eliminan el historial recuperado. Para los otros agentes, si borran pantalla y scroll justo después de un Enter, Havebee manda lo que se veía al scroll con una línea divisoria. Cada terminal guarda 10.000 líneas; al recuperar una conversación, amplía la capacidad para incluir además el historial anterior.
- **Formato del historial recuperado**: tus mensajes aparecen con un borde azul y «Vos»; las respuestas, con el nombre de la IA y la hora. Títulos, negritas, listas, enlaces y bloques de código se dibujan con formato. Los adjuntos dicen «Imagen adjunta» y los prompts auxiliares de titulación no se muestran como parte de la charla. Los archivos originales se conservan completos.
- **Panel «Historial»** (en la barra de la sesión, ⌥⌘1): la conversación completa con Claude o Codex, también los mensajes intermedios de cada turno (de Grok, tus pedidos y sus respuestas finales), con Markdown y bloques de código para copiar, separada por día y con «Todo» o «Solo respuestas finales». «Tus pedidos» lista lo que escribiste, con la hora, y te lleva a ese momento. Marca cada `/clear` y cada corte (por ejemplo, «Se cortó: llegaste al límite de uso»). Havebee guarda su propia copia de los transcripts, así que sigue ahí aunque el agente borre sus archivos. Si estás al final, lo que llega se ve solo; si estás leyendo más arriba no se mueve, y un botón dice «↓ 2 mensajes nuevos». Tiene buscador, y el botón de los globitos busca lo mismo en todas las sesiones: abre ⌘K con `?` y lo que escribiste.
- **La IA también lo puede leer**: al arrancar, Havebee le dice a Claude (`--append-system-prompt`), a Codex (`developer_instructions`) y a Grok (`--rules`) dónde está el historial en Markdown y expone esa ruta en `HIVE_HISTORY_FILE`. Las instrucciones indican que «revisá el historial», «leé el historial» y «seguí» se refieren a ese archivo de la misma conversación.
- Se configura en *Havebee → Ajustes*. Gemini no avisa sus mensajes, así que su panel no tiene la conversación: ofrece copiar el scroll de la terminal.

Los archivos están en `~/Library/Application Support/Hive/history/`. Lo de una sesión eliminada pasa a `history/deleted/` y se borra a los 30 días.

## MCP

En el Resumen de cada proyecto, la sección **MCP** muestra los servidores del `.mcp.json` del repo: agregar, editar (doble clic) o quitar. Claude lo lee directo; Havebee se lo pasa también a **Codex** (`-c mcp_servers…`) y a **Gemini** (`GEMINI_CLI_SYSTEM_SETTINGS_PATH`) al abrir cada sesión. En un worktree que no tiene `.mcp.json`, Claude recibe el del repo con `--mcp-config`.

- **Sugeridos por stack** (en «Sugeridos»): Laravel (Boost, Herd, Nightwatch), Node (Playwright, Chrome DevTools), Next.js, Android/iOS, Xcode y Context7.
- **Globales**: los MCP que cada agente ya tiene configurados (Claude, Codex, Gemini), solo para verlos.
- Avisa si un MCP apunta a una ruta que no existe en tu Mac (por ejemplo, un `.mcp.json` armado en Windows).
- Si el `.mcp.json` tiene un error de sintaxis, Havebee lo avisa y no lo toca (no se pierde ningún servidor). El editor guarda exactamente lo que cargó, y el entorno se escribe como `CLAVE=valor`, uno por línea.

## Personalizar y ordenar

- **Proyectos**: cada uno recibe un color distinto y, si el repo tiene logo (`apple-touch-icon`, favicon, ícono de Android, Xcode o `Resources/AppIcon.png` / `.icns`), lo usa como ícono. Clic derecho → «Personalizar…» para cambiar nombre, color e ícono (logo, iniciales, símbolo, emoji o una imagen tuya). El logo de Havebee está disponible en [Resources/AppIcon.png](../Resources/AppIcon.png) y aparece en ese selector; «Elegir imagen…» abre la carpeta del proyecto.
- **Ramas**: clic derecho → «Color». Si no tienen, usan el del proyecto.
- **Orden**: arrastrá las pestañas en la vista compacta, ramas y sesiones en el sidebar, y proyectos en el árbol (dentro de su grupo) o en el riel (también para fijarlos, ver «Dos vistas»), o usá «Subir / Bajar» en el menú contextual (en las pestañas, «Mover a la izquierda», «Mover a la derecha» y «Poner primera»). Las pestañas y las sesiones del árbol se siguen: mover una pestaña reordena su rama, y ordenar en el árbol acomoda las pestañas de esa rama. «Volver al orden por rama» (clic derecho en una pestaña, o en el menú Sesión) las junta otra vez, y se puede deshacer. «Fijar arriba» deja un proyecto siempre primero.
- El cursor de cada terminal toma el color de su proyecto.
- Panel de cambios estilo VS Code («Cambios», en la barra de la sesión, ⌥⌘2): ícono por tipo de archivo, «Preparados» y «Sin preparar», doble clic abre el archivo.
- Claro u oscuro: en Ajustes → General elegís la apariencia de toda la aplicación, incluidas las barras, paneles y ventanas. En Ajustes → Terminal elegís si la terminal acompaña a la app o usa su propio tema.

Las sesiones siguen corriendo aunque cambies de sesión o cierres la ventana. Al salir de Havebee se cortan, pero al volver a abrir cada sesión de agente **retoma su conversación** (`claude --resume` / `codex resume`) cuando la seleccionás.

Si Claude, Codex o Grok estaban trabajando (o Claude quedó en pausa por el límite de uso), Havebee guarda ese pendiente también durante la ejecución (para cubrir una caída). Al reabrir esa conversación, le pasa un único mensaje de continuación al proceso que la reanuda. En el Inicio, «Quedaron a medias» las junta, y «Retomar las 3» las reabre de fondo, de a una y sin sacarte de ahí; cada una gasta de tu límite de uso. Las que no se pueden retomar (la carpeta está en otra rama, la rama se está preparando, no está su conversación) quedan ahí y dicen por qué, y las que están en otra computadora no aparecen. Incluye los workflows y subagentes que seguían pendientes al terminar el turno principal, y los turnos que terminaron esperando un comando en segundo plano (tests, un build, un render): al cerrar, esos comandos se cortan y nadie despertaría al agente. El mensaje pide revisar los resultados y procesos antes de retomarlos, y volver a correr solo los comandos que la tarea todavía necesita. No abre todos los chats ni relanza comandos del proyecto.

Un turno terminado, un corte por un error, un pedido de permiso/respuesta, Esc sin trabajo en segundo plano, Ctrl+C, Detener o Archivar cancelan la continuación automática. Antes de retomarla, Havebee revisa los hooks que quedaron sin procesar y el final del transcript de Claude/Codex, para no repetir una tarea que terminó justo al cerrar. Hace falta recuperar la conversación nativa: sin ella no manda el mensaje. La reanudación queda marcada en el historial y respeta los permisos del agente. Las sesiones guardadas por versiones anteriores, sin un pendiente registrado, no se reactivan por el solo hecho de tener historial. Gemini sigue recuperando el chat sin mandarle nada solo: Havebee todavía no tiene señales confiables de fin y permisos para ese proveedor.

## Estados en el sidebar

| Indicador | Significado |
|---|---|
| arco miel que gira | El agente está trabajando |
| punto verde | Terminó mientras no mirabas, un agente o un comando largo de una Terminal: te toca a vos |
| aro verde | Terminó y ya lo viste |
| «!» naranja | Necesita permiso o una respuesta |
| triángulo rojo | Se cortó por un error (el servicio caído, la cuenta vencida) o el agente se cerró solo: la tarjeta y una franja en la sesión dicen por qué y qué hacer |
| reloj gris | En pausa: Claude llegó al límite de uso. Dice cuándo se libera (si Claude lo informó) y si sigue solo |
| punto gris | Abierta, sin nada pendiente: una Terminal, o un agente al que todavía no le pediste nada |
| ⏹ | El proceso terminó; «Reanudar conversación» lo vuelve a abrir. Con «Deteniendo…» o «Reiniciando…», todavía se está cerrando |

Son los mismos íconos y colores en el sidebar, las pestañas, las tarjetas, el Inicio y el buscador. Lo que tenés abierto (el proyecto y, en el árbol, también la rama o la sesión) se marca en gris, sin color, así no se confunde con lo que está trabajando. Las ramas y los proyectos muestran un resumen de sus sesiones, más archivos modificados (±) y commits ↑ sin pushear / ↓ sin traer. Cuando una sesión termina, se corta, pide permiso o se cierra sola y no está a la vista (con dos paneles, cualquiera de las dos lo está), llega una notificación de macOS; al hacerle clic, Havebee abre esa sesión. Se cierra sola si el agente deja de correr (un error, falta de memoria) mientras trabajaba o te esperaba, sin que la hayas detenido ni salido con `/exit`; «Reanudar conversación» retoma lo que quedó a medias. El ícono del Dock muestra cuántas sesiones esperan. En una sesión de agente, Esc la saca de «Necesita permiso»; en Codex sale cuando él dice que siguió o que frenó, porque puede haber otro pedido esperando (si ya te fuiste, te avisa).

«En pausa» no suma al Dock ni avisa: Claude espera y sigue solo cuando se libera el límite. Si falta más de un día, si apagaste esa espera en Claude o si no se sabe la hora, llega un solo aviso (con una API key no hay hora ni espera: dice que reintentes en un rato). Si el límite ya se liberó y Claude no siguió (la Mac estuvo dormida, por ejemplo), la sesión pasa a «Tu turno» y la notificación dice cómo seguir. Archivarla o detenerla en ese momento pregunta antes, porque la tarea quedó a medias; reiniciarla (la retoma) o cambiar de IA, no.

Al detener o reiniciar un agente, tiene 8 segundos para guardar la conversación y cerrarse. Si no contesta, Havebee lo corta junto con lo que haya lanzado. Si pedís las dos cosas seguidas, vale la última.

## Cómo sabe Havebee qué hace cada agente

- **Claude Code**: se lanza con `--settings ~/Library/Application Support/Hive/claude-settings.json` (o `claude-settings-usage.json`, si está prendido el uso), que agrega hooks: `SessionStart`, `UserPromptSubmit`, `Notification` (leído según su tipo), `Stop`, `StopFailure` (el corte con su motivo), `PermissionRequest` (el pedido de permiso al instante) y `PreToolUse`, `PostToolUse` y `PostToolUseFailure`. Con el uso prendido suma un `statusLine` que guarda el contexto y los límites, y si ya tenías uno propio lo sigue mostrando. Una segunda opinión usa los mismos en su versión `-read-only`: suman `permissions.deny` para `Edit`, `Write` y `NotebookEdit`, `useAutoModeDuringPlan: false` y el bloqueo de «bypass permissions». Si contestás permisos desde el Inicio, se usan los mismos en su versión `-permissions`: suman otro hook de `PermissionRequest`, `hive-permission`, que le pasa el pedido a Havebee por un socket de `~/Library/Application Support/Hive/permissions` (solo de tu usuario) y espera la respuesta. Si Havebee está cerrada o no contesta en 3 segundos, termina sin decidir nada y queda el diálogo de la terminal. Tu configuración de Claude no se modifica.
- **Codex**: se lanza con `-c notify=[...]`. Lo demás va con sus propias opciones cuando las tiene: `--no-alt-screen` para que la charla quede en el scroll y, desde la 0.156, `--no-daemon`, que le saca la advertencia de cada arranque. Si ya tenías un `notify` en `~/.codex/config.toml`, Havebee lo sigue llamando igual (y Ajustes avisa si no entiende su formato). Que pide permiso, que ya lo resolviste, que pregunta algo al arrancar (si confiás en la carpeta, si querés actualizarlo) o que un error frenó el turno lo dice él mismo con una señal de la terminal (OSC 7501); en Claude y Grok esa señal se ignora, porque mandan sus hooks. Si le dejaste otro pedido en cola, sigue en «Trabajando» entre uno y otro y avisa una sola vez, cuando terminó todo. Los subagentes y los turnos internos que generan títulos o resúmenes se ignoran: no disparan «Tu turno», no reemplazan la respuesta ni cambian la conversación activa. El uso sale de su `token_count`.
- **Gemini**: no tiene hooks configurables desde afuera, así que su estado sale de la actividad de la terminal. Para reanudar, Havebee busca el chat que Gemini guardó en `~/.gemini/tmp` (el que empezó más cerca del arranque) y usa `gemini --resume <id>`; si no lo encuentra, arranca una sesión nueva.
- **Grok** ([Grok Build](https://docs.x.ai/build/cli/reference), el CLI de xAI; se instala con `curl -fsSL https://x.ai/cli/install.sh | bash`): se lanza con `--session-id <id>` la primera vez y con `--resume <id>` cuando Grok ya guardó la sesión en `~/.grok/sessions`, y con `--no-alt-screen` para que la charla quede en el scroll. El aviso del historial y el extracto al cambiar de IA van con `--rules`, que se suma a su prompt de sistema. Grok no acepta hooks por parámetro, así que Havebee instala los suyos en `~/.grok/hooks/hive.json` (`SessionStart`, `UserPromptSubmit`, las herramientas, `PermissionDenied`, `Notification`, `Stop`, `StopFailure` y `StopCancelled`). Llaman al puente solo dentro de Havebee: afuera, `HIVE_EVENT_BIN` no existe y corren `true`.
- El pedido y las opciones de una sesión nueva van como argumentos: `--model`, `--effort` y `--permission-mode` en Claude; `--model`, `model_reasoning_effort` y `--sandbox` (o `--approve-for-me`) en Codex; `--model`, `--reasoning-effort` y `--permission-mode` en Grok; y el pedido al final, después de `--`. Las opciones se pasan solo al empezar la conversación: al retomarla, cada agente vuelve con las suyas. A Claude se le repite el esfuerzo, que no guarda, y `--permission-mode manual` si estaba preguntando antes de cada cambio: si no, volvería con el `defaultMode` de tus ajustes. Si adentro de la sesión cambiaste el modo (⇧Tab), vale ese. Una sesión que seguís desde otra computadora no trae sus permisos: hasta que trabaje en esta, arranca con los que tenía acá o, si no elegiste ninguno, preguntando antes de cada cambio (`--sandbox read-only` en Codex). Con «Seguir igual» pregunta siempre, porque no se sabe con qué permisos estaba en la otra. Una segunda opinión vuelve siempre en solo lectura, también en otra computadora: `--permission-mode plan` en Claude y Grok, `--sandbox read-only` en Codex. Havebee no ofrece saltear todos los permisos. Los modelos de Codex y Grok salen de su propio `models_cache.json`.
- Claude, Codex y Grok avisan a través de `~/Library/Application Support/Hive/bin/hive-event`, que deja archivos en `events/` para que la app los lea.
- Qué está haciendo («Editando Order.php», «Corriendo php artisan test») sale de los hooks de herramientas de Claude y Grok, sin los pasos de sus subagentes, y cambia como mucho una vez por segundo. Antes de la primera herramienta se ve tu pedido. Codex y Gemini no lo cuentan.
- Como respaldo, si un agente marcado como «trabajando» deja de producir salida unos segundos, Havebee lo pasa a «Tu turno». No vale para un Codex que avisa por su señal que trabaja: ahí espera a que diga que terminó, salvo que ya haya avisado el fin de un turno y la terminal quede quieta medio minuto.

## Datos

Todo vive en `~/Library/Application Support/Hive/` (`state.json` guarda proyectos, ramas y sesiones). Si `state.json` no se puede leer, Havebee no lo pisa y te avisa; si está dañado, te dice dónde quedó la copia. Con la variable `HIVE_HOME` podés usar otra carpeta para hacer pruebas.

**Lo que Havebee manda por su cuenta** es esto, siempre a havebee.com:

- **Buscar versiones nuevas**, una vez por día (se apaga en Ajustes → General).
- **Un aviso anónimo de uso**, una vez por día, para saber cuánta gente la usa. Pide `https://havebee.com/downloads/ping` con cuatro datos: un número al azar que se crea en tu Mac, la versión de Havebee, la de macOS (por ejemplo, 27.0) y si es Apple Silicon o Intel. Nada de tus proyectos, rutas, charlas ni comandos, ni qué agentes usás.
  - La primera vez, Havebee lo cuenta en la ventana antes de mandar nada. Empieza con «Entendido», o al otro día si no contestaste.
  - Se apaga con «No enviar» o en Ajustes → Privacidad. Ahí no se manda nada más y se borra el número.
  - Sin conexión no insiste: prueba al otro día. Con `swift run`, los tests o `HIVE_HOME` no manda nada.
  - El servidor ve la IP del pedido, como cualquier página: queda en un registro técnico que se borra a los 14 días. En las estadísticas quedan ese número y los días en que se usó, sin la IP.
  - Está en `UsagePing.swift` (qué manda) y `UsageStats.swift` (cuándo).

Los agentes hablan con su proveedor, igual que en cualquier terminal.

## Arquitectura

El paquete tiene tres módulos, con dependencias en un solo sentido (`Hive` → `HiveKit` → `HiveCore`), y dos programas chicos que usan solo `HiveCore`:

| Módulo | Qué tiene | Depende de |
|---|---|---|
| **HiveCore** | Modelo, lógica pura e infraestructura sin UI. Compila en Swift 6 con concurrencia estricta. | Foundation, CryptoKit |
| **HiveKit** | `AppStore` (estado y coordinación), la terminal, los servicios del sistema y las vistas SwiftUI. También en Swift 6 estricto. | HiveCore, SwiftTerm |
| **Hive** | El punto de entrada (`HiveApplication.main()`), que conecta Sparkle. | HiveKit, Sparkle |
| **hive-host** | El guardián: el dueño de las terminales que siguen sin Havebee (viene apagado, ver el [plan](specs/agentes-que-siguen.md)). | HiveCore |
| **havebee-menu** | El ícono de la barra de menú mientras algo sigue sin Havebee. | HiveCore |

Principios:

- **Las decisiones son funciones puras en HiveCore**, el store solo las aplica:
  - `AgentEventInterpreter` decide qué hacer con cada evento de un agente.
  - `AgentActivity` cuenta qué está haciendo (y `ToolAction` lo pone en palabras).
  - `SilenceRule` decide cuándo un agente dejó de trabajar.
  - `LaunchPlanner` arma el comando y el entorno de cada sesión.
  - `WorktreeSync` agrega los worktrees creados por fuera.
  - `BranchPlanner` prepara las ramas.
  - `SwitcherIndex` resuelve el buscador (resultados, acciones y qué resaltar).
  - `SessionNavigation` y `ProjectTabs` deciden a dónde llevan los atajos (pestañas, sesión vecina, siguiente que te espera). `ProjectTabs` es la única fuente del orden de las pestañas, y `TabStrip` hace las cuentas de la tira: anchos, lugares y adónde cae la que arrastrás. `SessionPair` son las dos que se ven juntas en un proyecto, y `PaneSplit`, el ancho de cada panel.
  - `ProjectOrdering` ordena los proyectos (fijados, activos, apagados y «Terminales»), y `RailList` hace las cuentas del riel: lugares y adónde cae el que arrastrás.
  - `InterruptRule` decide cuándo preguntar antes de cortar una sesión, y `ConflictPrompt` arma la confirmación de un conflicto.
  - `BranchSituation` dice qué se puede hacer en una rama (worktree, principal, inactiva, a medias o sin carpeta).
  - `GitTimeouts` elige cuánto puede tardar cada llamada a git.
  - `GitLayout` y `GitStaleness` deciden qué hay que volver a leer de git según dónde avisó macOS que hubo cambios.
  - `SessionTitle` arma el nombre automático, `CommandLabel` la línea de lo que corre en una Terminal y `HistoryExport` arma la línea de tiempo del historial.
  - `WorktreeIncludes`, `HerdSites`, `EnvFile`, `ProjectScripts`, `SiteURL` y `RemoteHost` preparan los worktrees y los enlaces a Herd y a GitLab.
  - `ClearPreserver` es el filtro de `/clear`.
  - `ProjectTree` agrupa las consultas y los cambios sobre el árbol de proyectos.
- **Los efectos van detrás de protocolos inyectados** (`AppEnvironment`): `GitClient` (git real o falso), `DirectoryWatching` (los avisos de cambios en carpetas), `CommandRunning`, `ProcessStarting`, `SessionNotifying`, el reloj y el calendario, la carpeta de datos (`HivePaths`) y la de cada agente (`AgentStorage`). En la app se usa `AppEnvironment.live()`; en los tests, carpetas temporales y versiones falsas.
- **Nada bloquea el hilo principal:** git, el lanzamiento de las sesiones y las lecturas de disco corren en segundo plano. `ProcessCommandRunner` espera con un semáforo (no con `waitUntilExit`, que gira el run loop y provoca reentrada), lee stdout y stderr por pipes desde ese mismo hilo (sin archivos temporales ni hilos lectores), corta lo que se pasa de su límite de tiempo con todo su grupo de procesos y se puede cancelar a pedido (`CancellableWork`).
- **git se lee solo donde algo cambió:** `FSEventsDirectoryWatcher` anota en qué carpetas de los repos avisó macOS que hubo cambios. La revisión de cada 10 s corre `git status` solo en esas carpetas, y si cambió algo en `.git` (un commit, un checkout) relee la rama, las ramas y los worktrees de ese repo. Cada 5 minutos lee todo igual, por si macOS no avisó algo; lo mismo cuando Havebee cambia git.
- **JSON tipado** (`JSONValue`, `Sendable`) en lugar de `[String: Any]`.
- `AppStore.init` solo carga el estado; los servicios en segundo plano arrancan con `start()`.

## Tests

```bash
scripts/test.sh                              # todo
scripts/test.sh HiveCoreTests                # solo el core (unos 3 s)
scripts/test.sh StoreProjectOrder            # cualquier filtro
scripts/test.sh --snapshots /tmp/capturas    # además guarda capturas de cada vista, en claro y en oscuro
```

- **HiveCoreTests** (Swift Testing, en paralelo): el modelo y la migración de estados viejos; el árbol de proyectos y su orden; los parsers de git (status v2, renombres, conflictos); git real sobre repos temporales (worktrees, checkout, diffs, ramas remotas, límites de tiempo); la preparación de ramas (archivos a copiar, Herd, `.env`, scripts); los eventos de cada agente; la regla del silencio; los comandos de lanzamiento; MCP (lectura, escritura, archivos rotos, editor); el historial, los transcripts y la búsqueda; el uso y los límites; el estado guardado; el puente de eventos ejecutando el script de verdad; las conversaciones previas de cada agente; el teclado de la terminal, los enlaces y las rutas para pegar; el filtro de `/clear`; el buscador; las sugerencias; los logos; los procesos y las rutas.
- **HiveKitTests**:
  - el `AppStore` completo con git real, carpetas temporales y avisos y procesos falsos: proyectos, ramas, checkout, sesiones, eventos, avisos, archivar, quitar y deshacer, confirmaciones, orden y fijados, comandos, remotos, MCP y persistencia
  - la terminal con procesos reales (teclado, soltar y pegar, enlaces, menú, procesos en primer plano)
  - los menús y atajos, y el contraste de los colores en claro y en oscuro
  - cada pantalla y hoja dibujada en una ventana fuera de pantalla, en claro y en oscuro

Ningún test lee tu estado real ni usa `UserDefaults.standard`. Más detalle en el [registro de octubre](MEJORAS.md#5-cómo-probarlo).

## Código

SwiftUI, [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) y [Sparkle](https://sparkle-project.org), compilado con Swift Package Manager.

Los logos de los agentes son SVG dentro del código (`HiveKit/Views/LogoAssets.swift`), así funcionan igual en la app, en `swift run` y en los tests. Son marcas de sus dueños: Claude y Grok, de [LobeHub Icons](https://github.com/lobehub/lobe-icons) 1.95.1; Codex, de LobeHub Icons (sin el fondo blanco y con los arcos reescritos para que CoreSVG los dibuje bien); Gemini, de [Dashboard Icons](https://github.com/homarr-labs/dashboard-icons). Grok se dibuja en el color del texto, así se ve en claro y en oscuro. Las licencias completas están en [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

Para probar la app sin tocar tu estado real: `HIVE_HOME=<carpeta> swift run Hive`.


## Licencia y participación

Código y documentación propios: copyright © 2026 Luciano Sánchez y colaboradores, bajo [GPL-3.0-only](../LICENSE). Los componentes de terceros conservan sus [licencias y avisos](../THIRD_PARTY_NOTICES.md). La licencia del código no concede derechos sobre las marcas; ver [TRADEMARKS.md](../TRADEMARKS.md).

Las contribuciones se reciben por pull request, con revisión del mantenedor y certificación DCO. Ver [CONTRIBUTING.md](../CONTRIBUTING.md) y [GOVERNANCE.md](../GOVERNANCE.md). Para problemas de seguridad, seguir [SECURITY.md](../SECURITY.md).
