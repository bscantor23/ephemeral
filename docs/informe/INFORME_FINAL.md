<p class="kicker">Criptografía Aplicada · Ingeniería en Telemática · Universidad Distrital Francisco José de Caldas</p>

# Informe técnico final (E4)

<p class="subtitle">Mensajería segura extremo a extremo — UD-Chat E2EE</p>

| Dato | Respuesta del grupo |
|:---|:---|
| **Alternativa elegida** | Alternativa A — Mensajería segura extremo a extremo |
| **Docente** | Msc. Ing. Óscar Espejo Mojica |
| **Fecha de entrega** | Lunes 30 de noviembre de 2026 (E3–E6) |
| **Repositorio** | https://github.com/bscantor23/ephemeral |

| Integrante | Código |
|:---|:---|
| **Jose Alejandro Grande** | 20252678002 |
| **Brayan Steban Cantor** | 20252678006 |
| **Jonathan Steven Malambo** | 20252678010 |

---

## Resumen

Este informe describe el diseño, la implementación y la validación de UD-Chat E2EE (Ephemeral), un servicio de mensajería uno a uno con cifrado extremo a extremo. El servidor actúa solo como directorio de claves públicas y como buzón de retransmisión; nunca recibe material que le permita leer las conversaciones. Los clientes, escritos en Flutter, generan y custodian sus claves, establecen una clave de sesión con un X3DH simplificado sobre ECDH P-256, derivan una clave distinta por mensaje con un ratchet simétrico HMAC-SHA256 y cifran con AES-256-GCM. La identidad entre usuarios se verifica con números de seguridad de 60 dígitos y con una alerta cuando la clave de un contacto cambia. Se demuestran de forma reproducible seis ataques (A1 a A6) del enunciado, todos detenidos por un mecanismo concreto del diseño.

---

## 1. Introducción

La confidencialidad de un servicio de mensajería no debería depender de la buena fe del operador del servidor. El cifrado en tránsito (TLS) protege el canal, pero el servidor recibe el contenido en claro. En el cifrado extremo a extremo, en cambio, solo los dispositivos de los participantes conocen las claves.

El grupo eligió la Alternativa A del enunciado: construir una versión simplificada pero correcta del modelo del Protocolo Signal [1], [2]. Los objetivos fueron:

1. Que el servidor no pueda leer el contenido aunque se vuelque su base de datos.
2. Que el servidor tampoco pueda interponerse sustituyendo claves públicas sin que el cliente lo detecte.
3. Que cada mensaje use una clave distinta y que la filtración de la clave actual no exponga los mensajes anteriores.
4. Usar exclusivamente primitivas de bibliotecas reconocidas, sin implementaciones propias.

El sistema tiene tres componentes: dos o más clientes Flutter (compilados a web, que es la plataforma de la demostración), un servidor FastAPI con PostgreSQL y un conjunto de scripts y pruebas que actúan como red team. Todo se ejecuta con `docker compose up`.

---

## 2. Modelo de amenazas

### 2.1 Adversario

Se adopta completo el adversario de la sección 4.1 del enunciado:

- **Servidor honesto pero curioso:** ejecuta el protocolo, pero su operador, o quien obtenga acceso a la base de datos, intenta leer el contenido. En la variante fuerte, el servidor **sustituye claves públicas** para interponerse entre dos usuarios.
- **Atacante activo de red:** puede interceptar, modificar, eliminar y reenviar mensajes entre clientes y servidor.
- **Fuera de alcance:** malware en el dispositivo del usuario, canales laterales y denegación de servicio.

La confidencialidad y la integridad del contenido no dependen de TLS. Por eso, en las demostraciones el propio servidor actúa como atacante (modo malicioso) o se manipulan directamente los datos que almacena.

### 2.2 Activos

| Activo | Dónde está | Qué lo protege |
|:---|:---|:---|
| Contenido de los mensajes | Cliente (en claro), servidor (cifrado) | AES-256-GCM con clave por mensaje |
| Claves privadas de identidad y prekeys | Solo en el cliente | Almacén local cifrado con PBKDF2 + AES-GCM |
| Autenticidad de las claves públicas | Directorio del servidor | Firmas ECDSA, TOFU y safety number |
| Cuenta del usuario | Servidor | Argon2id, límite de intentos, token opaco |
| Historial local | Cliente | Almacén local cifrado |

### 2.3 Análisis STRIDE

