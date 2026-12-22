# Spec: Tus dispositivos

Estado: **borrador, esperando aprobación**. No se programa nada hasta que esté aprobado.

**Actualización (22/11/2026):** la pieza B y el camino por iCloud los reemplaza la cuenta de Havebee, en `cuenta-havebee.md`. La pieza A sale en la 0.1.3 tal como está acá.

## 1. Objetivo

Trabajás en varias computadoras, como la de la oficina y la de tu casa, y querés que Havebee sea el mismo en todas. Son dos piezas:

| Pieza | Qué resuelve | Orden |
|---|---|---|
| **A. Seguir una sesión en otro dispositivo** | Pasás una sesión con su conversación, su historial y tu trabajo sin subir, y la seguís en la otra | Primero, porque está casi hecha |
| **B. Configurar un dispositivo** | La otra computadora tiene tus proyectos, sus comandos, sus MCP y cómo se arrancan, y se mantiene sincronizada | Después, con su propio detalle aprobado antes de programarla |

Es **solo para vos, en tus computadoras**.

## 2. Alcance y límites

- **Sin cuentas ni servidor, por ahora.** El transporte es tu iCloud Drive, con la misma cuenta de Apple en todas tus Macs. Si no usás iCloud, sirve una carpeta que sincronicen todas (Dropbox, Google Drive).
- **Transporte intercambiable.** El transporte queda aislado: más adelante se puede cambiar por un servicio con tu cuenta sin rehacer las piezas A y B.
- **Las cuentas de los agentes son de cada máquina.** En cada una iniciás sesión en Claude y Codex. Havebee nunca toca credenciales.
- **Formatos portables, pensando en Windows.** Se usa JSON, con rutas relativas a tu carpeta personal o al proyecto, y nada que exista solo en macOS. La versión de Windows (otra app, más adelante) tiene que poder leerlos.
- **Nunca viajan:**
  - `.env` y claves;
  - los datos de la base local;
  - los borradores: lo que escribiste y no llegó al agente;
  - las dependencias (`vendor`, `node_modules`);
  - lo que está corriendo.

**Fuera de este spec:**
- cuentas, licencia y la versión premium;
- la versión de Windows;
- compartir la configuración con un equipo.

## 3. Pieza A: seguir una sesión en otro dispositivo

### 3.1 Cómo se usa

**En la computadora donde estás:**

1. Elegís **Archivo › Seguir en otro dispositivo…**, o la misma opción en el menú de una sesión.
2. Aparece la lista de sesiones. Vienen marcadas las abiertas y las que usaste en las últimas 12 horas.
3. Havebee cierra las sesiones elegidas y las guarda en un paquete. Si un agente estaba trabajando, lo anota para que en la otra lo puedas retomar.
4. Muestra «Subiendo a iCloud… no apagues esta Mac» hasta que el paquete termina de subir.
5. Las sesiones quedan marcadas **«En tu otro dispositivo»** y acá no se abren. Cada una tiene «Retomar acá igual».

**En la otra:**

1. Al abrir Havebee aparece un aviso: «Llegaron 3 sesiones de “Mac de la oficina”». También está **Archivo › Traer de otro dispositivo…**.
2. Elegís cuáles traer. Para cada sesión, Havebee:
   - busca el proyecto por su remoto de git y, si no está, lo clona en la misma ruta dentro de tu carpeta personal (decisión A2);
   - deja la rama en el mismo commit; si era un worktree, lo crea como «Nueva rama» (copia el `.env` de la carpeta principal y corre la preparación de Laravel);
   - aplica los cambios sin commitear y los archivos nuevos;
   - pone la conversación donde la busca el agente y la abre con `--resume`. Si estaba trabajando, no se abre: queda en el Inicio, en «Quedaron a medias», y sigue cuando tocás «Retomar» (decisión A1).

**La vuelta** es igual. Si la carpeta de origen quedó como la dejaste, se reemplaza por lo que trae. Si la tocaste en el medio, lo tuyo queda en un `git stash`.

### 3.2 Por dentro

**El paquete** es una carpeta en `iCloud Drive/Havebee/Sesiones en camino/<id>/`:

```
manifest.json              sesiones, dispositivo de origen, proyecto, rama, carpeta y commit
<sesión>/code.bundle       git bundle: los commits que no están en ningún remoto y los cambios sin commitear
<sesión>/claude/…lzfse     la conversación comprimida (Claude con sus subagentes, Codex o Grok)
<sesión>/history/…lzfse    el historial de Havebee de esa sesión
```

- **Cambios sin commitear:** se guardan en un commit aparte, armado con un índice temporal. Tu índice y tu carpeta no se tocan.
- **Paquete completo:** se arma en una carpeta local y recién al final se mueve a iCloud, así nunca se ve uno a medias. Antes de traerlo, la otra computadora verifica el tamaño de cada archivo.
- **Rutas distintas:** en la conversación se reemplazan solo los campos `"cwd"` por la carpeta de la otra máquina.
- **Identificación:** cada dispositivo tiene un identificador propio y su nombre. Así no te ofrece lo que mandaste vos.
- **Qué lleva el paquete:** solo lo personal. La configuración compartible es de la pieza B.

