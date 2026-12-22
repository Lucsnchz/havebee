# Protocolo de la cuenta de Havebee (versión 1)

Este documento define cómo Havebee cifra lo que guarda en la cuenta. Cualquier versión de Havebee, en Mac o en Windows, tiene que seguirlo al pie de la letra. Los ejemplos de prueba del final están en `Tests/HiveCoreTests/AccountVaultTests.swift`: si uno cambia, cambió el formato.

El código está en `Sources/HiveCore/Account/`. El spec de la función es `docs/specs/cuenta-havebee.md`.

## 1. Principios

- **Todo se cifra en la computadora.** El servidor recibe solo paquetes cifrados y nunca tiene una clave que los abra.
- **El servidor no es de confianza.** La app comprueba todo lo que recibe. Si el servidor cambia, mueve, corta o devuelve algo viejo, la app lo detecta y no lo usa.
- **Solo piezas estándar:**
  - AES-256-GCM;
  - HKDF-SHA256 (RFC 5869);
  - HMAC-SHA256;
  - SHA-256;
  - HPKE (RFC 9180);
  - DEFLATE crudo (RFC 1951).

  No hay criptografía propia.

## 2. Codificaciones

- **Enteros:** big-endian. `u32` son 4 bytes y `u64` son 8.
- **UUID:** los 16 bytes en el orden de RFC 4122. En JSON van como texto en minúsculas.
- **Hexadecimal:** en minúsculas.
- **`‖`:** concatenación de bytes.
- **Textos de contexto** (`"havebee/v1/…"`): sus bytes UTF-8, sin terminador.
- **Códigos para escribir a mano:** base32 de Crockford.
  - Alfabeto `0123456789ABCDEFGHJKMNPQRSTVWXYZ`.
  - Los bits se toman de a 5, del más alto al más bajo. Si sobran bits al final, se completan con ceros.
  - Al leer se ignoran mayúsculas, guiones y espacios. La `O` se lee como `0`, y la `I` y la `L` como `1`.
  - Se rechazan los demás caracteres, un largo distinto del esperado y los bits de relleno que no sean cero.
  - Se muestran en grupos de 4 separados por guiones.

## 3. La clave de la cuenta

- **Qué es.** La clave de la cuenta (`AK`) son 32 bytes al azar del generador del sistema. Se crea en la primera computadora.
- **Dónde está.** Solo en las computadoras de la cuenta: en el Llavero de macOS, o en el almacén de credenciales en Windows, sin sincronizar.
- **Cuándo sale de una computadora.** Solo cifrada: para otra computadora (sección 6) o con el kit de recuperación (sección 7).
- **Cómo queda aprobada una computadora.** Con el código del mail entra a la cuenta, pero no puede leer ni escribir nada hasta que queda aprobada. Hay tres formas, y saber `AK` no es ninguna:
  - **crear la cuenta:** la primera computadora que entró pone la clave (sección 7) y queda aprobada; ninguna otra puede ponerla;
  - **emparejamiento:** otra computadora aprobada la aprueba con el código que se ve en la nueva (sección 6); el servidor la aprueba en ese momento y anota cuál la aprobó;
  - **kit:** muestra la prueba que sale del kit (sección 7).
- **El código del mail** vale solo con el pedido que lo mandó: `auth/code` devuelve un `request`, que va con el código en `auth/verify`. Así, quien sabe tu mail no te gasta los intentos.
- **Por qué no alcanza con saber `AK`.** Una computadora que sacaste, o una robada, la sigue teniendo. Si pudiera volver a entrar mostrando algo que sale de `AK`, con el código del mail (que suele estar abierto en esa misma computadora) quedaría aprobada de nuevo.
- **Aviso.** Cuando entra una computadora nueva, las demás avisan, y dicen si entró con el kit.

## 4. Paquete cifrado

Todo lo que se cifra con una clave simétrica usa este formato:

```
"HB" (2) ‖ versión = 0x01 (1) ‖ tipo (1) ‖ sal (32) ‖ nonce (12) ‖ cifrado ‖ tag (16)
```

