# Cliente Ephemeral (Flutter)

Cliente web y Android de UD-Chat E2EE. Toda la criptografía de contenido se hace aquí; el protocolo está en [`docs/PROTOCOL.md`](../docs/PROTOCOL.md).

## Estructura

- `lib/core/crypto/`: claves de identidad, signed prekey, X3DH, ratchet HMAC, AES-256-GCM y safety number (`package:webcrypto`: Web Crypto en el navegador, BoringSSL en Android).
- `lib/core/storage/`: almacenamiento local cifrado.
- `lib/core/net/`: clientes HTTP y WebSocket.
- `lib/features/`: pantallas.

## Pruebas

```bash
# En el navegador (Web Crypto real), no requiere configuración adicional
flutter test --platform chrome test/crypto/protocol_test.dart

# En la VM, incluida la interoperabilidad con la implementación de referencia en Python
(cd ../server && uv run python scripts/generate_test_vectors.py)
flutter pub run webcrypto:setup      # compila BoringSSL una sola vez (requiere cmake y un compilador C)
flutter test
```

## Ejecución

```bash
flutter run -d chrome --dart-define=API_BASE=http://localhost:8000 --dart-define=WS_URL=ws://localhost:8000/ws
```

Con `docker compose up` el cliente queda en `http://localhost:3000` y usa `/api` y `/ws` a través de Nginx.
