# Spec: Que los agentes sigan trabajando sin Havebee abierta

Estado: **aprobado** (22/12/2026). Etapas 1 a 4 programadas; el ajuste viene apagado (ver 5.2). ⌘Q pregunta (H1). Es la idea 1 de `docs/MEJORAS.md`.

## 1. Objetivo

Hoy, cerrar o actualizar Havebee corta a todos los agentes, las terminales y los comandos. Al volver, los agentes retoman la conversación, pero lo que estaba corriendo se pierde.

Con esto:
- **actualizar o reiniciar Havebee no corta nada**;
- **si Havebee se cierra por un error**, los agentes ni se enteran;
- **podés cerrarla** y dejar algo largo trabajando.

## 2. Cómo se usa

- **Al actualizar:** «Reiniciar ahora» deja de tener costo. Se cierra, se abre y cada terminal está como la dejaste.
- **Al cerrar con ⌘Q** y algo trabajando, pregunta: «Dejarlos trabajando» o «Cortar todo». Se puede recordar la respuesta.
- **Con Havebee cerrada y algo corriendo**, queda un ícono en la barra de menú con cuántos trabajan y cuántos te esperan. Un clic abre Havebee; desde ahí también se corta todo.
- **Sin nada corriendo no queda nada prendido.**

**Lo que no cambia:** si apagás la Mac o cerrás tu sesión de macOS, se corta todo y después se retoma como hoy. Si la Mac se duerme, los agentes se pausan con ella.

**A tener en cuenta:** un agente que sigue trabajando sigue gastando tu límite. Por eso el ícono y la pregunta.

## 3. Por dentro

- **El guardián** (`hive-host`), un programa chico adentro de Havebee.app, es el dueño de las terminales. Havebee se conecta a él, y si se va, él sigue.
- **Un solo lector.** El guardián es el único que lee cada terminal. Guarda lo último que salió (unos 4 MB por sesión, solo en memoria) y se lo manda a Havebee. Al volver, la pantalla se rearma con eso.
- **Havebee escribe directo.** El guardián le presta la terminal ya abierta, así que el teclado, el tamaño y «qué está corriendo» andan como hoy.
- **Quién puede conectarse:** solo tu usuario, por un socket en una carpeta privada, y solo un programa firmado por Havebee. No escucha en la red.
- **Versiones:** si Havebee se actualiza y el guardián viejo todavía tiene sesiones, las sigue atendiendo. Las nuevas van al guardián nuevo, y el viejo se apaga al quedar vacío.
- **Avisos de los agentes:** hoy ya se escriben en archivos, así que lo que pasó con Havebee cerrada se lee al abrir.
- **Ensayado el 22/12/2026** con un programa mínimo: la app se cortó de golpe, la terminal siguió 3 segundos sola y la app siguiente recibió las 60 líneas sin perder ninguna. También anduvieron escribir, cambiar el tamaño y saber cómo terminó.

## 4. Decisiones

| # | Decisión | Opciones |
|---|---|---|
| H1 | Qué hace ⌘Q con algo trabajando | **Pregunta, y se puede recordar (recomendado).** Siempre los deja. Siempre corta, como hoy |
| H2 | Con Havebee cerrada | **Ícono en la barra de menú mientras haya algo corriendo (recomendado).** Nada a la vista |

## 5. Etapas

| Etapa | Qué | Se acepta si |
|---|---|---|
| 1 | **Los permisos de macOS**, que es la duda más grande: que el micrófono, las carpetas y el llavero sigan andando para un agente cuyo Havebee ya se cerró | Probado con la app firmada. Si macOS no lo permite, se frena acá y te lo cuento |
| 2 | El guardián y la reconexión, con el ajuste apagado | Con cortes a propósito no se pierde ni se repite nada. Escribir y ver salida es igual de rápido que hoy |
| 3 | Actualizar y reiniciar sin cortar | Claude, Codex, Grok, una Terminal y un comando siguen después de actualizar de verdad |
| 4 | ⌘Q, el ícono y la pregunta | No queda ningún proceso suelto después de «Cortar todo» |
| 5 | Prendido para todos | Una semana de uso tuyo sin problemas |

### 5.1 Qué dejó la etapa 1 (22/12/2026, macOS 27)

Probado con programas firmados con el certificado de Havebee, que solo consultaban los permisos: no pedían ninguno ni grababan nada. Un programa suelto, sin relación con Havebee, daba «sin permiso»: la consulta distingue.