| Tipo | Valor | `info` de HKDF | Clave de entrada (IKM) | Contexto |
|---|---|---|---|---|
| Parte de un objeto | `0x01` | `havebee/v1/part` | `AK` | `id del objeto (16) ‖ generación (u64) ‖ número de parte (u64)` |
| Head de un objeto | `0x02` | `havebee/v1/head` | `AK` | `id del objeto (16)` |
| Kit de recuperación | `0x03` | `havebee/v1/recovery` | secreto del kit (16) | `id de la cuenta (16)` |
| Nombre de una computadora | `0x04` | `havebee/v1/device` | `AK` | `id de la computadora (16)` |

**Para cifrar:**
1. Se sacan 32 bytes al azar para la sal y 12 para el nonce.
2. La clave es `HKDF-SHA256(IKM, sal, info, 32)`. Como la sal es nueva cada vez, ninguna clave se usa dos veces.
3. Se cifra con AES-256-GCM. Los datos autenticados son los 4 primeros bytes del paquete, seguidos del contexto.

**Para abrir:**
- Si los primeros bytes no son `HB`, si el tipo no es el esperado o si el paquete mide menos de 64 bytes, se rechaza como mal formado.
- Si la versión no es `0x01`, se rechaza como de una versión más nueva.
- Si AES-GCM no lo autentica, se rechaza como cambiado. Eso incluye el caso de un paquete que es de otro objeto, de otra parte o de otra cuenta.

## 5. Objetos

### 5.1 Qué es un objeto

- **Qué guarda.** Cada cosa que se guarda en la cuenta es un objeto. Su id sale de la clave de la cuenta y de qué es (sección 5.5).
- **Qué ve el servidor.** Ve el id, cuántas partes hay, cuánto pesan y cuándo cambiaron. No sabe qué es el objeto: eso va dentro del head cifrado.
- **Cómo se guarda.** Un objeto tiene un head y una lista de partes. El contenido se corta en trozos de hasta 4 MiB (4.194.304 bytes) sin comprimir. Cada trozo es una parte.

### 5.2 Lo que va adentro de cada parte

```
tipo (1) ‖ tamaño sin comprimir (u32) ‖ datos
```

- **Tipo `0`:** los datos van sin comprimir y miden exactamente el tamaño indicado.
- **Tipo `1`:** los datos van con DEFLATE crudo (RFC 1951, sin el encabezado de zlib). Al descomprimir tienen que dar exactamente el tamaño indicado; si dan más o menos, la parte se rechaza.
- **Límite de tamaño.** Si el tamaño indicado pasa de 4 MiB, la parte se rechaza.
- **Cuándo se comprime.** Si DEFLATE no achica el trozo, se guarda con tipo `0`.
- **Compatibilidad.** Otra plataforma puede comprimir distinto. Lo único que importa es que el resultado sea DEFLATE válido.

### 5.3 La cadena

La cadena une las partes en orden. Así el head puede decir exactamente cuáles son:

```
H₀ = SHA-256("havebee/v1/chain" ‖ id del objeto (16) ‖ generación (u64))
Hᵢ = SHA-256(Hᵢ₋₁ ‖ SHA-256(parte cifrada i))
```

### 5.4 El head

Es un JSON cifrado como paquete de tipo `0x02`:

| Campo | Qué es |
|---|---|
| `v` | `1` |
| `object` | El UUID del objeto, en minúsculas |
| `generation` | Empieza en 1 y sube con cada reemplazo entero |
| `parts` | Cuántas partes tiene la generación |
| `chain` | `Hₙ` en hexadecimal, donde `n` es el número de partes |
| `clock` | Sube en 1 con cada escritura |
| `size` | Bytes del contenido sin comprimir |
| `meta` | Datos de la app, de texto a texto |

**Escribir:**
- **Reemplazar.**
  - `generation` y `clock` suben en 1.
  - Se suben todas las partes, numeradas desde 0, y la cadena arranca de `H₀`.
  - Las partes de la generación anterior ya no abren, porque la generación es parte de su contexto.
- **Agregar.**
  - La generación queda igual y `clock` sube en 1.
  - Las partes nuevas siguen la numeración y la cadena sigue desde el `chain` anterior.
  - Solo se suben las partes nuevas y el head.
- **Conflictos.** El servidor acepta una escritura solo si el objeto no cambió desde que la app lo leyó. Si cambió, la app vuelve a leer y reintenta.

**Leer:** la app guarda el último head que comprobó de cada objeto (`last`). El head que llega se rechaza si:
- su `object` no es el pedido;
- su `clock` o su `generation` son menores que los de `last`; esto es una vuelta atrás;
- tiene el mismo `clock` que `last` pero es distinto;
- es de la misma generación y tiene menos partes que `last`.

