# Spec: Arreglos de seguridad de la cuenta (antes de C3)

Estado: **aprobado** (23/11/2026), con las decisiones de abajo.
- **A1, A2 y A3 hechos.** Las revisiones están en `Handoff.validate`, `Handoff.inside` y compañía (`HandoffSafety.swift`), y se usan en el importador, que es por donde pasa todo, en iCloud y en la cuenta. Lo que pediste se guarda en `requested`, con un día de validez. Tests en `HandoffSafetyTests` y `StoreFollowTests.unrequested`.
- **A4 y A5 hechos.** Con la clave en el llavero, la app recién se sale si el servidor sigue diciendo que esta computadora no está en la cuenta durante 5 minutos; una respuesta buena en el medio vuelve a empezar la cuenta (`signOutConfirmation`, test `confirmsSignOut`). Al salir, o cuando la sacan, se borra del estado de la sincronización todo lo de las otras computadoras: los campos de sus sesiones, los proyectos que no están acá, lo que se bajó y lo anotado de sus archivos. También las copias del historial, las copias del estado y las de `handoff/account-backups`, donde ahora van las copias de lo que pisa una sesión que llega por la cuenta. Lo de esta computadora queda: al volver a entrar se baja lo demás y nada se marca como quitado (tests `signOut` y `roundTrip`).
- **A6 hecho, menos el llavero.** Los campos con la hora más de un día adelantada no entran al juntar (`SyncDocument.merged(with:now:)`, test `futureStamps`). El pedido de emparejamiento vence en la computadora nueva a los 15 minutos y se cancela en el servidor (test `expiresHere`). La pantalla de aprobar dice «Aprobá solo si estás frente a esa computadora». **El llavero queda como está (D-SEC5):** probado el 23/11/2026 con una app de prueba firmada con el Developer ID, el permiso `keychain-access-groups` sin perfil de aprovisionamiento hace que macOS cierre la app al abrir (código 137), y con `com.apple.security.application-groups` el llavero con protección de datos contesta -34018 (falta el permiso). Hace falta un perfil «Developer ID» con el App ID registrado en la cuenta de desarrollador, metido en la app como `Contents/embedded.provisionprofile`.
- **A7 hecho** (0.2): `SessionStart.restricting`, que se usa al instalar cualquier sesión que llega, por la cuenta o por iCloud. Tests en `SessionStartTests.restricting` y `StoreHandoffTests.tamperedStart`. Los permisos que trae la conversación: `SessionStart.arriving`, con `SessionStartTests.arriving` y `StoreHandoffTests.conversationPermissions`. El agente: `Handoff.validateAgent`, con `StoreHandoffTests.tamperedAgent`. La tarea a medias por la carpeta: `PendingAgentWork.onlyIfAsked`, con `StoreHandoffTests.receiveResumes`.
- **S2 a S7 hechos en el servidor** (commits de `havebee-api` del 23/11/2026, 71 tests):
  - **S2:** en producción no arranca sin `HAVEBEE_EMAIL_PEPPER`. El texto de la página de privacidad queda para C7.
  - **S3:** sacar una computadora o salir borra sus subidas a medias con sus archivos; `havebee:prune --orphans` (cada día a las 4:30) borra los archivos sueltos; cada objeto cuesta 4 KiB fijos mientras exista; topes de 20 computadoras, 32 subidas abiertas y 200.000 objetos por cuenta.
  - **S4:** los intentos se anotan de a uno antes de comparar; el código lo usa solo quien lo borra; valen los dos últimos; por mail, 20 códigos y 50 intentos por día; IPv6 por /64; tope general por hora (`HAVEBEE_CODES_PER_HOUR`, 300) con un aviso al admin; borrar tiene sus propios topes; el asunto va sin el código.
  - **S5:** las IPs se mezclan con una sal al azar de cada día que vive solo en la caché; la limpieza borra la caché vencida; los tokens no anotan `last_used_at`. Redis va en S8.
  - **S6:** las subidas se traban mientras se cierran y la cuota se revisa con la cuenta trabada; los mails que fallan se anotan sin la dirección (y contestan 503 si esperás el código); números de parte raros dan 422. Los límites de recuperar y de códigos para borrar ya eran por computadora.
  - **S7:** siempre a las 72 horas, con mail que dice si lo pidió una computadora aprobada. En la app: el aviso «Tu cuenta se va a borrar el …» en todas las computadoras (una vez por pedido) y el de Ajustes › Cuenta con «Cancelar el borrado».
