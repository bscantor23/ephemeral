# Scripts de Ataque y Evidencias Red Team (E5) — UD-Chat E2EE

Este directorio contiene las pruebas de concepto reproducibles de los ataques definidos en la sección **5.5 del enunciado** y el documento **E1**:

| ID | Ataque Demostrado | Mecanismo de Defensa que lo Detiene | Script | Demo en la interfaz |
|:---|:---|:---|:---|:---|
| **A1** | El servidor sustituye la *signed prekey* de Bob (MITM) | Verificación de firma ECDSA P-256 en el cliente | `attack_a1_swap_spk.py` | `MALICIOUS_MODE=swap_spk` |
| **A2** | El servidor sustituye la clave de identidad de Bob | TOFU, cambio del *safety number* y alerta visible | `attack_a2_swap_identity.py` | `MALICIOUS_MODE=swap_identity` |
| **A3** | Se altera un byte del texto cifrado | Etiqueta AES-256-GCM sobre texto cifrado y datos asociados | `attack_a3_tamper.py` | Mensaje rechazado en el chat |
| **A4** | Se reenvía un mensaje antiguo (replay) | `msg_num` autenticado en los datos asociados y registro de recibidos | `attack_a4_replay.py` | Mensaje rechazado en el chat |
| **A5** | Se vuelca la base de datos del servidor | Solo hay textos cifrados, claves públicas, hashes Argon2id y hashes de token | `attack_a5_db_dump.py` | `pg_dump` de la base |
| **A6** | Se filtra la clave del mensaje actual | Ratchet HMAC de un solo sentido y borrado de claves usadas | `attack_a6_forward_secrecy.py` | — |

---

## Cómo ejecutar los scripts

Desde `server/` (los scripts usan `cryptography`, que está en las dependencias de desarrollo):

```bash
cd server
uv run python ../attacks/attack_a1_swap_spk.py
uv run python ../attacks/attack_a2_swap_identity.py
uv run python ../attacks/attack_a3_tamper.py
uv run python ../attacks/attack_a4_replay.py
uv run python ../attacks/attack_a5_db_dump.py
uv run python ../attacks/attack_a6_forward_secrecy.py
```

El CI ejecuta los seis en cada PR.

---

## Demo en la interfaz: servidor malicioso (A1 y A2)

El servidor tiene un modo que simula a un operador malicioso. Cuando alguien pide el bundle de la **víctima**, el servidor entrega las claves públicas de una cuenta **atacante**:

| Modo | Qué hace el servidor | Qué ve el usuario |
|:---|:---|:---|
| `swap_spk` | Reemplaza la *signed prekey* de la víctima por la del atacante | "Claves no auténticas": la firma no corresponde a la identidad de la víctima y no se inicia la conversación |
| `swap_identity` | Reemplaza la identidad completa (firmas válidas, pero del atacante) | Banner rojo "La clave de identidad cambió", envío bloqueado y número de seguridad distinto |

El atacante es una cuenta normal registrada desde la app, así que el servidor solo usa claves públicas: no hay claves privadas en el código ni en el repositorio. El modo nunca se activa con `APP_ENV=production`. Cada sustitución deja en el log de la API una línea `[MALICIOUS_MODE=...]`, que sirve como evidencia.

### Guion

1. Levantar el sistema normalmente y abrir `http://localhost:3000` en tres ventanas (por ejemplo: normal, incógnito y otro navegador).
2. Registrar `alice`, `bob` y `mallory`.
3. Alice inicia un chat con Bob y envía un mensaje (Alice guarda la identidad real de Bob).
4. Reiniciar la API en modo malicioso:

   ```bash
   # A1
   MALICIOUS_MODE=swap_spk MALICIOUS_TARGET_USERNAME=bob MALICIOUS_ATTACKER_USERNAME=mallory \
     docker compose up -d api

   # A2
   MALICIOUS_MODE=swap_identity MALICIOUS_TARGET_USERNAME=bob MALICIOUS_ATTACKER_USERNAME=mallory \
     docker compose up -d api
   ```

5. Alice vuelve a abrir el chat con Bob (el cliente vuelve a verificar sus claves al abrirlo):
   - **A1**: aparece el error de firma inválida.
   - **A2**: aparece el banner de clave cambiada, el envío queda bloqueado y el número de seguridad ya no coincide con el que muestra Bob.

   Para A1 también se puede iniciar un chat nuevo con Bob desde una cuenta que aún no lo tenga: el directorio muestra "Claves no auténticas".
6. Ver la evidencia en el log: `docker compose logs api | grep MALICIOUS_MODE`.
7. Volver al modo normal: `docker compose up -d api`.