**Leer las partes:**
- **Desde el principio.** Se abren las partes desde la 0, en orden, recorriendo la cadena desde `H₀`.
- **Solo lo nuevo.** Si `last` es de la misma generación, se abren solo las partes que siguen a las de `last`, recorriendo la cadena desde su `chain`.
- **Comprobación final.** Al terminar, la cadena tiene que dar `chain`, y el tamaño acumulado tiene que dar `size`. Si no, faltan, sobran o se cambiaron partes.
- **Carrera o trampa.** Si las partes no cierran, la app vuelve a pedir la versión del objeto. Si cambió, otra computadora lo reemplazó mientras tanto: se vuelve a leer la lista de cambios. Si sigue igual, el servidor mandó algo que no es: se rechaza.

### 5.5 Ids y meta de la app

**El id.** Sale de la clave de la cuenta, del tipo y del id de Havebee:

```
clave de ids = HKDF-SHA256(AK, sal vacía, info "havebee/v1/object-id", 32 bytes)
id           = primeros 16 bytes de HMAC-SHA256(clave de ids, u32(largo de tipo) ‖ tipo ‖ u32(largo de ref) ‖ ref)
```

- **`tipo`:** `settings`, `project`, `history`, `conversation`, `lease` o `transfer`, en UTF-8.
- **`ref`:** el id de Havebee de lo que guarda, en UTF-8. Por ejemplo, el UUID del proyecto en minúsculas. Para `settings` es `settings`.
- **El UUID.** Los 16 bytes tal cual, sin tocar los bits de versión.

Así todas las computadoras calculan el mismo id sin preguntar, y el servidor ve ids al azar. No hace falta un índice.

**La meta del head.**
- `kind`: el tipo.
- `ref`: el id de Havebee.
- Al abrir un head, el id calculado con `kind` y `ref` tiene que ser el del objeto. Si no, se rechaza.
- La app puede sumar más campos, que también van cifrados.

**Borrar.**
- **Marca de borrado.** Se reemplaza el objeto sin partes y con `deleted` = `1` en la meta. El servidor libera el espacio, el head queda y el `clock` sigue subiendo, así nadie acepta después una versión vieja. Si se vuelve a crear, sigue desde esa marca.
- **Borrado del servidor** (`DELETE /v1/objects/{id}`). Solo para objetos que no se vuelven a crear, como los paquetes de traspaso (`transfer`). La app recuerda el último head que vio aunque el objeto se borre.

### 5.6 Proyectos y ajustes: documentos que se juntan por campo

Los objetos `project` y `settings` llevan un documento JSON, siempre entero (se reemplaza en cada escritura):

```json
{"format": 1, "fields": {"name": {"value": "tienda", "at": {"time": 1800000000000, "counter": 0, "device": "<id de la computadora>"}}}}
```

- **`at`** es un reloj lógico híbrido: la hora en milisegundos, un contador y el id de la computadora en la cuenta (en minúsculas). Se comparan en ese orden. La computadora nunca da un reloj menor que el último que dio o vio, salvo uno que venga más de un día adelantado, que no la arrastra.
- **Juntar.** En cada campo queda el del reloj mayor. Si los relojes son iguales y los valores no, queda el valor cuyo JSON (con claves ordenadas) es mayor. Así todas terminan iguales, en cualquier orden.
- **Borrar.** Una rama, sesión o comando borrado queda como `…/removed` = `true` con su reloj. A los 90 días se sacan todos sus campos.
- **Campos del proyecto** (`ProjectSync`):
  - del proyecto: `name`, `remotes`, `folder`, `color`, `icon`, `pinned`, `scratch`, `manualTabs`, `removed` y `merged`;
  - `command/<id>/`: `name`, `command`, `order`, `removed`;
  - `branch/<id>/`: `name`, `mode`, `color`, `worktree`, `order`, `removed`;
  - `session/<id>/`: `branch`, `name`, `kind`, `created`, `conversation`, `message`, `active`, `archived`, `autoNamed`, `handoffFrom`, `opinionOf`, `home`, `order`, `tab`, `removed`.