Las amenazas se clasificaron con STRIDE [14].

| STRIDE | Amenaza concreta | Control de diseño | Ataque |
|:---|:---|:---|:---|
| Spoofing | El servidor sustituye la signed prekey de B | Verificación obligatoria de la firma ECDSA con la identidad de B | A1 |
| Spoofing | El servidor sustituye la identidad completa de B | TOFU, alerta de cambio de clave, bloqueo del envío y safety number | A2 |
| Spoofing | Robo o adivinación de credenciales | Argon2id, 5 intentos por minuto, token de 256 bits | — |
| Tampering | Modificar un byte del texto cifrado o de la cabecera | Etiqueta GCM sobre texto cifrado y datos asociados | A3 |
| Tampering | Reenviar un mensaje antiguo | `msg_num` autenticado y registro de mensajes procesados | A4 |
| Repudiation | Un usuario niega haber publicado sus claves | Las claves públicas van firmadas; los mensajes son deliberadamente repudiables, como en Signal | — |
| Information disclosure | Volcado de la base de datos | El servidor solo almacena textos cifrados, claves públicas y hashes | A5 |
| Information disclosure | Filtración de la clave del mensaje actual | Ratchet HMAC de un solo sentido y borrado de claves usadas | A6 |
| Denial of service | Saturar la API o borrar mensajes en cola | Fuera de alcance; se documenta como limitación | — |
| Elevation of privilege | Leer el buzón de otro usuario | Autorización por el `user_id` del token en cada endpoint y en el WebSocket | — |

---

## 3. Diseño criptográfico

La especificación completa del protocolo está en `docs/PROTOCOL.md`. Esta sección resume cada decisión y su justificación.

### 3.1 Claves de cada usuario

| Clave | Algoritmo | Vida | Uso |
|:---|:---|:---|:---|
| `IK_sign` | ECDSA P-256 | Permanente | Firma `IK_dh` y las signed prekeys; base del safety number |
| `IK_dh` | ECDH P-256 | Permanente | Participa en DH1 y DH2 de X3DH |
| `SPK` | ECDH P-256 | 7 días | Participa en DH1 y DH3; se publica firmada |
| `EK` | ECDH P-256 | Un uso | Participa en DH2 y DH3; se borra al derivar la clave de sesión |

Las claves se generan en el cliente. Al registrarse, el cliente publica `identity_sign_pub`, `identity_dh_pub` e `identity_dh_sig = Sign(IK_sign, identity_dh_pub)`; después del inicio de sesión publica la SPK con su firma. La SPK se renueva cuando le queda menos de un día de vigencia, y las anteriores se conservan catorce días para poder descifrar mensajes diferidos que las usen.

Se eligió P-256 en lugar de X25519/Ed25519 porque es la única curva disponible a la vez en la Web Crypto API del navegador y en BoringSSL (Android) a través de `package:webcrypto` [10]. Así hay un solo tipo de clave y una sola implementación del protocolo para las dos plataformas. P-256 ofrece unos 128 bits de seguridad, igual que X25519 y que RSA-3072 [11], con claves públicas de 65 bytes frente a 384.

**Formatos.** Las claves públicas viajan en formato raw sin comprimir (65 bytes) y las firmas en formato raw `r‖s` (64 bytes), que es el que produce Web Crypto. Todos los bytes se codifican en base64url sin relleno.

### 3.2 Establecimiento de sesión: X3DH simplificado

<p align="center"><img src="figuras/secuencia_x3dh.png" width="65%"></p>
<p align="center"><i>Figura 1. Establecimiento de claves entre A y B: A solo deriva la clave de sesión después de verificar las firmas del bundle de B.</i></p>

Cuando A escribe por primera vez a B:

1. A descarga el bundle de B (`GET /keys/{B}/bundle`).
2. A **verifica las dos firmas** con `identity_sign_pub` de B: la de `identity_dh_pub` y la de la signed prekey. Si alguna falla, la conversación no se inicia y se muestra una alerta. Esta verificación no es opcional: el código no tiene un camino que use un bundle sin verificar.
3. A compara la clave de identidad de B con la que tenía guardada (TOFU, *trust on first use*). Si es distinta, B queda en estado "clave cambiada" y el envío se bloquea.
4. A genera la clave efímera `EK_A` y calcula:

