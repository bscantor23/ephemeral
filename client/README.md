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

## Android

Requisitos: Android SDK y un JDK 11 (el Gradle 7.6 del proyecto no funciona con Java 25):

```bash
flutter config --jdk-dir=/usr/lib/jvm/java-11-openjdk-amd64
```

Compilar e instalar en el emulador (10.0.2.2 es el localhost del equipo visto desde el emulador):

```bash
flutter build apk --release --dart-define=API_BASE=http://10.0.2.2:8000 --dart-define=WS_URL=ws://10.0.2.2:8000/ws
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

En Android la criptografía usa BoringSSL (compilado con el NDK al construir el APK) y el almacén local queda en el directorio privado de la app, cifrado con la clave derivada de la contraseña. `allowBackup` está desactivado para que ese almacén no salga del dispositivo en las copias de seguridad. Solo se permite HTTP sin TLS hacia el servidor de desarrollo (`res/xml/network_security_config.xml`).

`package:webcrypto` está fijado en 0.5.8: la 0.6.x exige un Gradle/AGP más nuevo que el que genera Flutter 3.24.