- **Orden de las pestañas** (`manualTabs` y `session/<id>/tab`): `manualTabs` es `true` si las ordenaste a mano y `false` si volviste al orden por rama; falta mientras nadie las ordene. `tab` es un número, no siempre entero, y vale solo con `manualTabs` en `true`: si no, aunque esté escrito, las pestañas van por rama. Así, una sesión creada sin red mientras en otra computadora volvías al orden por rama no queda primera y sola. Las pestañas de un proyecto van de menor a mayor, mezcladas entre ramas, y las que no tienen número van al final, por rama. La primera vez se numeran todas, también las archivadas, así al restaurarlas vuelven a su lugar. Una sesión nueva toma el último más 1, después de darle uno a las que no tenían. Mover una cambia solo su número (queda entre los de sus vecinas), salvo que ya no haya lugar: ahí se numeran todas de nuevo. Dos números iguales no son un error: esas van en el orden por rama. Una versión que no conoce estos campos los deja como están.
- **Segunda opinión** (`session/<id>/opinionOf`): el UUID, en minúsculas, de la sesión sobre la que opina. Está solo en las que lo son, y nunca se borra. Quiere decir que el agente va en solo lectura en cualquier computadora:
  - si está, aunque no se entienda (o sea `null`), la sesión va en solo lectura;
  - si falta, no se le saca la restricción a una sesión que acá ya la tiene;
  - una versión que no lo conoce lo deja como está y abre la sesión con sus permisos de siempre. Al actualizarla, lo lee de lo que ya tenía guardado apenas se abre, antes de lanzar ningún agente.
- **Rutas.** `folder` y `worktree` van relativas a la carpeta personal (`~/Herd/tienda`) cuando están adentro de ella.
- **Campos de una sola vez.** `folder`, `scratch`, `…/worktree`, `…/created`, `…/kind`, `…/mode` y `…/opinionOf` no se cambian una vez escritos, y `remotes` solo mientras esté vacío. Así dos computadoras con carpetas o remotos escritos distinto no se pisan.
- **Dos proyectos del mismo repo.** Queda el de UUID menor (comparado en minúsculas). El otro queda con `removed` = `true` y `merged` = el que quedó. Las pestañas quedan en el orden del que queda, y las que se suman van al final.
- **Ajustes** (`settings`): una clave por ajuste, con el nombre que usa la app (por ejemplo `terminalFontSize`). Solo van los que elegiste a mano.

### 5.7 Historial y conversaciones: archivos que crecen

- **`history`:** un objeto por archivo del historial de Havebee de cada sesión. `ref` = `<sesión>/<archivo>`, con el UUID de la sesión en minúsculas y `<archivo>` uno de `jsonl`, `md`, `full.jsonl` o `segments.json`. En disco es `history/<SESIÓN>.<archivo>`.
- **`conversation`:** un objeto por archivo de la conversación del agente. `ref` = `<lugar>/<ruta>`, como en los paquetes de la pieza A: `claude/<id>.jsonl` (y `claude/<id>/…` para los subagentes), `codex/sessions/…/rollout-….jsonl` o `grok/…`. Va como subida `bulk`.
- **Meta:** `session` (el UUID de la sesión en minúsculas) en los dos; `agent` (`claude`, `codex` o `grok`) en las conversaciones.
- **Crecer.** Lo nuevo va como partes agregadas al final. Si lo que ya se subió cambió (se compara el SHA-256 de esos bytes), se sube entero como generación nueva.
- **Conversaciones:** además, `directory` es la carpeta donde trabajaba la sesión. «Seguir igual» la cambia por la de la computadora que la instala.

### 5.8 Seguir una sesión: `lease` y `transfer`

**`lease`.** Hay uno por sesión, con `ref` = el UUID de la sesión en minúsculas y meta `session` con el mismo valor. El contenido es JSON con claves ordenadas:

| Clave | Qué es |
|---|---|
| `holder` | El id de dispositivo de la computadora que la tiene |
| `request`, `requestedAt` | «Seguir acá»: quién la pidió y cuándo (milisegundos desde 1970). Un pedido de más de 15 minutos ya no corta la sesión |
| `transfer` | El `ref` del paquete que tiene que instalar `holder` |
| `previous` | La computadora que la tenía antes |
| `forced` | `true` si se la llevó con «Seguir igual», sin esperar a `previous` |
| `error` | La que la tenía no pudo mandarla, y por qué |