```
DH1 = ECDH(IK_dh_A, SPK_B)    DH2 = ECDH(EK_A, IK_dh_B)    DH3 = ECDH(EK_A, SPK_B)
SK  = HKDF-SHA256(DH1 ‖ DH2 ‖ DH3, salt = 0³², info = "Ephemeral-E2EE-X3DH", 32 bytes)
```


Por último, la privada de `EK_A` y los resultados DH se descartan. Todos los mensajes de la sesión llevan `EK_A` pública y el identificador de la SPK usada (cabecera X3DH), de modo que el receptor puede crear la sesión con cualquiera de ellos (ver sección 5.7).

Los acuerdos usan ECDH sobre P-256 [7] y la derivación usa HKDF [4]; el cliente rechaza claves públicas que no estén en la curva al importarlas.


B repite el cálculo con sus privadas (`SPK_B`, `IK_dh_B`) y las públicas de A, y obtiene la misma `SK`. DH1 autentica a A ante B, DH2 autentica a B ante A, y DH3 aporta frescura y *forward secrecy* respecto de las claves de identidad [1]. Las *one-time prekeys* se omitieron, como permite el enunciado.

**Una sesión por dirección.** Cada sentido de la conversación (A→B y B→A) tiene su propio X3DH y su propio `chat_session_id`. Esto evita la colisión cuando los dos usuarios inician la conversación al mismo tiempo y hace que cada cadena tenga un solo dueño, sin necesidad del ratchet Diffie-Hellman.

### 3.3 Ratchet simétrico y clave por mensaje

```
MK_n       = HMAC-SHA256(CK_n, 0x01)
CK_{n+1}   = HMAC-SHA256(CK_n, 0x02)          (CK_0 = SK)
K_n ‖ IV_n = HKDF-SHA256(MK_n, salt = 0³², info = "Ephemeral-E2EE-MsgKeys", 44 bytes)
```

Después de calcular `CK_{n+1}` se borra `CK_n`, y después de cifrar o descifrar se borran `MK_n`, `K_n` e `IV_n`. Como HMAC [5] es una función de un solo sentido, conocer `CK_{n+1}` o `MK_n` no permite calcular las claves anteriores: esa es la *forward secrecy* que exige el ataque A6. El esquema sigue la cadena simétrica del Double Ratchet [2].

**Unicidad de nonces.** El IV de 96 bits se deriva de la misma clave de mensaje y no se transmite. Como cada mensaje usa una clave AES distinta, el par (clave, IV) nunca se repite por construcción, sin depender de un generador aleatorio ni de un contador compartido. Esto cumple la condición de NIST SP 800-38D [9].

### 3.4 Cifrado autenticado

```
plaintext  = JSON { "body": texto, "sent_at": fecha ISO-8601 }
AAD        = "{sender_id}:{recipient_id}:{protocol_version}:{msg_num}:{chat_session_id}"
ciphertext = AES-256-GCM(K_n, IV_n, plaintext, AAD)       (texto cifrado ‖ etiqueta de 128 bits)
```

Los datos asociados atan el mensaje a sus dos participantes, a la versión del protocolo, a su posición en la cadena y a la sesión. Cambiar cualquiera de esos campos en tránsito invalida la etiqueta (A3). Incluir `msg_num` impide además que un atacante cambie el contador para saltarse la protección contra replay (A4).

Se eligió AES-256-GCM en lugar de ChaCha20-Poly1305 porque es el AEAD nativo de Web Crypto (ChaCha20 no está disponible en el navegador) y tiene aceleración por hardware en equipos y teléfonos actuales.

### 3.5 Recepción y protección contra replay

El receptor lleva, por sesión, el índice del siguiente mensaje esperado y un conjunto de hasta 50 claves de mensajes saltados (para mensajes que llegan fuera de orden). Un mensaje con `msg_num` ya procesado y que no esté entre las claves saltadas se rechaza como replay. El estado de la cadena solo se guarda si el descifrado es correcto: un mensaje alterado no consume ni avanza la cadena. Los mensajes rechazados quedan visibles en el chat con el motivo.

### 3.6 Verificación de identidad entre usuarios

```
K1, K2 = orden_lexicográfico(identity_sign_pub_A, identity_sign_pub_B)
H_0 = SHA-512(0x00 ‖ K1 ‖ K2);    H_i = SHA-512(H_{i-1} ‖ K1 ‖ K2),  i = 1..5199
grupo_j = entero(H_5199[5j .. 5j+5)) mod 100000,   j = 0..11
```

