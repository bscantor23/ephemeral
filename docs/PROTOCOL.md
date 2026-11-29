# Protocolo UD-Chat E2EE v1

Especificación del formato que usan el cliente Flutter, el cliente de referencia en Python y los scripts de ataque. Si algo de aquí cambia, se actualizan también `server/tests/helpers/crypto_fixtures.py` y `docs/test-vectors.json`.

## 1. Convenciones

- Bytes en la API: base64url **sin padding**.
- Claves públicas P-256: formato raw sin comprimir, 65 bytes (`0x04 || X || Y`).
- Firmas: ECDSA P-256 con SHA-256, formato raw `r || s` de 64 bytes (el que produce Web Crypto).
- UUID en texto: minúsculas, formato canónico con guiones.
- `HKDF` = HKDF-SHA256 (RFC 5869). `HMAC` = HMAC-SHA256.
- `0^32` = 32 bytes en cero.

## 2. Claves de cada usuario

| Clave | Algoritmo | Vida | Uso |
|---|---|---|---|
| `IK_sign` | ECDSA P-256 | Permanente | Firma `IK_dh` y las SPK; base del safety number |
| `IK_dh` | ECDH P-256 | Permanente | DH1 / DH2 de X3DH |
| `SPK` | ECDH P-256 | 7 días | DH1 / DH3 de X3DH; se publica firmada |
| `EK` | ECDH P-256 | Un uso | DH2 / DH3; se borra al derivar `SK` |

Las claves privadas nunca salen del cliente. En el registro se publican `identity_sign_pub`, `identity_dh_pub` e `identity_dh_sig = Sign(IK_sign, identity_dh_pub)`. Después del login se sube la SPK con `signature = Sign(IK_sign, signed_prekey_pub)`. El cliente guarda la privada de cada SPK con el `id` que devuelve el servidor, y conserva las SPK vencidas mientras puedan llegar mensajes diferidos que las usen.

## 3. Establecimiento de sesión (X3DH simplificado)

Cada sentido de la conversación tiene su propia sesión: A→B y B→A son independientes, cada una con su `chat_session_id` (UUID v4 que genera el emisor). Así no hay conflicto si ambos inician al mismo tiempo, y cada cadena tiene un solo dueño.

### Emisor A

1. `GET /keys/{B}/bundle`.
2. Verificar `identity_dh_sig` sobre `identity_dh_pub` y `signature` sobre `signed_prekey_pub`, ambas con `identity_sign_pub`. Si alguna falla, **se aborta** y se muestra la alerta "claves de B no auténticas" (ataque A1).
3. Comparar `identity_sign_pub` con la guardada para B (TOFU). Si es distinta, se marca a B como **no verificado**, se recalcula el safety number y se muestra la alerta de cambio de identidad antes de enviar (ataque A2).
4. Generar `EK_A` y calcular:
   ```
   DH1 = ECDH(IK_dh_A, SPK_B)
   DH2 = ECDH(EK_A,    IK_dh_B)
   DH3 = ECDH(EK_A,    SPK_B)
   SK  = HKDF(ikm = DH1 || DH2 || DH3, salt = 0^32, info = "Ephemeral-E2EE-X3DH", L = 32)
   ```
5. Borrar `EK_A` (privada) y los DH. `CK_0 = SK`.

### Receptor B (al recibir `msg_num = 0` con `ephemeral_pub`)

1. Obtener el bundle de A y verificar `identity_dh_sig` igual que en el paso 2 del emisor (también aplica el paso 3 del TOFU).
2. Buscar la privada de la SPK con `signed_prekey_id`. Si no existe, el mensaje se rechaza.
3. Calcular `DH1 = ECDH(SPK_B, IK_dh_A)`, `DH2 = ECDH(IK_dh_B, EK_A)` y `DH3 = ECDH(SPK_B, EK_A)`, y luego `SK` con la misma HKDF. `CK_0 = SK`.

## 4. Ratchet simétrico

Para el mensaje número `n` de una sesión:

```
MK_n      = HMAC(key = CK_n, data = 0x01)
CK_{n+1}  = HMAC(key = CK_n, data = 0x02)
K_n || IV_n = HKDF(ikm = MK_n, salt = 0^32, info = "Ephemeral-E2EE-MsgKeys", L = 44)
             K_n  = bytes[0..32)   clave AES-256
             IV_n = bytes[32..44)  IV de 96 bits
```

- Después de calcular `CK_{n+1}` se borra `CK_n`. Después de cifrar o descifrar se borran `MK_n`, `K_n` e `IV_n`.
- HMAC es de un solo sentido: con `CK_{n+1}` o `MK_n` no se pueden calcular claves anteriores (forward secrecy, ataque A6).
- Como cada mensaje usa una clave distinta, el par (clave, IV) nunca se repite, y el IV no se envía.

## 5. Cifrado del mensaje