- **S8 hecho:** la lista para ponerlo en internet está en «Ponerlo en internet» del README de `havebee-api`. Para la caché recomienda memcached, que vive solo en memoria, porque el Redis del servidor es compartido.
- **Probado todo junto** contra el servidor de verdad en local (23/11/2026): las 7 pruebas de dos computadoras y la de la cuenta pasan. La app muestra mensajes para los errores nuevos del servidor.
- **S1 hecho.** Se sacaron `POST /devices/activate` y la prueba de la clave; el kit da su propia prueba (`docs/protocolo-cuenta.md`, secciones 3 y 7, y el ejemplo 9.4). El aviso «Entró una computadora nueva a tu cuenta» dice si fue con el kit. Probado también contra el servidor de verdad en local, incluida una computadora sacada que vuelve a entrar con el mail y no queda aprobada. Sale de dos revisiones independientes, una del servidor (`havebee-api`) y otra de la app (`HiveCore/Account`, el instalador de sesiones y la sincronización). Los hallazgos graves están confirmados leyendo el código, y los de rutas también con una prueba.

## Qué está bien

- **El cifrado.** El servidor solo, aunque fuera malicioso, no puede leer nada ni cambiarlo sin que se note:
  - cada paquete usa AES-256-GCM con una clave propia derivada con HKDF;
  - los datos autenticados atan el id del objeto, la generación y la parte;
  - no se puede cambiar un objeto por otro, cortarlo, reordenarlo ni volver a una versión vieja ya vista.
- **El emparejamiento.** El servidor no puede meter su propia clave en el medio.
- **El kit** tiene 128 bits.
- **Las claves y el token** van solo al llavero, sin sincronizar con iCloud.
- **El servidor separa bien las cuentas:** con una cuenta no se llega a los datos de otra.
- **Las rutas de los archivos del servidor** las arma el servidor mismo.
- **Sacar una computadora** le corta el token en el momento.

## Qué hay que arreglar

### La app (Hive)

**A1. Rutas al instalar una sesión.** Crítico.
- **El problema:**
  - El nombre del paquete (`lease.transfer`) se usa como carpeta sin revisarlo (`AppStore+Follow.swift:263`). Con `../../..` se borra o se escribe en cualquier carpeta.
  - Las rutas de los archivos del paquete se pegan a `~/.claude`, `~/.codex`, el historial y `~/.grok` sin revisarlas (`HandoffImporter.swift:361`). Con `../Library/LaunchAgents/x.plist` se instala un programa que corre al iniciar la sesión de la Mac.
  - Pasa lo mismo con las conversaciones que se bajan para «Seguir igual» y con la pieza A por iCloud o Dropbox (ahí hace falta un clic).
- **El arreglo:**
  - el paquete solo se acepta si su nombre es un UUID;
  - en `install`, que es por donde pasa todo, se rechazan las rutas absolutas, las vacías y las que tengan `.` o `..`;
  - después de resolver enlaces simbólicos, el destino tiene que quedar dentro de su carpeta; lo mismo con `stored` y `bundle`;
  - las referencias de las conversaciones tienen forma fija por lugar, por ejemplo `claude/<uuid>.jsonl`.

**A2. Solo se instala una sesión que pediste.** Crítico.
- **El problema:** hoy se instala cualquier lease que diga que la sesión es de esta computadora (`AppStore+Follow.swift:230`). Quien tenga la clave y una computadora aprobada puede mandar sesiones que nadie pidió. Eso cambia de rama en tu carpeta, aplica sus cambios, clona un remoto suyo y corre la preparación del proyecto (`artisan`, `npm install`), o sea, código suyo.
- **El arreglo:**
  - solo se instala si esta computadora tiene un pedido abierto para esa sesión: «Seguir acá» o «Seguir igual», guardado con su hora;
  - lo demás se ignora; hoy no existe «mandar a otra computadora», así que no se pierde nada;
  - al clonar, el remoto tiene que ser https, ssh o `git@`, la carpeta tiene que estar dentro de tu carpeta personal sin `..`, y va `--` antes de los argumentos (también para «Clonar» un proyecto de otra computadora).