El resultado son 60 dígitos en 12 grupos, iguales en ambos clientes. También se muestran como código QR (`ephemeral-sn:v1:<dígitos>`). Las 5200 iteraciones siguen el criterio de Signal: encarecen la búsqueda de una clave falsa cuyo número se parezca al real. Cada contacto tiene tres estados: *no verificado* (primera clave vista), *verificado* (el usuario comparó el número) y *clave cambiada* (alerta y envío bloqueado hasta que el usuario acepte la nueva clave).

<table><tr><td><img src="evidencias/05_numero_seguridad_alice.png" width="100%"></td><td><img src="evidencias/06_numero_seguridad_bob.png" width="100%"></td></tr></table>
<p align="center"><i>Figura 2. Número de seguridad y QR en los clientes de Alice (izquierda) y de Bob (derecha): son idénticos.</i></p>

### 3.7 Autenticación ante el servidor

| Elemento | Parámetros | Justificación |
|:---|:---|:---|
| Hash de contraseñas | Argon2id (PyNaCl/libsodium), 64 MiB, 3 iteraciones, sal aleatoria | Función lenta y con uso de memoria, resistente a ataques con GPU [8] |
| Concurrencia de Argon2id | Máximo 4 cálculos simultáneos | Acota la memoria del servidor (256 MiB) |
| Límite de intentos | 5 inicios de sesión por minuto por usuario | Frena la adivinación en línea |
| Token de sesión | 32 bytes aleatorios (`secrets`), vigencia de 60 min; se guarda su SHA-256 | Opaco y revocable al instante, a diferencia de un JWT [15]; si se filtra la base de datos no sirve para suplantar |

Al iniciar sesión, el cliente compara la identidad que devuelve el servidor con la que tiene en su almacén local, y rechaza el inicio de sesión si son distintas.

### 3.8 Almacenamiento local en el cliente

Todo lo que el cliente guarda (claves privadas, estado de las cadenas, contactos e historial) se cifra con AES-256-GCM. La clave se deriva de la contraseña con PBKDF2-SHA256, 600 000 iteraciones y una sal aleatoria de 16 bytes, siguiendo la recomendación de OWASP para PBKDF2-HMAC-SHA256 [16] y NIST SP 800-132 [17]. Se usa PBKDF2 y no Argon2id porque Web Crypto no ofrece Argon2; el enunciado permite PBKDF2 justificado. Cada registro usa un IV aleatorio, y en los datos asociados van el usuario, la colección y la clave del registro, de modo que un registro cifrado no se puede mover a otra posición sin que se detecte. Las privadas se exportan en formato JWK porque Firefox no exporta PKCS#8 para claves de curva elíptica.

### 3.9 Tabla de usos del hash

| Uso | Función | Justificación |
|:---|:---|:---|
| Contraseñas en el servidor | Argon2id | Secreto de baja entropía: requiere una función lenta y con memoria |
| Almacén local del cliente | PBKDF2-SHA256, 600 000 it. | Única KDF de contraseñas en Web Crypto; iteraciones según OWASP |
| Clave de sesión (X3DH) | HKDF-SHA256 | Convierte los secretos DH en una clave uniforme e independiente |
| Clave e IV de cada mensaje | HKDF-SHA256 | Separa la clave AES y el IV a partir de `MK_n` |
| Cadena de claves | HMAC-SHA256 | De un solo sentido: da forward secrecy |
| Safety number | SHA-512 [6] iterado 5200 veces | Huella comparable por personas y costosa de falsificar |
| Tokens en la base de datos | SHA-256 | El token ya tiene 256 bits de entropía; basta un hash rápido |
| Firmas ECDSA | SHA-256 | Resumen del dato firmado, acorde a P-256 [12] |

No se usa MD5 ni SHA-1, y no hay ningún modo sin autenticación (ECB, CBC o CTR sin MAC).

---

## 4. Implementación

### 4.1 Arquitectura

<p align="center"><img src="figuras/arquitectura.svg" width="85%"></p>
<p align="center"><i>Figura 3. Arquitectura: clientes Flutter, servidor no confiable y red team.</i></p>