```
plaintext  = UTF-8( JSON { "body": <texto>, "sent_at": <ISO-8601 UTC> } )
AAD        = UTF-8( "{sender_id}:{recipient_id}:{protocol_version}:{msg_num}:{chat_session_id}" )
ciphertext = base64url( AES-256-GCM(K_n, IV_n, plaintext, AAD) )   -- ct || tag(16 B)
```

Campos de `POST /messages`:

| Campo | Valor |
|---|---|
| `recipient_id`, `chat_session_id`, `msg_num`, `ciphertext` | Los del mensaje |
| `ephemeral_pub` | `EK_A` pública, **en todos los mensajes de la sesión** |
| `signed_prekey_id` | id de la SPK de B usada, **en todos los mensajes de la sesión** |
| `protocol_version` | `1` |

La cabecera X3DH (`ephemeral_pub`, `signed_prekey_id`) se repite en cada mensaje. Si viajara solo en el primero y ese mensaje se perdiera o fuera alterado, el receptor nunca podría crear la sesión y rechazaría todos los siguientes. Repetirla cuesta unos 100 bytes por mensaje y no debilita el protocolo: la cabecera solo contiene claves públicas, y el replay y la integridad los siguen controlando la cadena y la etiqueta GCM.

## 6. Recepción

1. Deduplicar por `message.id`, porque el mismo mensaje puede llegar por el WebSocket y por `GET /messages/pending`.
2. Si la sesión no existe y el mensaje trae cabecera X3DH, crearla (sección 3) y avanzar la cadena hasta `msg_num`, guardando las claves intermedias. Si no existe y no trae cabecera, rechazar el mensaje. La sesión solo se guarda si el mensaje se descifra correctamente.
3. **Anti-replay:** si `msg_num` ya fue procesado (es ≤ al último recibido y no está entre las claves saltadas), se descarta (ataque A4).
4. Si `msg_num` es mayor que el siguiente esperado, se avanza la cadena y se guardan las `MK` intermedias (máximo 50 por sesión). Si el salto es mayor, se rechaza.
5. Descifrar. Si falla la etiqueta GCM (ataque A3), se descarta el mensaje y **no** se avanza el estado de la cadena.
6. Si todo sale bien: guardar en el historial local, borrar la `MK` y hacer `POST /messages/{id}/ack`.

Los mensajes rechazados también se confirman con ack, para que el servidor no los reenvíe, y quedan registrados en el historial como "mensaje rechazado" con el motivo.

## 7. Safety number

```
K1, K2 = sort_lexicográfico( identity_sign_pub_A, identity_sign_pub_B )   -- raw, 65 B cada una
H_0    = SHA-512( 0x00 || K1 || K2 )
H_i    = SHA-512( H_{i-1} || K1 || K2 )        para i = 1 .. 5199
D      = primeros 60 bytes de H_5199
grupo_j = int_big_endian( D[5j .. 5j+5) ) mod 100000,  j = 0..11, con 5 dígitos
```

Resultado: 12 grupos de 5 dígitos (60 dígitos), iguales en ambos clientes. El QR codifica la cadena `ephemeral-sn:v1:<60 dígitos>`. Las 5200 iteraciones encarecen la búsqueda de una clave falsa cuyo número se parezca al real.

Estados del contacto: `no verificado` (TOFU, primera vez), `verificado` (el usuario confirmó el número en persona o con el QR) y `clave cambiada` (alerta; vuelve a `no verificado` hasta que se compare de nuevo).

## 8. Almacenamiento local

- Todo lo que se guarda en el dispositivo (privadas, cadenas, contactos e historial) va cifrado con AES-256-GCM usando `K_local = PBKDF2-SHA256(password, salt_local, 600000 iteraciones, 32 B)`. `salt_local` es aleatoria (16 B), se genera en el registro y se guarda en claro.
- Cada registro usa un IV aleatorio de 96 bits. Como el número de registros por clave es bajo, el riesgo de colisión es despreciable.
- `K_local` existe solo en memoria mientras dura la sesión y se descarta al cerrarla.
- Web: IndexedDB (sembast_web). Android: archivo de sembast en el directorio privado de la app.
- Limitación declarada: con malware en el dispositivo se puede capturar la contraseña o `K_local` (fuera de alcance según el modelo de amenazas).

## 9. Parámetros

| Parámetro | Valor |
|---|---|
| Curva | P-256 |
| AEAD | AES-256-GCM, IV de 96 bits derivado, tag de 128 bits |
| KDF | HKDF-SHA256 |
| Ratchet | HMAC-SHA256, constantes 0x01 / 0x02 |
| Máx. claves saltadas | 50 por sesión |
| Vigencia de la SPK | 7 días |
| Safety number | SHA-512 iterado 5200 veces, 60 dígitos |
| Almacén local | PBKDF2-SHA256, 600 000 iteraciones, salt de 16 B |
| `protocol_version` | 1 |