Siempre se reemplaza entero, con la versión del servidor que se tenía. Si otra lo cambió mientras tanto, el servidor responde `version_conflict`: la app lo vuelve a leer y decide de nuevo. Así, si dos piden la misma sesión a la vez, gana una sola.

**`transfer`.** Es el paquete de la pieza A como un solo objeto, con `ref` = el UUID del paquete en minúsculas.
- **Contenido:** los archivos de la carpeta del paquete, uno detrás del otro, ordenados por ruta.
- **Meta `files`:** la lista JSON `[{"path": …, "size": …}]` para separarlos. Va en la parte cifrada del head, así que el servidor no ve ni nombres ni tamaños.
- **Al armarlo de nuevo** se rechazan las rutas absolutas, las que tienen `.` o `..`, y una lista cuyos tamaños no suman el contenido.
- **Borradores** (`recoveredDraft` de la sesión): lo que escribiste y el agente no confirmó va en este paquete, que está cifrado. En los de la carpeta de iCloud, que no lo están, no va ningún borrador, ni el nombre de la sesión si salió de ahí, tampoco como título del historial. El pedido que todavía no salió no va en ninguno de los dos.
- **Cómo arranca el agente** (`start` de la sesión, en el manifiesto) no lo elige el paquete. La que lo arma manda solo lo que restringe, y la que lo instala toma solo lo que restringe (`permissions` en `readOnly` o `ask`, y que haya un `secondOpinionOf`, sin creerle cuál) e ignora lo demás.
  - **La conversación** guarda los permisos con los que venía, y el agente los recupera al retomarla. La que la instala lanza el agente con los suyos escritos, hasta que reciba ahí su primer pedido; si no tiene ninguno elegido, con los que preguntan antes de cada cambio.
  - **`pendingWork`** (la tarea que quedó a medias) sí se toma: al abrir la sesión, la computadora que la instala le manda al agente su propio mensaje fijo para que siga. En los paquetes de la carpeta de iCloud, solo cuando lo pedís con «Retomar».
  - **`kind`** solo puede cambiar entre `claude`, `codex` y `grok`. Se rechaza el paquete si convierte una sesión que ya estaba en otra cosa, o si trae una segunda opinión con un agente que no tiene solo lectura.
- **Se borra del servidor** (`DELETE`) al instalarse. Si nadie lo instala, la computadora que lo subió lo borra a los 7 días.

## 6. Sumar una computadora

Este paso usa:
- `S`: un código de 10 bytes al azar (80 bits). Se ve en la pantalla de la nueva y nunca pasa por el servidor.
- `R`: el id del pedido.
- `A`: el id de la cuenta.

**La clave de los MAC:**

```
K = HKDF-SHA256(IKM = S, sal = vacía, info = "havebee/v1/pair" ‖ A ‖ R, 32)
```

**Cómo se arma un MAC:**

```
MAC(etiqueta, campos…) = HMAC-SHA256(K, "havebee/v1/pair-" ‖ etiqueta ‖ (u32(largo) ‖ campo)…)
```

**La suite de HPKE:**
- modo base;
- DHKEM(X25519, HKDF-SHA256);
- HKDF-SHA256;
- AES-256-GCM;
- `info = "havebee/v1/pair" ‖ A ‖ R ‖ P`.

**Los pasos:**
1. **La nueva** crea un par X25519 (`P` es la clave pública de 32 bytes) y el código `S`.
   - Manda al servidor `{id: R, publicKey: P, tag: MAC("request", P)}`.
   - Muestra `S` como 16 caracteres de Crockford en 4 grupos.
2. **La que ya estaba** recibe el pedido y escribís `S`.
   - Comprueba el `tag` con el `P` que le llegó. Si no coincide, el código está mal o el servidor cambió la clave, y no sigue.
3. **La que ya estaba** cifra `AK` para `P` con HPKE. Obtiene `enc` y `ct`.
   - Manda `{id: R, encapsulatedKey: enc, ciphertext: ct, tag: MAC("approval", P, enc, ct)}`.
4. **El servidor** guarda la aprobación y deja aprobada a la computadora que hizo el pedido.
5. **La nueva** comprueba el `tag` con su `S`. Si coincide, la aprobación viene de quien escribió el código. Abre `ct` con su clave privada, obtiene `AK` y borra el pedido.