| Componente | Tecnología | Responsabilidad |
|:---|:---|:---|
| Cliente | Flutter 3.24 (Dart), `package:webcrypto` | Claves, X3DH, ratchet, AEAD, safety number, almacén cifrado, interfaz |
| Servidor | Python 3.12, FastAPI, arquitectura hexagonal | Registro, inicio de sesión, directorio de bundles, buzón y WebSocket |
| Persistencia | PostgreSQL 16 (servidor), IndexedDB vía sembast (cliente) | Usuarios, bundles y cola de mensajes; historial local cifrado |
| Proxy | Nginx | Sirve el cliente web y redirige `/api` y `/ws` a la API |
| Despliegue | Docker Compose | `docker compose up --build` reproducible en localhost |

### 4.2 Cliente

El cliente separa la lógica criptográfica (`lib/core/crypto`, Dart sin dependencias de Flutter) del almacenamiento (`lib/core/storage`), de la red (`lib/core/net`), de los servicios (`lib/services`) y de las pantallas (`lib/features`). Los módulos criptográficos son los siguientes:

| Archivo | Contenido |
|:---|:---|
| `identity_keys.dart` | Generación de claves, firma y verificación de bundles |
| `x3dh.dart` | X3DH del emisor y del receptor |
| `ratchet.dart` | Cadena HMAC y claves saltadas |
| `aead.dart` | Derivación de clave e IV, y AES-256-GCM con datos asociados |
| `session.dart` | Sesiones de envío y recepción en el formato de la API |
| `safety_number.dart` | Cálculo y comparación del número de seguridad |

El servicio de mensajería procesa los mensajes de uno en uno, para que el WebSocket y la sincronización de pendientes no modifiquen la misma cadena a la vez. Guarda el estado del ratchet antes de enviar, para no reutilizar nunca una clave, y deduplica por identificador los mensajes que llegan por las dos vías. Además, confirma cada mensaje con un acuse (`ack`) para que el servidor pueda purgarlo.

### 4.3 Servidor

El servidor sigue una arquitectura hexagonal con cinco módulos (`auth`, `keys`, `users`, `messages` y `health`). No ejecuta ninguna operación criptográfica por mensaje: almacena el texto cifrado tal como llega, lo entrega por WebSocket si el destinatario está conectado y, si no, lo deja pendiente hasta que se recupere con `GET /messages/pending`. Los mensajes confirmados se purgan después de 60 minutos. El contrato de la API está en `docs/api.yaml`.

### 4.4 Implementación de referencia e interoperabilidad

`server/tests/helpers/protocol_v1.py` implementa el mismo protocolo en Python con `cryptography` (pyca). Un script genera vectores de prueba con claves deterministas, y las pruebas del cliente comprueban que Dart obtiene la misma clave de sesión, la misma cadena de claves y el mismo safety number, y que descifra los mensajes cifrados en Python. Los vectores contienen claves privadas de prueba, así que se generan al ejecutar las pruebas y no se versionan: el enunciado exige que no haya claves privadas en el repositorio.

### 4.5 Pruebas e integración continua

| Conjunto | Cantidad | Qué cubre |
|:---|:---|:---|
| Servidor: unidad e integración | 253 | Casos de uso, reglas, adaptadores, endpoints y WebSocket |
| Servidor: e2e | 19 | Flujo completo contra PostgreSQL |
| Cliente: VM | 42 | Protocolo, ataques, interoperabilidad con Python, servicios y pantallas |
| Cliente: Chrome | 36 | Las mismas pruebas con la Web Crypto real del navegador |
| Cliente contra el servidor real | 6 fases | Registro, tiempo real, entrega diferida, safety number, A1, A2, A3 y A4 contra la API y PostgreSQL |
| Scripts de ataque | 6 | A1 a A6 |

La cobertura total del servidor es del 99,76 %. El CI de GitHub Actions ejecuta en cada PR Gitleaks (búsqueda de secretos en el historial), las pruebas del servidor con cobertura mínima del 80 % en el código nuevo, los seis scripts de ataque y, para el cliente, `flutter analyze`, las pruebas en la VM y en Chrome, y el build web.

---

## 5. Ataques y evidencias

Cada ataque se demuestra de tres formas complementarias: un script en `attacks/`, pruebas automáticas del cliente y, cuando aplica, la interfaz funcionando contra el servidor real. Las evidencias completas están en el anexo E5.

### 5.1 A1. El servidor sustituye la signed prekey de B

