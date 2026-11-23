# Spec: Cuenta de Havebee, con todo cifrado

Estado: **aprobado** (22/11/2026).
- **C1 hecho:** el protocolo está en `docs/protocolo-cuenta.md`.
- **C2 hecho:** está en `~/Developer/havebee-api`, con 73 tests, y en marcha desde el 23/11/2026 (C3).
- **C3 hecho (23/11/2026):** `https://api.havebee.com` en Forge, sitio aislado con el usuario `havebee`, base SQLite, caché en esa base y mails por Resend desde codigos@havebee.com (el primero llegó a la bandeja de entrada de Gmail). El paso a paso está en `havebee-api/deploy/README.md`.
- **C4 hecho:** la pestaña **Ajustes › Cuenta**. La lógica se probó contra un servidor falso y el cliente, contra el de verdad en local.
- **C5 hecho:** el detalle está en `sincronizacion.md`, aprobado el 23/11/2026.
- **Sigue C6:** la prueba en tus dos Macs, con `defaults write com.lucianosanchez.hive accountServer https://api.havebee.com` en cada una.

Cómo quedó C4:
- **Escondida hasta publicar.** La pestaña aparece solo si hay un servidor de prueba (`HAVEBEE_API_URL` o `defaults write <app> accountServer http://127.0.0.1:8765`). Solo acepta https, o http a la misma computadora. Se muestra a todos en C7.
- **La clave**, el token y el pedido de aprobación van en el llavero de inicio de sesión de la Mac, que no se sincroniza con iCloud.
- **Aprobar otra computadora.** El pedido aparece en Ajustes › Cuenta de la que ya está en la cuenta. La nueva te dice que la abras ahí. El aviso fuera de Ajustes llega con C5.
- **El nombre de la nueva.** Hasta que la aprueban figura como «Computadora nueva», porque sin la clave no puede cifrar su nombre. Al aprobarla pone el suyo.
- **El kit.** Si cerrás la ventana sin escribir el grupo que se pide, queda el aviso «Todavía no guardaste tu kit» con el botón para crear uno nuevo.

Detalles de seguridad que se sumaron al programarlo:
- **Leer y escribir:** solo las computadoras aprobadas: por otra de la cuenta, con el kit o porque crearon la cuenta (`docs/protocolo-cuenta.md`, sección 3). Saber la clave no alcanza para entrar (cambiado el 23/11/2026, `seguridad-cuenta.md`, S1).
- **Borrar la cuenta:** pide un código del mail y se borra siempre a las 72 horas, también si lo pide una computadora aprobada (D-SEC3 de `docs/specs/seguridad-cuenta.md`). Llega un mail, todas las computadoras avisan y desde cualquiera aprobada se cancela.

Reemplaza la pieza B de `tus-dispositivos.md` y el camino por iCloud de la pieza A.

## 1. Objetivo

Entrás con tu cuenta de Havebee en cualquier computadora, Mac o Windows, y tenés todo:
- tus proyectos y ajustes;
- el historial de todas tus sesiones;
- las conversaciones de los agentes, para seguir donde quedaron.

**La regla principal:** todo se cifra en tu computadora antes de salir. El servidor guarda cajas cerradas que no puede abrir. No las puede leer nadie: ni el dueño de Havebee, ni alguien que entre al servidor, ni el proveedor donde está alojado.

## 2. Qué protege y qué no

**Solo tus computadoras pueden leer:**
- los nombres de proyectos, ramas, sesiones, carpetas y dispositivos;
- el historial y las conversaciones;
- tu código y tus cambios sin commitear;
- tus ajustes y comandos.

**Lo que el servidor sí ve, porque no se puede evitar:**
- tu mail, cuándo creaste la cuenta y cuándo sincronizaste por última vez:
  - el mail se guarda cifrado en la base;
  - se usa solo para mandarte los códigos de entrada y avisos importantes (decisión D2);
- cuántos dispositivos tenés;
- cuántos objetos cifrados hay, cuánto pesan y cuándo cambiaron;
- la IP de cada pedido mientras se atiende. No se guarda en ningún registro.