**A3. Datos mal armados no cierran la app.**
- **El problema:** tamaños como `[Int.max, 1]` o `[n+1, -1]` en la lista del paquete hacen que la app se cierre en cada vuelta de la sincronización (`SessionLease.swift:83`), y con ella todas las terminales.
- **El arreglo:**
  - en esa lista se revisa cada tamaño contra lo que queda, con suma sin desborde y un tope de entradas;
  - en lo que llega del servidor hay topes al tamaño de cada parte y a la cantidad de partes (`ObjectVault`, `AccountAPI`).

**A4. Un error del servidor no borra la llave de una.**
- **El problema:** con cualquier respuesta 401 la app borra la clave de la cuenta del llavero (`AccountModel.swift:472`). Un proxy mal configurado alcanza para sacar a todos de la cuenta.
- **El arreglo:** antes de olvidar la clave se vuelve a preguntar un rato después, y recién si el servidor sigue diciendo lo mismo durante 5 minutos se sale.

**A5. Al salir de la cuenta se borra todo lo que vino de ella.**
- **El problema:** hoy al salir quedan en el disco:
  - `sync/projects.json`, con los nombres y el último mensaje de las sesiones de otras computadoras;
  - `sync/objects.json`, `files.json`;
  - `backups/history`;
  - las copias del estado hechas con la cuenta activa;
  - las copias de `handoff/backups` de las instalaciones desde la cuenta.
- **El arreglo:** se borran todas al salir o cuando sacan esta computadora. Las sesiones de esta computadora quedan, como hasta ahora.

**A6. Menores.**
- **Horas del futuro:** un cambio que llega con la hora muy en el futuro no le gana para siempre a los demás. Se acepta como mucho el margen de reloj permitido.
- **Llavero:** la clave pasa al llavero con protección de datos, el de iOS, que no viaja con Time Machine ni con el Asistente de migración. Hace falta el permiso `keychain-access-groups` y mover la clave que ya está. Se prueba con un DMG firmado antes de publicar.
- **Pedido de emparejamiento:** la computadora nueva lo da por vencido sola a los 15 minutos.
- **Aprobación:** la pantalla de aprobar dice «Aprobá solo si estás frente a esa computadora».

**A7. Una sesión que llega no elige cómo arranca el agente.**
- **El problema:** desde la 0.2 una sesión guarda con qué arranca (el pedido, el modelo, el esfuerzo y los permisos), y al instalarla se aceptaba lo que trajera el paquete. Uno armado a mano podía mandar un pedido solo, con permisos «Automático», apenas abrías la sesión.
- **El arreglo:** de lo que llega se toma solo lo que restringe:
  - los permisos «Solo lectura» y «Preguntar antes de cada cambio», si los de esta computadora dejaban hacer más;
  - que es una segunda opinión, o sea, que va en solo lectura. No se le cree sobre cuál sesión: elegiría qué otra charla se le pasa al agente.

  El pedido, el modelo, el esfuerzo y los demás permisos se ignoran. Si la sesión ya había estado en esta computadora, valen los que tenía acá.
- **La conversación también trae permisos.** Al retomarla, Claude y Codex vuelven con los que tenía guardados (en Codex, hasta el acceso completo sin preguntar). Por eso, hasta que el agente trabaje en esta computadora, cada lanzamiento lleva escritos los de acá. Si acá no elegiste ninguno, va con el que pregunta antes de cada cambio: `manual` en Claude, `default` en Grok y solo lectura en Codex, con las preguntas para vos y sin otras carpetas donde escribir.
- **El agente tampoco lo elige el paquete.** Una sesión que ya estaba acá solo puede llegar con otra IA si es un cambio que hace «Continuar con otra IA» (entre Claude, Codex y Grok). Una segunda opinión que llega con Gemini o como Terminal, que no tienen solo lectura, no se instala.
- **Seguir sola la tarea que quedó a medias** (`pendingWork`) también lo decide el paquete, y ahí los dos caminos son distintos:
  - **por la carpeta de iCloud**, que no está cifrada, no sigue sola: queda en «Quedaron a medias» y sigue cuando tocás «Retomar»;
  - **por la cuenta** sí sigue sola al abrirla, como se decidió para «Seguir acá». El paquete va cifrado, solo lo puede armar una computadora aprobada y se instala solo si pediste esa sesión acá. Lo único que se manda es el mensaje fijo de Havebee para retomar, con los permisos de esta computadora. Una computadora tuya tomada por otro podría elegir qué dice la conversación, pero no con qué permisos trabaja el agente.