**Por qué es seguro.** Sin `S`, el servidor no puede cambiar `P` (paso 2) ni armar una aprobación falsa (paso 4). Para sacar `S` de un `tag`, tendría que probar 2⁸⁰ códigos mientras el pedido está abierto, y eso no es posible. Una vez terminado el pedido, `S` ya no sirve.

## 7. Kit de recuperación

- **Secreto.** Son 16 bytes al azar (128 bits).
- **Código.** El secreto en Crockford son 26 caracteres. Se les suman 2 de control y quedan 28, en 7 grupos de 4.
  - El control son los 10 primeros bits de `SHA-256("havebee/v1/recovery-check" ‖ secreto)`, tomados de a 5.
  - Si no coincide, el código está mal escrito.
- **En el servidor.** Se guarda `AK` cifrada como paquete de tipo `0x03`, con el secreto como IKM y el id de la cuenta como contexto.
- **Prueba del kit.** `prueba = HKDF-SHA256(IKM = secreto, sal = vacía, info = "havebee/v1/recovery-proof" ‖ A, 32)`, con `A` el id de la cuenta.
  - El servidor guarda solo `SHA-256(prueba)`.
  - Para entrar con el kit, la computadora manda la prueba. Si coincide, el servidor la aprueba y recién ahí le da `AK` cifrada con el kit. Sin el kit no recibe nada.
  - Un kit nuevo cambia las dos cosas, y el anterior deja de servir.
  - La prueba no sirve para abrir nada.
- **Por qué no hace falta estirar la clave.** Como el secreto es al azar y de 128 bits, no se puede adivinar.

## 8. Lo que el servidor ve y lo que no se protege

- **Lo que ve:**
  - el mail de la cuenta;
  - las fechas;
  - cuántos dispositivos hay;
  - los ids, las cantidades, los tamaños y las fechas de los objetos;
  - la IP de cada pedido mientras lo atiende.
- **Tamaños.** El tamaño cifrado deja ver más o menos cuánto pesa cada cosa.
- **Lo que llega se mide antes de bajarlo.** Tope por tipo, sin cifrar: `lease` 64 KB, `settings` 1 MB, `project` 32 MB, `history` 512 MB, `conversation` 1 GB y `transfer` 2 GB. Lo que pasa del tope no se baja ni se sube.
- **Los ids** van en minúsculas, como los escribe `uuid`. Lo que venga con otra forma se ignora: sería la misma cosa dos veces.
- **Lo que no pasa la verificación** no se usa, y la app dice cuántas cosas son.
- **Subidas grandes.** La app marca las subidas grandes, que son las conversaciones y el código. Así, si el disco se llena, el servidor frena primero esas. Por eso el servidor sabe qué objetos son conversaciones o código, aunque no puede leerlos.
- **La primera lectura.** La primera vez que una computadora lee un objeto, no tiene un `last` para comparar. Si el servidor le diera una versión vieja, no lo notaría hasta ver una más nueva.
- **Un dispositivo que se saca.** Sigue conociendo `AK`. Sacarlo le corta el acceso al servidor y no puede volver a entrar: haría falta que lo apruebe otra computadora, o el kit (sección 3). Lo que ya tenía en su disco queda ahí. Si además alguien consiguiera los datos del servidor, con `AK` podría leer lo que se guardó después. Cambiar `AK` al sacar un dispositivo queda para una versión futura.

## 9. Ejemplos de prueba

**Entradas comunes:**
- `AK` = `000102…1f` (los bytes 0x00 a 0x1F);
- objeto y pedido = `00112233-4455-6677-8899-aabbccddeeff`;
- cuenta = `11111111-2222-3333-4444-555555555555`.

Los bytes «al azar» se toman en orden desde el valor indicado: primero la sal y después el nonce de cada paquete.

### 9.1 Objeto de una parte sin comprimir

**Entrada:**
- contenido `hola`;
- `meta = {"kind": "test"}`;
- primer reemplazo;
- azar desde `0x20`: la parte usa sal `20…3f` y nonce `40…4b`; el head, sal `4c…6b` y nonce `6c…77`.

**Resultado:**

