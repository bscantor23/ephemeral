# Ephemeral — Mensajería segura extremo a extremo (UD-Chat E2EE)

Proyecto de **Criptografía Aplicada** · Ingeniería en Telemática · Universidad Distrital Francisco José de Caldas.

Sistema de mensajería segura extremo a extremo: el servidor actúa únicamente como directorio de claves públicas y buzón de retransmisión cifrada; toda la criptografía de contenido ocurre en los clientes.

## Estructura del monorepo

```text
ephemeral/
├── server/   # Backend (Arquitectura Hexagonal: Python 3.12 + FastAPI + PostgreSQL 16 + uv)
├── client/   # Cliente Flutter 3 (Web + Android): toda la criptografía de contenido
├── attacks/  # Scripts de los ataques A1-A6 y guion de la demo con servidor malicioso
├── infra/    # Configuración de Nginx (sirve el cliente y hace proxy de /api y /ws)
├── docs/     # Protocolo, contrato de la API y documentos del proyecto
└── docker-compose.yml
```

Documentación principal:

- [`docs/PROTOCOL.md`](docs/PROTOCOL.md): especificación del protocolo v1 (X3DH, ratchet, AEAD, safety number, almacenamiento local).
- [`docs/api.yaml`](docs/api.yaml): contrato OpenAPI del servidor.
- [`attacks/README.md`](attacks/README.md): ataques demostrados y cómo reproducirlos.

## Primitivas criptográficas

| Uso | Primitiva | Dónde |
|:---|:---|:---|
| Firma de claves públicas | ECDSA P-256 + SHA-256 | Cliente |
| Acuerdo de claves (X3DH) | ECDH P-256 + HKDF-SHA256 | Cliente |
| Clave por mensaje | Ratchet HMAC-SHA256 + HKDF | Cliente |
| Cifrado de mensajes | AES-256-GCM con datos asociados | Cliente |
| Safety number | SHA-512 iterado 5200 veces | Cliente |
| Almacén local | PBKDF2-SHA256 (600 000 it.) + AES-256-GCM | Cliente |
| Contraseñas | Argon2id (64 MiB, 3 iteraciones) | Servidor |
| Tokens de sesión | 256 bits aleatorios, se guarda su SHA-256 | Servidor |

El cliente usa `package:webcrypto` (Web Crypto API en el navegador, BoringSSL en Android). Ninguna primitiva está implementada a mano.

## Ejecución con Docker Compose (recomendado)

```bash
cp .env.example .env          # ajustar POSTGRES_PASSWORD
docker compose up --build
```

| Servicio | URL |
|:---|:---|
| Cliente web | http://localhost:3000 |
| API (Swagger) | http://localhost:8000/docs |

El cliente llama a la API a través de Nginx en `/api` y abre el WebSocket en `/ws`.

### Demo con dos usuarios

1. Abrir `http://localhost:3000` en dos ventanas con almacenamiento separado (por ejemplo, una normal y otra en incógnito).
2. Registrar `alice` en una y `bob` en la otra. Las claves se generan en el navegador; el servidor solo recibe las públicas.
3. Alice: **Nuevo chat** → buscar `bob` → enviar un mensaje. Bob lo recibe en tiempo real.
4. Cerrar la ventana de Bob, enviar otro mensaje y volver a entrar como Bob: el mensaje diferido se entrega al iniciar sesión.
5. En el chat, el ícono de QR abre el **número de seguridad**. Ambos deben ver el mismo número; al compararlo se puede marcar el contacto como verificado.
6. Ver que el servidor solo guarda texto cifrado:

   ```bash
   docker compose exec db psql -U ephemeral -d ephemeral -c "SELECT msg_num, left(ciphertext, 40) FROM messages;"
   ```

Las claves privadas solo existen en el navegador donde se creó la cuenta (cifradas con la contraseña). Iniciar sesión desde otro navegador no da acceso a ellas.

### Demo automática en la interfaz