### El servidor (havebee-api)

**S1. Una computadora entra solo si la aprueba otra tuya o con el kit.** Grave.
- **El problema:** hoy cualquiera que tenga la clave de la cuenta queda aprobado mostrando la prueba (`POST /devices/activate`). Una Mac robada, o una que sacaste, guarda la clave. Con el código del mail (que suele estar abierto en esa misma Mac) vuelve a entrar aprobada. Desde ahí puede sacar tus otras computadoras o borrar la cuenta, y junto con A1 y A2 correr código en tus otras Macs.
- **El arreglo:**
  - **Emparejamiento:** cuando una computadora aprobada aprueba un pedido, el servidor aprueba en ese momento a la que lo pidió, y anota cuál la aprobó.
  - **Kit:** al crear la cuenta se guarda también la huella de una prueba que sale del kit. Para recuperar, la computadora nueva manda esa prueba; el servidor la aprueba y recién entonces le da la clave cifrada con el kit. Hoy se la da a cualquiera que tenga el código del mail.
  - **Kit nuevo:** cambia las dos cosas.
  - **Se sacan** `POST /devices/activate` y la prueba de la clave.
  - **Solo la computadora que creó la cuenta** puede ponerle la clave. Así nadie con un código robado se adelanta.
  - **Aviso:** las computadoras aprobadas avisan «Se sumó “X” a tu cuenta» cada vez que entra una nueva, por emparejamiento o por kit.

**S2. El mail.** Decidido en D-SEC1: se sigue guardando cifrado.
- **El problema:**
  - Hoy se guarda cifrado con la clave de la app, que está en el mismo `.env` (`Account.php:23`), y `havebee:accounts` lista todos los mails.
  - Si falta el pepper, la huella del mail usa la clave de la app.
- **El arreglo:**
  - el mail queda como está (D-SEC1), y `havebee:accounts` lo sigue listando;
  - sin `HAVEBEE_EMAIL_PEPPER` el servidor no arranca en producción;
  - la página de privacidad lo dice tal cual: el servidor sabe tu mail; lo que no puede leer son tus proyectos, el historial, las conversaciones, el código y los nombres de tus computadoras.

**S3. Una cuenta no puede llenar el disco.**
- **El problema:** al sacar una computadora se borran sus subidas a medias, pero no sus archivos, y dejan de contar en la cuota (`DeviceController.php:66`). Repetido, llena el disco de todos.
- **El arreglo:**
  - se borran los archivos de la subida;
  - la limpieza de cada día saca los archivos que no son de ninguna parte;
  - cada objeto cuesta un mínimo fijo, también los borrados;
  - topes por cuenta: computadoras (20), subidas abiertas y objetos.

**S4. Códigos del mail.**
- **El problema:**
  - pedidos en paralelo se saltean el tope de 5 intentos;
  - un código correcto sirve dos veces si llegan juntos;
  - no hay tope por día;
  - se pueden mandar 480 mails por día a cualquier dirección;
  - cada mail nuevo anula el anterior, así que alguien puede no dejarte entrar.
- **El arreglo:**
  - **Intentos:** el contador sube de forma atómica y se revisa antes de comparar.
  - **Un solo uso:** el código se usa una vez, la que lo borra.
  - **Topes por día y por mail:** 20 mails y 50 intentos.
  - **Varias direcciones IPv6:** se cuentan juntas por /64.
  - **Tope general por hora,** con aviso al admin.
  - **El anterior sigue valiendo:** quedan los dos últimos códigos.
  - **Borrar la cuenta:** tiene su propio tope por cuenta.
  - **Asunto del mail:** va sin el código, que se veía en la pantalla bloqueada.

**S5. Que no queden IPs.**
- **El problema:** los límites guardan `HMAC(ip, APP_KEY)` en la tabla `cache`, que nunca se limpia. Con la clave de la app se recupera la IP en minutos.
- **El arreglo:**
  - las IPs se mezclan con una sal al azar que cambia cada día y vive solo en la caché;
  - la tabla `cache` se limpia sola;
  - en producción, la caché va en Redis sin guardar a disco;
  - Sanctum deja de anotar la hora de cada pedido (`last_used_at`), porque `TouchDevice` ya lo anota cada 5 minutos.