| Caso | Micrófono y carpetas de la terminal |
|---|---|
| Havebee se cierra y el guardián sigue | **Siguen** |
| La app se borra o se reemplaza (actualización), y el guardián corría desde ella | **Se pierden todos** |
| Lo mismo, con el guardián corriendo desde una copia propia | **Siguen** |
| La copia es un programa pelado, aunque lleve la firma y el identificador de Havebee | No los tiene nunca |

El llavero y la sesión de macOS también siguen: el guardián no los pierde al cerrarse la app.

De ahí sale cómo se arma:
- El guardián va en un paquete chico (`guardian.bundle`) con el identificador y la firma de Havebee, y corre desde una copia en la carpeta de datos, una por versión. Con la extensión `.bundle`, macOS no lo cuenta como otra Havebee.
- Se abre como responsable de sí mismo, así macOS no depende de que Havebee siga viva para saber de quién son los permisos.
- Nadie más le puede pedir que abra programas: heredarían los permisos de Havebee. Por eso revisa la firma de quien se conecta.

### 5.2 Qué quedó en las etapas 2 a 4 (22/12/2026)

Se prende en Ajustes › General › Agentes, «Que sigan trabajando sin Havebee». Vale para lo que se abra desde ahí. Apagado, todo es como antes.

| Al… | Qué pasa |
|---|---|
| actualizar, o reiniciar por el idioma | Todo queda como estaba, también lo que dejaste escrito en una terminal |
| cerrar con ⌘Q y algo trabajando | Pregunta. «Dejarlos trabajando» deja solo lo que está haciendo algo; lo demás se cierra y se retoma como siempre |
| cerrarse por un error | Sigue todo. Al volver, lo que sabe Havebee de cada terminal es de hace un segundo como mucho |
| salir de tu sesión de macOS o apagar la Mac | Se corta todo, dejando que los agentes guarden |

- **Al volver**, la pantalla se rearma con lo que salió, en el tamaño que tenía. Mientras tanto no suena, no copia nada ni contesta. Lo que contaron los agentes se aplica junto, con un solo aviso por sesión.
- **Una conversación no se abre dos veces.** Si al volver el guardián tarda en contestar, o todavía está cerrando algo que cortaste, abrir esa sesión espera hasta 20 segundos.
- **El ícono** lo pone el guardián a los 5 segundos sin Havebee, y se va cuando vuelve o cuando ya no corre nada. Si se cierra antes de tiempo, vuelve al minuto.
- **Si el guardián no se puede abrir o no contesta en 5 segundos**, la terminal es de Havebee, como hoy.
- **«Cortar todo»** en una Terminal corta también lo que dejó corriendo de fondo. Aunque lo hayas elegido para siempre, pregunta si se pierde algo que escribiste.
- **Quién pide:** el guardián saluda con unos bytes al azar, y Havebee los devuelve con su pedido. En ese momento comprueba otra vez la firma, para que nadie deje un pedido escrito y después se haga pasar por Havebee. Un programa tuyo que quiera los permisos de Havebee tiene caminos más fáciles (tu `.zshrc`, por ejemplo): esto es para que el guardián no agregue uno.

Comprobado con las piezas firmadas (sin abrir la app): se reconocen entre sí, rechazan a un programa con otra firma, y la terminal sigue aunque se borre Havebee.app. Escribir no tarda más que hoy, y 60 MB de salida tardan parecido.

Falta para la etapa 5:
- usarlo con agentes de verdad y actualizar Havebee con ellos trabajando;
- salir de tu sesión de macOS con Havebee ya cerrada y agentes trabajando: que macOS le avise al guardián solo se ve haciéndolo;
- que el ícono se entere de un permiso que pide Codex. Codex solo lo dice por la terminal, que con Havebee cerrada nadie interpreta: figura como trabajando. Claude y Grok avisan por archivos y andan bien.

## 6. Riesgos
- **Toca el corazón de la app.** Cada sesión pasa por ahí, así que va detrás de un ajuste hasta la etapa 5 y se puede volver al modo de hoy.
- **Procesos olvidados.** Un guardián que no se apaga gasta batería y límite. Tiene que quedar siempre a la vista y apagarse solo.

## 7. Más adelante
Es la base para usar Havebee desde el navegador (`control-desde-el-navegador.md`) sin depender de que la ventana esté abierta.