**Reproducción.** La API se levanta con `MALICIOUS_MODE=swap_spk`, `MALICIOUS_TARGET_USERNAME=bob` y `MALICIOUS_ATTACKER_USERNAME=mallory`. Cuando cualquier usuario pide el bundle de Bob, el servidor entrega la signed prekey de Mallory (una cuenta registrada normalmente, cuyas privadas Mallory sí conoce).

**Resultado.** El cliente de Alice verifica la firma de la SPK con la identidad de Bob y la verificación falla: muestra "Claves no auténticas" y no inicia la conversación. El log de la API registra `[MALICIOUS_MODE=swap_spk] bundle de 'bob' sustituido por claves de 'mallory'`.

Evidencia: `A1_log_api_swap_spk.txt` (log de la API) y prueba en vivo `live_server_test.dart` (fase `swap_spk`).

<p align="center"><img src="evidencias/07_A1_claves_no_autenticas.png" width="75%"></p>
<p align="center"><i>Figura 4. A1 contra el servidor real en modo swap_spk: el cliente rechaza las claves de Bob y no inicia la conversación.</i></p>

**Mecanismo.** La verificación ECDSA de la SPK con `IK_sign` de Bob es obligatoria antes de usarla.

### 5.2 A2. El servidor sustituye también la identidad de B

**Reproducción.** `MALICIOUS_MODE=swap_identity`: el servidor entrega la identidad completa de Mallory en el bundle de Bob. Todas las firmas son válidas, porque Mallory firmó sus propias claves.

**Resultado.** Alice ya conocía la identidad real de Bob. Al abrir el chat, el cliente vuelve a verificar el bundle, detecta que la clave de identidad cambió, muestra un banner rojo y bloquea el envío. El safety number que ve Alice deja de coincidir con el que ve Bob.

Evidencia: `A2_log_api_swap_identity.txt` y prueba en vivo (fase `swap_identity`).

<table><tr><td><img src="evidencias/08_A2_clave_cambiada.png" width="100%"></td><td><img src="evidencias/09_A2_numero_distinto.png" width="100%"></td></tr></table>
<p align="center"><i>Figura 5. A2 en modo swap_identity: alerta de clave cambiada con el envío bloqueado (izquierda) y número de seguridad distinto del que ve Bob (derecha; compárese con la Figura 2).</i></p>

**Mecanismo.** TOFU con alerta de cambio y comparación del safety number por un canal externo. Este ataque muestra por qué la firma sola no basta: el servidor puede presentar una identidad completa y bien firmada, y solo la verificación entre personas lo detecta.

### 5.3 A3. Alteración de un byte del texto cifrado

**Reproducción.** Se modifica un byte del campo `ciphertext` de un mensaje pendiente directamente en PostgreSQL, y también en el script `attack_a3_tamper.py` y en las pruebas del cliente.

**Resultado.** El receptor rechaza el mensaje con "Mensaje alterado: la etiqueta de autenticación no coincide". El mensaje rechazado no avanza la cadena, así que los mensajes legítimos siguientes se descifran con normalidad. Alterar `msg_num`, que forma parte de los datos asociados, también invalida la etiqueta.

Evidencia: `A3_alteracion_bd.txt` (UPDATE sobre PostgreSQL) y prueba en vivo (fase `a3_receive`).

### 5.4 A4. Reenvío de un mensaje antiguo

**Reproducción.** Se reinyecta en la base de datos un mensaje ya entregado, con otro identificador. También se reproduce en `attack_a4_replay.py` y en las pruebas del cliente.

**Resultado.** El receptor detecta que ese `msg_num` ya fue procesado y lo descarta con el motivo "Mensaje repetido (replay) descartado". Si el atacante cambia el `msg_num` para evadir el control, falla la etiqueta GCM (A3).

Evidencia: `A4_reinyeccion_bd.txt` (INSERT sobre PostgreSQL) y prueba en vivo (fase `a4_receive`).

<p align="center"><img src="evidencias/10_A3_A4_alterado_y_replay.png" width="75%"></p>
<p align="center"><i>Figura 6. Vista de Bob: el mensaje alterado en la base de datos se rechaza (A3), el siguiente mensaje legítimo se entrega y el mensaje reinsertado se descarta como replay (A4).</i></p>

### 5.5 A5. Volcado de la base de datos

**Reproducción.** `pg_dump` de la base de datos después de una conversación, y el script `attack_a5_db_dump.py`.

**Resultado.** El volcado contiene solo claves públicas, firmas, hashes Argon2id, hashes SHA-256 de tokens y mensajes en forma de texto cifrado opaco. No hay ninguna clave privada, de sesión ni de mensaje, así que no se puede descifrar ningún mensaje.

