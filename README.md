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