**S6. Menores.**
- **Subidas:** se traban mientras se cierran, y la cuota se revisa dentro de la transacción.
- **Límites:** los de recuperar y de códigos para borrar se cuentan por computadora, no por cuenta. Así una no aprobada no traba al dueño.
- **Mails que fallan:** el error no anota la dirección.
- **Errores 500 por datos raros:** un mail mandado como lista o un número de parte enorme dejan de dar 500.

**S7. Borrar la cuenta.** Decidido en D-SEC3: siempre a las 72 horas, también desde una computadora aprobada. Se manda el mail y las computadoras de la cuenta muestran un aviso con «Cancelar».

**S8. Lo que hay que configurar al ponerlo en internet** (va al README del servidor):
- `APP_ENV=production` y `APP_DEBUG=false`;
- un servicio de mail de verdad;
- `HAVEBEE_EMAIL_PEPPER`;
- `LOG_LEVEL=warning`;
- `.env` con permisos 600 y fuera de las copias de seguridad;
- nginx:
  - sin `access_log`, o sin IPs ni rutas;
  - `client_max_body_size 5m`;
  - `limit_req` en `/v1/auth/*`;
  - raíz en `public/`;
  - HTTPS con HSTS;
- PHP con `post_max_size` de 8M o más;
- php-fpm detrás de nginx directo, sin `trustProxies('*')`;
- `SESSION_DRIVER=array`;
- el cron del scheduler;
- los objetos en su propia partición o con cuota de disco.

## Lo que queda abierto, dicho con honestidad

- **Una computadora que sacaste guarda la clave.**
  - Lo que ya tenía en el disco lo sigue teniendo.
  - Con S1 no puede volver a entrar ni bajar nada nuevo.
  - Si además alguien robara la base del servidor, con esa clave podría leer lo que se guardó después. Cambiar la clave de la cuenta al sacar una computadora cierra eso: D-SEC2.
- **El servidor puede dejar de mandar cambios** sin que se note, o borrar todo. No puede leer ni falsificar.
- **Firmas por computadora:** cada computadora podría firmar lo que escribe, así una aprobada no podría hacerse pasar por otra. Queda para después; dentro de la cuenta, todas tus computadoras confían entre sí.

## Decisiones (23/11/2026)

- **D-SEC1. El mail se sigue guardando cifrado**, como ahora. Lo que tiene que estar cifrado de punta a punta son las charlas, el historial, el código y lo que hay en las computadoras. Que el dueño del servidor pueda ver el mail de cada cuenta está bien.
- **D-SEC2. La clave no cambia al sacar una computadora, por ahora.** Se hace S1, que impide volver a entrar. Cambiar la clave queda para más adelante.
- **D-SEC3. Borrar la cuenta espera siempre 72 horas**, con aviso por mail y en las computadoras, y se puede cancelar desde cualquiera.
- **D-SEC4. Todo esto va antes de poner el servidor en internet.** El orden:
  1. A1, A2 y A3, que también arreglan la pieza A de la 0.1.3;
  2. S1;
  3. el resto.
- **D-SEC5. La clave sigue en el llavero de inicio de sesión** (23/11/2026). El llavero con protección de datos necesita un perfil de aprovisionamiento en cada versión, y si queda mal la app no abre. Lo que se gana es poco: quien tenga una copia de Time Machine y tu contraseña ya tiene tus proyectos y conversaciones de esa Mac. Se puede retomar más adelante.

## Cómo se prueba

- **Cada arreglo tiene su test.** Por ejemplo:
  - paquetes con `../`, rutas absolutas y enlaces simbólicos;
  - un lease que nadie pidió;
  - tamaños tramposos;
  - una computadora sacada que vuelve con la clave y no queda aprobada;
  - códigos en paralelo;
  - sacar una computadora con subidas a medias.
- **Contra el servidor de verdad en local:** los flujos de dos computadoras (`StoreLiveServerTests`) vuelven a pasar.
- **La documentación:** `docs/protocolo-cuenta.md` se actualiza (secciones 3 y 8) para que diga lo que de verdad pasa.