Evidencia: `A5_volcado_bd.txt` (consultas a `messages`, `users`, `prekey_bundles` y `sessions`). Las contraseñas aparecen como `$argon2id$v=19$m=65536,t=3,p=1$...`.

### 5.6 A6. Filtración de la clave del mensaje actual

**Reproducción.** `attack_a6_forward_secrecy.py` y la prueba del cliente toman la clave de cadena y la clave de mensaje vigentes e intentan descifrar los mensajes anteriores.

**Resultado.** Fallan: las claves anteriores se borraron y no se pueden reconstruir porque HMAC es de un solo sentido.

### 5.7 Hallazgo durante las pruebas contra el servidor real

Al reproducir A3 contra el servidor real se alteró el **primer** mensaje de una sesión, que en la versión inicial era el único que llevaba la cabecera X3DH. El receptor lo rechazó correctamente, pero al no poder descifrarlo tampoco creó la sesión, y todos los mensajes siguientes, que no traían cabecera, se rechazaron con "no existe la sesión". Un atacante podía así bloquear una conversación de forma permanente alterando un solo mensaje.

La corrección sigue la práctica de Signal: la cabecera X3DH (`ephemeral_pub` y `signed_prekey_id`) se incluye en todos los mensajes de la sesión, y el receptor crea la sesión con el primero que logra descifrar. Esto cuesta unos 100 bytes por mensaje y no debilita el protocolo, porque la cabecera solo contiene claves públicas, y la integridad y el replay siguen controlados por la etiqueta GCM y la cadena. Después de la corrección, la prueba en vivo confirma que el mensaje alterado se rechaza y que el siguiente mensaje legítimo se entrega con normalidad.

Este caso muestra por qué no basta con que cada mecanismo funcione por separado: el rechazo de A3 era correcto, pero su interacción con el establecimiento de la sesión producía una denegación de servicio.

### 5.8 Resumen

| Ataque | Mecanismo | Script | Prueba automática del cliente | Demo en la interfaz |
|:---|:---|:---|:---|:---|
| A1 | Firma ECDSA obligatoria | Sí | Sí | Sí |
| A2 | TOFU + safety number | Sí | Sí | Sí |
| A3 | Etiqueta GCM + datos asociados | Sí | Sí | Sí |
| A4 | Contador autenticado + registro | Sí | Sí | Sí |
| A5 | Solo texto cifrado en el servidor | Sí | Sí | Sí (psql) |
| A6 | Ratchet HMAC + borrado | Sí | Sí | — |

---

## 6. Limitaciones conocidas

1. **Sin recuperación tras compromiso.** Solo se implementó la cadena simétrica, sin el ratchet Diffie-Hellman del Double Ratchet. Si se filtra la clave de cadena actual, los mensajes **futuros** de esa sesión quedan expuestos hasta que se inicie una sesión nueva.
2. **Claves saltadas.** Para tolerar mensajes fuera de orden se guardan hasta 50 claves de mensajes no recibidos. Mientras existan, esos mensajes no tienen forward secrecy.
3. **Sin TLS en la demostración local.** El E1 preveía TLS local en Nginx. La confidencialidad y la integridad del contenido no dependen de TLS, pero los tokens de sesión y los metadatos sí viajan sin cifrar en localhost. En un despliegue real, TLS es obligatorio.
4. **Metadatos visibles para el servidor.** El servidor sabe quién escribe a quién, cuándo y el tamaño aproximado de cada mensaje.
5. **La cuenta queda atada al dispositivo.** Las claves privadas solo existen en el navegador donde se creó la cuenta. No hay copia de seguridad ni transferencia a otro dispositivo, e iniciar sesión desde otro navegador no da acceso a las conversaciones.
6. **Custodia de claves en el navegador.** El almacén está cifrado con una clave derivada de la contraseña, pero las claves se manejan en la memoria de la página mientras la sesión está abierta. Un malware o una extensión maliciosa podrían capturarlas; este caso está fuera de alcance en el modelo de amenazas.
7. **TOFU.** La primera clave que se ve de un contacto se acepta sin verificar. La protección completa contra un servidor malicioso desde el primer contacto exige comparar el safety number.
8. **Límite de intentos en memoria.** El limitador de inicios de sesión vive en la memoria de un solo proceso de la API; con varias réplicas habría que moverlo a un almacenamiento compartido.
9. **Android.** El proyecto se puede compilar para Android, pero la demostración y las pruebas se hicieron en web.