**Lo que no protege:**
- **Los mails si alguien toma todo el servidor.** Quien tome el control completo del servidor podría ver los mails de las cuentas, porque la clave que los cifra en la base está en el mismo servidor. Nunca podría ver los datos.
- **Tu computadora.** Si alguien entra a tu Mac con tu usuario, ve lo mismo que vos, como hoy.
- **Un dispositivo robado.** Lo sacás de la cuenta desde otro y deja de recibir datos, pero lo que ya tenía en el disco queda ahí.
- **Perder todo.** Si perdés todas tus computadoras y también el kit de recuperación, los datos se pierden. Nadie los puede recuperar, tampoco nosotros: es el precio de que nadie los pueda leer.

## 3. Cómo se usa

### Crear la cuenta
1. En **Ajustes › Cuenta › Crear cuenta** ponés tu mail y el código de 6 cifras que te llega. No hay contraseña.
2. Havebee crea tu clave en esta computadora y te muestra el **kit de recuperación**: un código largo para guardar impreso o en tu gestor de contraseñas. Para seguir tenés que escribir una parte, así queda claro que lo guardaste.
3. Elegís qué se guarda: proyectos y ajustes, historial y conversaciones. De entrada vienen marcados los tres.
4. Empieza a subir, cifrado y en segundo plano.

### Sumar otra computadora
1. Entrás con tu mail y el código que te llega.
2. La computadora nueva muestra un código de verificación, por ejemplo `K7Q2-M9XD-4FTR-8WPH`.
3. En una que ya tenés aparece «¿Sumar “PC de casa”?» y escribís ese código. Así se comprueba que la nueva es la que tenés adelante.
4. Si no tenés ninguna a mano, elegís «Usar el kit de recuperación».
5. Elegís qué proyectos clonar, y Havebee los clona y los prepara.

### Todos los días
- **Tu configuración.** Tus proyectos, comandos y ajustes son los mismos en todas. Lo que cambiás en una cambia en las otras.
- **Las sesiones.** Cada sesión vive en una sola computadora a la vez. En las otras la ves con su historial completo y la marca «En “Mac de la oficina”».
- **Seguir una sesión acá.** La abrís y elegís «Seguir acá»:
  - la otra la corta y manda su conversación y tus cambios sin commitear;
  - acá sigue sola donde quedó, y si estaba trabajando, sigue trabajando.
- **Si la otra está apagada.** Elegís «Seguir igual» y sigue con lo último que se guardó. Los cambios sin commitear de la otra quedan allá: cuando se prenda, los guarda en un `git stash` (las reglas de la pieza A).

### Sacar una computadora o borrar la cuenta
- **Dispositivos.** En **Ajustes › Cuenta › Dispositivos** ves cada uno con su nombre y la última vez que se conectó. «Sacar» le corta el acceso al instante.
- **Borrar la cuenta.** «Borrar cuenta» borra todo del servidor a las 72 horas; hasta entonces se cancela. Lo que está en tus computadoras no se toca.

## 4. Por dentro

### 4.1 Claves
- **Clave de la cuenta.** Son 256 bits al azar, creados en tu primera computadora. Nunca sale sin cifrar.
- **Clave de cada dispositivo.** Cada uno tiene su par de claves Curve25519:
  - en Mac se guarda en el Llavero, sin sincronizarse con iCloud;
  - en Windows, en el almacén de credenciales.
- **Aprobar un dispositivo.** La clave de la cuenta se le manda cifrada a la clave pública del nuevo, con HPKE (RFC 9180).
  - El código de verificación son 80 bits al azar. Se ven en la pantalla de la nueva, los escribís en la otra y nunca pasan por el servidor.
  - Con ese código, la que ya estaba comprueba que la clave pública es de la nueva, y la nueva comprueba que la clave de la cuenta viene de la que ya estaba.
  - Si el servidor metiera una clave propia, no tendría el código y las dos lo detectarían.
