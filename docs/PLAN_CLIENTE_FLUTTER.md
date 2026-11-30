# Plan del cliente Flutter

Fechas: repositorio e informe (E3, E4) el 30 de noviembre a las 23:59; sustentación (E7) el 1 de diciembre. Confirmar con el docente la fecha de E5 y E6, que en el enunciado aparece como "30 de diciembre".

## 1. Estado actual

| Componente | Estado |
|---|---|
| Servidor (FastAPI) | Terminado: auth, keys, users, messages, WebSocket, purga, pruebas y CI con cobertura |
| Docker Compose + Nginx | db, api y client funcionando; Nginx hace proxy de `/api/` y `/ws`. Falta TLS |
| Ataques A1-A6 | Hay scripts, pero simulan el protocolo en Python y no atacan al cliente real. A1 y A2 deben verse en la interfaz |
| Cliente Flutter | Solo la plantilla inicial. Falta todo: criptografía, red, almacenamiento, pantallas y la carpeta `android/` |
| Protocolo | Especificado en `docs/PROTOCOL.md`. Falta `docs/test-vectors.json` |

## 2. Pendientes

### Cliente
1. Plataformas web y Android, dependencias y estructura de carpetas.
2. Módulo `core/crypto`: claves de identidad, SPK, firmas, X3DH, ratchet, AES-GCM y safety number.
3. Almacenamiento local cifrado: claves privadas, cadenas, contactos e historial.
4. Cliente HTTP con token y manejo de 401, 404, 409, 422 y 429.
5. WebSocket con reconexión y ping, y sincronización de pendientes al conectar.
6. Pantallas: login, registro, contactos, chat, verificación (safety number y QR) y ajustes.
7. Estado verificado / no verificado y alerta de cambio de clave.
8. Mensajes de error visibles para firma inválida (A1), mensaje alterado (A3) y replay (A4).
9. Pruebas con `flutter test` y job de Flutter en el CI.

### Servidor e infraestructura
1. `MALICIOUS_MODE=swap_spk|swap_identity` en `GET /keys/{id}/bundle`, para mostrar A1 y A2 en la interfaz.
2. Alinear `crypto_fixtures.py` y los ataques A3, A4 y A6 con `docs/PROTOCOL.md` (ratchet, AAD y safety number), y generar `docs/test-vectors.json`.
3. Completar `attacks/README.md` con A3-A6.
4. TLS local en Nginx con un certificado generado al arrancar (sin versionarlo).
5. README con la ejecución completa del cliente y el guion de la demo con dos navegadores.

### Entregables
- Informe final (E4), evidencias de los ataques (E5) y video (E6).
- Probar `docker compose up --build` desde un clon limpio.

## 3. Estructura del cliente

```
lib/
  main.dart
  config/env.dart            API_BASE y WS_URL (--dart-define)
  core/
    crypto/                  encoding, identity_keys, signed_prekey, x3dh, ratchet,
                             aead, safety_number, errors
    storage/                 key_store, session_store, contact_store, message_store
    net/                     api_client, ws_client
  services/
    messaging_service.dart   une crypto, storage y net
  features/
    auth/  contacts/  chat/  verify/  settings/
test/
  crypto/                    pruebas del protocolo y de los ataques
```

## 4. Fases

| Fase | Contenido | Responsable | Criterio de terminado |
|---|---|---|---|
| F0 | Proyecto Flutter, dependencias, estructura, protocolo | Grande | `flutter run -d chrome` muestra la app |
| F1 | Núcleo criptográfico y pruebas | Grande | `flutter test` en verde; interoperabilidad con Python |
| F1b | Pantallas con datos de prueba | Ravelo | Navegación completa sin backend |
| F2 | HTTP, WebSocket, almacenamiento; registro, login y subida de SPK | Grande | Registro real contra el servidor |
| F3 | Envío, recepción, pendientes, ack e historial | Grande | Dos navegadores conversan y la BD solo tiene texto cifrado |
| F4 | Safety number, QR, TOFU y alertas | Ravelo y Grande | A1 y A2 visibles con `MALICIOUS_MODE` |
| F5 | CI, Docker, README, rotación de SPK | Grande y Cantor | Funciona desde un clon limpio |
| F6 | Capturas de los ataques, informe y video | Todos | Material de E4, E5 y E6 |

**Mínimo para la demo:** registro y login, X3DH con verificación de firmas, ratchet con AES-GCM, chat entre dos navegadores con mensajes diferidos, safety number y alerta de cambio de identidad.
**Se puede dejar para después:** lectura del QR con la cámara, build de Android, mensajes fuera de orden y TLS.

## 5. Riesgos

| Riesgo | Mitigación |
|---|---|
| Poco tiempo | Hacer primero el mínimo de la demo; avanzar UI y criptografía en paralelo |
| Firefox no exporta PKCS8 de claves EC | Exportar las privadas en JWK y probar en Chrome y Firefox |
| `webcrypto` en Android necesita NDK y CMake | La demo principal es web; Android es opcional |
| Claves guardadas en el navegador | Almacén cifrado con PBKDF2 + AES-GCM; se declara como limitación |
| El WebSocket no marca los mensajes como entregados | El cliente siempre hace ack y deduplica por `id` |
| El token expira a los 60 minutos | Ante un 401, volver al login sin borrar el almacén local |