`demo/demo_ui.py` recorre todos los casos desde la UI real con Playwright: abre dos ventanas de Chrome (Alice y Bob, lado a lado) y una franja inferior que narra cada paso y muestra lo que hay en la base de datos.

```bash
docker compose up -d --build
uv run demo/demo_ui.py                  # pensado para grabar: tiempo de lectura en cada paso
uv run demo/demo_ui.py --lectura 1.5    # 50 % más de tiempo para leer
uv run demo/demo_ui.py --paso-a-paso    # al terminar cada caso espera Enter en la terminal
uv run demo/demo_ui.py --rapido         # sin pausas
uv run demo/demo_ui.py --sin-ataques-servidor   # omite A1/A2 (no reinicia la API)
```

Casos: registro, mensaje en tiempo real, número de seguridad y verificación, mensaje diferido, A3 (texto cifrado alterado en la base), A4 (replay de un mensaje capturado), A5 (volcado de la base), A1 y A2 (la API se reinicia con `MALICIOUS_MODE` y al final vuelve a `off`). Después de cada ataque se ejecuta también su script de `attacks/` en la terminal (A6 solo existe ahí) y al final se muestra un resumen de A1-A6. Usa el Chrome instalado en el equipo; antes de empezar borra las cuentas `alice`, `bob` y `mallory`. Si un paso falla, deja capturas en `demo/fallo/`.

### Acceso desde otra red (túnel HTTPS)

Para probar entre equipos que no están en la misma red se puede publicar el cliente con un túnel de Cloudflare, sin abrir puertos en el router:

```bash
docker compose up -d --build
cloudflared tunnel --url http://localhost:3000
```

`cloudflared` imprime una URL `https://<nombre>.trycloudflare.com` que cualquiera puede abrir. Como el cliente usa rutas relativas (`/api` y `/ws`), no hay que cambiar nada: la API y el WebSocket pasan por la misma URL. La URL cambia cada vez que se reinicia el túnel y solo funciona mientras el equipo que lo ejecuta esté encendido.

El cliente web necesita HTTPS fuera de `localhost`: el navegador solo expone la Web Crypto API (`crypto.subtle`) en contextos seguros, así que abrirlo por `http://<ip-de-la-red>:3000` no permite generar claves. El túnel resuelve esto porque termina TLS en Cloudflare. El contenido de los mensajes no depende de ese TLS (va cifrado extremo a extremo), pero los tokens de sesión y los metadatos sí.

Para que el APK de Android use el túnel hay que compilarlo con la URL pública:

```bash
cd client
flutter build apk --release \
  --dart-define=API_BASE=https://<nombre>.trycloudflare.com/api \
  --dart-define=WS_URL=wss://<nombre>.trycloudflare.com/ws
```

Para la demo de los ataques A1 y A2 con el servidor en modo malicioso, ver [`attacks/README.md`](attacks/README.md).

## Desarrollo local

### Servidor (uv)

Requisitos: [uv](https://docs.astral.sh/uv/) y Python 3.12.

```bash
cd server
uv sync --all-groups
uv run pytest                                   # suite completa (las e2e requieren PostgreSQL)
uv run pytest tests/unit tests/integration      # sin base de datos
```

### Cliente (Flutter 3.24)

```bash
cd client
flutter pub get
flutter run -d chrome --dart-define=API_BASE=http://localhost:8000 --dart-define=WS_URL=ws://localhost:8000/ws
```

Pruebas:

```bash
# Vectores generados con la implementación de referencia en Python (no se versionan)
(cd server && uv run python scripts/generate_test_vectors.py)

cd client
flutter pub run webcrypto:setup        # una sola vez: compila BoringSSL para la VM
flutter test                           # VM, incluye interoperabilidad con Python
flutter test --platform chrome         # Web Crypto del navegador
```

## Integración continua

En cada PR hacia `main` el CI ejecuta:

- Gitleaks (sin secretos en el historial).
- Servidor: pruebas con cobertura (mínimo 80 % en el código nuevo) y los scripts de ataque A1-A6.
- Cliente: `flutter analyze`, pruebas en la VM y en Chrome, y build web.