- **Kit de recuperación.** Son 128 bits al azar: 26 letras y números.
  - El servidor guarda la clave de la cuenta cifrada con una clave sacada del kit (HKDF-SHA256).
  - Como el kit es al azar y largo, no se puede adivinar.
- **Qué hace falta para entrar.** Con el código del mail solo se entra a la cuenta. Para ver los datos hace falta además una computadora aprobada o el kit.
- **Nada inventado.** Toda la criptografía es estándar: CryptoKit en Mac (macOS 14 en adelante) y sus equivalentes en Windows.

### 4.2 Datos
- **Objetos.** Cada cosa que se guarda es un objeto con un id al azar. El servidor no sabe qué es cada uno.
- **Índice.** Un índice cifrado dice qué objeto es qué: un proyecto, una sesión o un historial.
- **Cifrado por partes.** El contenido se comprime y se cifra con AES-256-GCM en partes de 4 MB.
  - Cada parte lleva su número y una marca si es la última.
  - Así el servidor no puede cambiar el orden, cortar el final ni mezclar objetos sin que la app lo detecte.
- **Versiones.** Cada objeto lleva adentro, cifrada, su versión, y la app recuerda la más alta que vio. El servidor no puede devolver una vieja haciéndola pasar por nueva.
- **Historial y conversaciones.** Crecen por el final, así que se suben solo las partes nuevas.
- **Proyectos y ajustes.** Son documentos chicos con versión.
  - Si dos computadoras cambian el mismo campo, gana el último cambio.
  - Los cambios en campos distintos se juntan.

### 4.3 El servidor
- **Qué es.** `api.havebee.com`, una app Laravel nueva (repo `havebee-api`) con la base en un archivo SQLite del sitio (decidido al ponerlo en marcha).
- **Dónde corre (D3).** En el servidor actual de Forge, como un sitio aislado: tiene su propio usuario de Linux y su propia base, así los otros sitios no pueden leer sus archivos.
- **Archivos.** Los objetos cifrados se guardan en el disco del servidor, en partes de 4 MB que pasan por la API.
  - Se guardan a través de la capa de almacenamiento de Laravel.
  - Pasarlos a DigitalOcean Spaces cuando haga falta es cambiar la configuración y mover los archivos (ver la sección 5).
- **Qué guarda:**
  - las cuentas, con el mail cifrado y una huella para buscarlo;
  - los dispositivos, con su clave pública y su nombre cifrado;
  - los objetos: id, versión, tamaño y fecha;
  - la clave de la cuenta, cifrada para cada dispositivo y para el kit.
- **Entrar.** El código del mail vence en 10 minutos y acepta 5 intentos. Hay un límite de pedidos por IP y por cuenta.
- **Tokens.** Cada dispositivo tiene su token, y sacar el dispositivo lo anula.
- **Registros y respaldos.** Los registros no guardan IP ni mail. Los respaldos de la base tienen los mails cifrados y los datos cifrados.
- **Cambios.** Mientras Havebee está abierta, pregunta cada 15 segundos qué cambió desde la última vez, y también cuando la traés al frente.

### 4.4 Seguir una sesión en otra computadora
- **Lo que se reusa.** Todo lo de la pieza A:
  - el `git bundle` con los commits y los cambios sin commitear;
  - instalar la conversación y cambiar sus rutas;
  - el `git stash`;
  - el respaldo de 14 días.
- **Lo único que cambia es el camino.** En vez de iCloud, va por el servidor, cifrado.
- **Quién tiene la sesión.** Lo decide el servidor con una versión que solo avanza. Si dos computadoras la toman a la vez, gana una y la otra se entera.

### 4.5 Windows
- **Formatos.** Todo lo que se guarda es JSON, con rutas relativas a tu carpeta personal o al proyecto.
- **Documentación.** El formato y el cifrado quedan escritos en `docs/protocolo-cuenta.md`, con ejemplos de prueba. Así la app de Windows lee y escribe exactamente lo mismo.

## 5. Espacio