### 3.3 Reglas para no perder trabajo ni exponer datos

1. **Los commits nunca se pisan.** La rama solo avanza. Si diverge, no se trae y te avisa que la juntes con git.
2. **Los cambios locales van a un `git stash`.** La única excepción: si son idénticos a lo que mandaste, se reemplazan sin guardar.
3. **Respaldo de 14 días.** Las conversaciones e historiales que se reemplazan quedan guardados 14 días.
4. **No se tocan:**
   - las carpetas con sesiones o comandos corriendo;
   - una carpeta que existe y es otra cosa.
5. **Lo ignorado por git (`.env`) nunca sube.** Un archivo con claves que no esté en `.gitignore` sí viaja, como cualquier archivo nuevo.
6. **Privacidad:**
   - Las conversaciones van a tu iCloud.
   - Apple las cifra en tránsito y guardadas, y de punta a punta solo con «Protección de datos avanzada».
   - El paquete se borra apenas lo traés.
7. **iCloud se revisa solo después de usar la función.** Havebee no lo revisa sin que la hayas usado una vez en esa computadora, porque macOS puede pedir permiso.

### 3.4 Decisiones de la pieza A

| # | Decisión | Estado |
|---|---|---|
| A1 | Una sesión trabajando al pasarla | **Decidido:** se corta y sigue sola en la otra. **Cambió en la 0.2:** la carpeta no está cifrada y un paquete armado a mano podría poner a trabajar a un agente, así que por acá sigue recién cuando tocás «Retomar». Por la cuenta sigue sola |
| A2 | Un proyecto que hubo que clonar | **Decidido:** solo se clona y se avisa que falta el entorno, hasta que exista la pieza B |
| A3 | Transporte | **Decidido:** iCloud Drive, con opción de otra carpeta sincronizada |

## 4. Pieza B: configurar un dispositivo (resumen)

Esta pieza se detalla en este mismo spec y se aprueba antes de programarla. Por ahora, la idea:

**Qué se sincroniza:**
- tus proyectos, con su remoto, su ruta relativa a tu carpeta personal, su color, ícono y si están fijados;
- sus comandos;
- cómo se arranca cada uno: sitio de Herd y preparación de Laravel;
- tus ajustes de Havebee.

Los MCP de cada proyecto ya viajan con git (`.mcp.json`).

**Cómo se usa:**
1. La primera vez que abrís Havebee en otra computadora, te ofrece «Configurar este dispositivo con lo de “Mac de la oficina”».
2. Elegís qué proyectos clonar.
3. Havebee los clona, los agrega y los prepara.
4. Después, la configuración se mantiene sincronizada entre tus dispositivos.

**No se sincroniza:** claves, las cuentas de los agentes ni las conversaciones (esas viajan solo con la pieza A, cuando las mandás).

**Decisiones abiertas para cuando la detallemos:**
- si la sincronización es continua en las dos direcciones, o se trae a pedido;
- qué pasa si cambiás lo mismo en dos computadoras;
- si preparar un clon nuevo corre la instalación (composer, npm).

## 5. Plan de implementación

| Fase | Qué | Criterio de aceptación |
|---|---|---|
| A1. Núcleo | Armar y leer el paquete; mover el código con git; instalar las conversaciones | Tests con repos reales: ida, vuelta, rama divergida, stash, carpeta ocupada, Codex, paquete incompleto |
| A2. App | Mandar, recibir, estado «En tu otro dispositivo», «Retomar acá igual» | Tests del store: la sesión mandada no se lanza; la traída se lanza con `--resume` y, si estaba trabajando, sigue recién con «Retomar»; en la vuelta se reemplaza |
| A3. Interfaz | Hoja de mandar y traer, aviso de llegada, menús | Revisión visual en claro y oscuro |
| A4. Prueba real | Tus dos Macs de verdad, con iCloud | Ida y vuelta de una sesión de Claude y una de Codex en un worktree de Laravel |
| A5. Publicación | README, notas, versión 0.1.3 | Solo con tu aprobación |
| B0. Spec | Detallar la pieza B | Tu aprobación |
| B1… | Se definen en B0 | — |

## 6. Estado actual

| Fase | Estado |
|---|---|
| A1. Núcleo | Hecha: 15 tests con repos reales |
| A2. App | Hecha: 6 tests del store (mandar, no se abre acá, se trae con `--resume` y sigue con «Retomar», vuelta sin stash, «Retomar acá igual», sin carpeta) |
| A3. Interfaz | Hecha: hoja de pasar y traer, aviso de llegada, sesión «En tu otro dispositivo», menús (Archivo, sesión y Acciones). Revisada en claro y oscuro con capturas |
| A4. Prueba real | Pendiente: necesita la app instalada en tus dos Macs |
| A5. Publicación | Sale escondida en la 0.1.3 (decidido el 7/12/2026): no aparece en los menús hasta pasar A4. Para la prueba, en cada Mac: `defaults write com.lucianosanchez.hive handoffAvailable -bool true` |

La suite completa pasa (1023 tests). No hay nada commiteado ni publicado.