---

## 7. Conclusiones

1. Separar estrictamente qué hace el cliente y qué hace el servidor fue la decisión central: el servidor no tiene ninguna clave que le permita leer los mensajes, y por eso un volcado completo de su base de datos (A5) no revela contenido.
2. Firmar las claves públicas es necesario pero no suficiente. A1 se detiene con la firma, pero A2 muestra que un servidor malicioso puede presentar una identidad completa y bien firmada. Solo la verificación entre personas (safety number) y la alerta de cambio de clave cierran ese hueco.
3. Derivar el IV de la misma clave de mensaje garantiza la unicidad de nonces por construcción, sin depender de un contador compartido ni del azar, que es donde suelen fallar los sistemas reales.
4. Incluir en los datos asociados los identificadores, la versión, el contador y la sesión convierte la etiqueta GCM en la defensa simultánea contra la alteración (A3) y contra la manipulación del contador en el replay (A4).
5. Tener una implementación de referencia independiente en Python y vectores compartidos permitió comprobar que la especificación es inequívoca: dos implementaciones en lenguajes y bibliotecas distintos obtienen los mismos resultados.
6. Las extensiones naturales del trabajo son el ratchet Diffie-Hellman para recuperarse de un compromiso, el acuerdo híbrido con ML-KEM [3], [13] y TLS en el despliegue.

---

## Referencias

[1] M. Marlinspike and T. Perrin, "The X3DH Key Agreement Protocol," Signal Specifications, rev. 1, Nov. 2016. [Online]. Available: https://signal.org/docs/specifications/x3dh/

[2] T. Perrin and M. Marlinspike, "The Double Ratchet Algorithm," Signal Specifications, rev. 1, Nov. 2016. [Online]. Available: https://signal.org/docs/specifications/doubleratchet/

[3] E. Kret and R. Schmidt, "The PQXDH Key Agreement Protocol," Signal Specifications, 2023. [Online]. Available: https://signal.org/docs/specifications/pqxdh/

[4] H. Krawczyk and P. Eronen, "HMAC-based Extract-and-Expand Key Derivation Function (HKDF)," IETF RFC 5869, May 2010.

[5] H. Krawczyk, M. Bellare, and R. Canetti, "HMAC: Keyed-Hashing for Message Authentication," IETF RFC 2104, Feb. 1997.

[6] National Institute of Standards and Technology, "Secure Hash Standard (SHS)," FIPS PUB 180-4, Aug. 2015.

[7] National Institute of Standards and Technology, "Recommendation for Pair-Wise Key-Establishment Schemes Using Discrete Logarithm Cryptography," NIST SP 800-56A Rev. 3, Apr. 2018.

[8] A. Biryukov, D. Dinu, D. Khovratovich, and S. Josefsson, "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications," IETF RFC 9106, Sep. 2021.

[9] M. Dworkin, "Recommendation for Block Cipher Modes of Operation: Galois/Counter Mode (GCM) and GMAC," NIST SP 800-38D, Nov. 2007.

[10] W3C, "Web Cryptography API," W3C Recommendation, Jan. 2017. [Online]. Available: https://www.w3.org/TR/WebCryptoAPI/

[11] E. Barker, "Recommendation for Key Management: Part 1 – General," NIST SP 800-57 Part 1 Rev. 5, May 2020.

[12] National Institute of Standards and Technology, "Digital Signature Standard (DSS)," FIPS PUB 186-5, Feb. 2023.

[13] National Institute of Standards and Technology, "Module-Lattice-Based Key-Encapsulation Mechanism Standard," FIPS 203, Aug. 2024.

[14] A. Shostack, *Threat Modeling: Designing for Security*. Indianapolis, IN, USA: Wiley, 2014.

[15] M. Jones, J. Bradley, and N. Sakimura, "JSON Web Token (JWT)," IETF RFC 7519, May 2015.

[16] OWASP Foundation, "Password Storage Cheat Sheet," OWASP Cheat Sheet Series. [Online]. Available: https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html

[17] M. S. Turan, E. Barker, W. Burr, and L. Chen, "Recommendation for Password-Based Key Derivation: Part 1: Storage Applications," NIST SP 800-132, Dec. 2010.