- **Conversaciones.** Ocupan mucho: con tu uso, las de los últimos 30 días suman unos 15 GB (12,4 GB de Claude y 2,6 de Codex). Comprimidas bajan a cerca de la mitad, y cifradas el servidor ya no las puede achicar.
- **Historial.** Es chico: 55 MB en total.
- **Qué se guarda (D4).** El historial de todas las sesiones, siempre. De las conversaciones, solo las de las sesiones que usaste en los últimos 14 días.
  - Para seguir una más vieja, se le pide a la computadora donde está, que tiene que estar prendida.
  - Cada cuenta puede ocupar hasta 10 GB. Si se llena, se borran primero las conversaciones más viejas. El historial y la configuración no se borran.
- **El disco del servidor.** Tiene 54 GB libres y lo comparten tus otros sitios. Con un uso como el tuyo, unas 8 cuentas lo llenarían. Para que no pase:
  - si quedan menos de 15 GB libres, el servidor deja de aceptar conversaciones nuevas y te avisa por mail; el historial y la configuración siguen andando;
  - si los archivos pasan de 25 GB en total, se pasan a DigitalOcean Spaces (hoy, unos USD 5 por mes por 250 GB). Te lo pregunto antes.

## 6. Decisiones

| # | Decisión | Estado |
|---|---|---|
| D1 | Cómo entra una computadora nueva | **Decidido:** se aprueba desde otra, con el kit de recuperación como respaldo. Sin contraseña |
| D2 | El mail | **Decidido:** se guarda, cifrado en la base. Ves quiénes se registran y les podés escribir |
| D3 | Dónde corre el servidor | **Decidido:** en el servidor actual, como sitio aislado, con los archivos en su disco |
| D4 | Qué conversaciones se guardan | **Decidido:** las de las sesiones usadas en los últimos 14 días, hasta 10 GB por cuenta |
| D5 | «Seguir en otro dispositivo» por iCloud | **Decidido:** sale en la 0.1.3, después de tu prueba en las dos Macs. La cuenta lo reemplaza |
| D6 | El código del servidor | **Decidido:** público, como la app |

## 7. Fuera de este spec
- La versión de Windows.
- Premium, pagos y licencias.
- Compartir con un equipo.
- Recuperar datos sin el kit, que es imposible a propósito.

## 8. Plan

| Fase | Qué | Criterio de aceptación |
|---|---|---|
| C1. Protocolo | Formato, cifrado y ejemplos de prueba, en HiveCore y en `docs/protocolo-cuenta.md` | Tests. Ida y vuelta funciona. Se rechazan: partes cambiadas, reordenadas o cortadas; versiones viejas; un código de verificación distinto |
| C2. Servidor | `havebee-api`: cuentas, dispositivos, objetos, cambios, quién tiene cada sesión, límite de espacio, borrar cuenta | Tests de Laravel. Leer objetos de otra cuenta falla. Los registros no tienen IP ni mail |
| C3. Puesta en marcha | El sitio aislado en Forge, su base y el servicio que manda los mails | Las cuentas y los pagos los hacés vos; la configuración la hago yo |
| C4. Cuenta en la app | Crear la cuenta, entrar, aprobar, kit de recuperación, dispositivos, borrar la cuenta | Tests del store. Revisión visual en claro y oscuro |
| C5. Sincronización | Proyectos y ajustes, historial, conversaciones, seguir una sesión | Tests con dos computadoras simuladas contra un servidor de prueba |
| C6. Prueba real | Tus dos Macs | Crear la cuenta, aprobar la segunda Mac, seguir una sesión ida y vuelta, sacar un dispositivo |
| C7. Seguridad y publicación | Revisión de seguridad completa, página de privacidad en havebee.com, publicación | Con tu aprobación. Recomendado: una revisión externa antes de abrirla a todos |

## 9. Riesgos
- **Tamaño.** Es el cambio más grande desde que arrancó Havebee: lleva varias semanas.
- **Cifrado.** Un error de cifrado es grave. Por eso se usan solo piezas estándar, ejemplos de prueba y revisión.
- **Costo.** El espacio cuesta y la app es gratis. El límite por cuenta lo controla.