```
parte = 48420101202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b76c5b524da613aa924ddc2d9a23882cde3f688cb31ba007fb7
chain = 4a325e9fff4b87c9ef817d07fa15e16820d605e7f6c86764063e152ef2d67850
head  = 484201024c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f7071727374757677d65b72b1cbd07a74d4294be384f48f930301edc90d3b3b13edcd5c915d3e2ce017b4c1d844f39c93fa81d7310d059a7fdb860e8d08dc062fc2fe90974a2b43debfbe7244c7d9d26025af9b22ca981e6f3f37c414fc3ece01fd53bcbe9a798f4252bfd4098a21540d6795ede3b9dac716c614c9ef4ea4671703086a2b12ac4eb7a801862bcf83017435fbb72d2bcc9e892c21f01bdbec22d00b703a3e2e21e2d814306036dc3f2dfd240e59ac59909209ee7beefdaf0081704216bcdc7a7bcda4c9d59dbf48329c9ccadd65f189389c7e851e0e722d
```

El head es JSON con las claves ordenadas. Otra plataforma no tiene que reproducirlo byte a byte, solo descifrarlo y leerlo.

### 9.2 Parte comprimida

Solo para descifrar.

**Entrada:**
- contenido: `havebee ` repetido 64 veces (512 bytes);
- el mismo azar que en 9.1.

**Resultado:**

```
parte = 48420101202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b77c5b526dec21de90e2811d9589a705931249b059d1fc1836c028be39129ff162ad7a413
head  = 484201024c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f7071727374757677d65b72b1cbd07a74d42919ba83f183c70b56b89d006e3b13ba960f925c3d7db644b0c58942f5c991a888d06451029e7b8ed55fdf5f82072e97ae99901a281189baba2541c0dfdd6b22fd9b22ca981e6f3f37c414fc3ece01fd53bcbe9a798f4252bfd4098a21540d6795ede3b9dac716c614c9ef4ea4671703086a2b12ac4eb7a801862bcf83017435fbb72d2bcc9e892c21f01bdbec22d00b703a3e2e21e2d814306036dc3f2dfd240e59ac59909209ee7beefdaf0081704216bcdc7a7ad0b493d5d1ac0f4549baea87398ecec7bb514bc95a803254e5
```

### 9.3 Kit de recuperación

**Entrada:**
- secreto `808182…8f`;
- azar desde `0x90`: sal `90…af` y nonce `b0…bb`.

**Resultado:**

```
código = G20R-50W4-GP38-F249-HA5R-S3CE-HWPM
kit    = 48420103909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbc379ab076e54a3fa077a93960dcd7302f8f7b5c77926659e7ef55a89f9c22bebda940c33a3e54f4e6b925437da02efbc
```

### 9.4 Prueba del kit y nombre de una computadora

**Entrada:**
- el secreto del kit de 9.3;
- nombre `Mac de prueba`;
- id de la computadora = el id de la cuenta;
- azar desde `0xd0`.

**Resultado:**

```
prueba del kit  = 648844df800f1fa19cbf1b4b5958827afd2dd85606aaa683d5fb7c6783959a4a
SHA-256(prueba) = 882d9bc16eee2fe188f7e55378c5026271eb1652e026410fb4995ddce61a4bd8
nombre         = 48420104d0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbc429dc0434b45357d6bf295644b43026eb0b68c94d02ed9d45a9f57a0a
```

### 9.5 Sumar una computadora

**Entrada:**
- clave privada X25519 de la nueva = `a0a1…bf`;
- `S` = `c0c1…c9`.

HPKE usa una clave efímera al azar, así que la aprobación es solo para descifrar: tiene que dar `AK`.

**Resultado:**

```
código            = R30W-5GY4-RQ3C-FJ69
P                 = 605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c
tag del pedido    = 535112e22ea75a585ffcfc82be3c324669f83cb98572a6a73f5f93efb87ce28a
enc               = 4d1455d06bf45e6f04e9ebfadce035c534639339fddf322a0f921f0c43997158
ct                = 0c24ebe909951f9543baeeeeb0cdd505fdf41819efef45c5b25bc5fc346944e79ebd0cc78f19b2aa24575bb805c23ee5
tag de aprobación = b2b04dbf2668f598f67d0e4156930b2663079ca108ac6a8bae3bc568879986d1
```

### 9.6 Ids de objetos

Con `AK` = `000102…1f`. Calculados aparte con HKDF y HMAC de Python.

```
project  6f2c1b0e-8d4a-4c2e-9b1f-3a5d7e9c0b12  → 5aacc17a-8088-6308-bb90-d285514ebc7d
settings settings                              → 6292bc9f-8c78-f614-9e06-36b7026c48d9
```
