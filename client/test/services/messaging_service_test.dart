import 'package:ephemeral_client/core/crypto/encoding.dart';
import 'package:ephemeral_client/core/crypto/errors.dart';
import 'package:ephemeral_client/core/crypto/identity_keys.dart';
import 'package:ephemeral_client/core/net/api_client.dart';
import 'package:ephemeral_client/core/net/ws_client.dart';
import 'package:ephemeral_client/services/account_service.dart';
import 'package:ephemeral_client/services/messaging_service.dart';
import 'package:ephemeral_client/services/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

import '../support/fake_server.dart';

/// Un usuario con su propio "dispositivo" (almacén en memoria).
class _Device {
  _Device(this.account, this.messaging);
  final AccountService account;
  final MessagingService messaging;

  String get id => account.profile.id;

  static Future<_Device> register(FakeServer server, String username) async {
    final account = AccountService(
      api: ApiClient(Uri.parse('http://test/api'), httpClient: server.client),
      dbFactory: newDatabaseFactoryMemory(),
      pbkdf2Iterations: 1000,
    );
    await account.register(username: username, displayName: username.toUpperCase(), password: 'Password123!');
    final messaging = MessagingService(account: account, ws: WsClient(Uri.parse('ws://test/ws')));
    await messaging.load();
    return _Device(account, messaging);
  }

  Future<Contact> addContact(_Device other) async =>
      messaging.addContact(await account.api.getUser(other.id));
}

void main() {
  late FakeServer server;
  late _Device alice;
  late _Device bob;

  setUp(() async {
    server = FakeServer();
    alice = await _Device.register(server, 'alice');
    bob = await _Device.register(server, 'bob');
  });

  test('entrega diferida: Bob recibe al sincronizar y el servidor solo ve texto cifrado', () async {
    await alice.addContact(bob);
    await alice.messaging.send(bob.id, 'hola Bob');
    await alice.messaging.send(bob.id, 'segundo');

    // A5: lo que guarda el servidor no contiene el texto.
    for (final m in server.messages) {
      expect(m.toString(), isNot(contains('hola Bob')));
    }
    expect(server.messages.first['ephemeral_pub'], isNotNull);
    expect(server.messages.last['ephemeral_pub'], server.messages.first['ephemeral_pub']);

    await bob.messaging.syncPending();
    final received = bob.messaging.messagesWith(alice.id);
    expect(received.map((m) => m.body), ['hola Bob', 'segundo']);
    expect(received.every((m) => m.status == MessageStatus.received), isTrue);
    // Bob ahora tiene a Alice como contacto no verificado.
    expect(bob.messaging.contact(alice.id)!.status, TrustStatus.unverified);
    // Todos quedaron confirmados.
    expect(server.messages.every((m) => m['delivered_at'] != null), isTrue);
  });

  test('Bob responde por su propia sesión y Alice descifra', () async {
    await alice.addContact(bob);
    await alice.messaging.send(bob.id, 'hola');
    await bob.messaging.syncPending();
    await bob.messaging.send(alice.id, 'hola Alice');
    await alice.messaging.syncPending();
    final conv = alice.messaging.messagesWith(bob.id);
    expect(conv.map((m) => m.body), ['hola', 'hola Alice']);
    expect(conv.last.direction, MessageDirection.incoming);
  });

  test('un mensaje que llega por WS y por pendientes se procesa una vez', () async {
    await alice.addContact(bob);
    await alice.messaging.send(bob.id, 'una vez');
    final copy = Map<String, dynamic>.from(server.messages.single);
    await bob.messaging.handleIncoming(copy); // "WebSocket"
    await bob.messaging.handleIncoming(copy); // "pendientes"
    expect(bob.messaging.messagesWith(alice.id), hasLength(1));
  });

  test('el historial y las sesiones sobreviven a cerrar sesión', () async {
    await alice.addContact(bob);
    await alice.messaging.send(bob.id, 'antes');
    await bob.messaging.syncPending();
    await bob.account.logout();
    await bob.account.login(username: 'bob', password: 'Password123!');
    await bob.messaging.load();
    expect(bob.messaging.messagesWith(alice.id).single.body, 'antes');

    await alice.messaging.send(bob.id, 'después');
    await bob.messaging.syncPending();
    expect(bob.messaging.messagesWith(alice.id).map((m) => m.body), ['antes', 'después']);
  });

  group('Ataques', () {
    test('A1: el servidor cambia la signed prekey de Bob -> Alice no envía', () async {
      final mallory = await IdentityKeys.generate();
      final fakeSpk = await SignedPrekey.generate(mallory);
      server.bundleTamper[bob.id] = (b) => {...b, ...fakeSpk.toUploadFields()};
      await expectLater(alice.addContact(bob), throwsA(isA<InvalidSignatureException>()));
      expect(alice.messaging.contact(bob.id), isNull);
    });

    test('A2: el servidor cambia la identidad de Bob -> alerta y envío bloqueado', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'primero');

      // Mallory publica un bundle válido pero con sus propias claves.
      final mallory = await IdentityKeys.generate();
      final malSpk = await SignedPrekey.generate(mallory);
      server.bundleTamper[bob.id] = (b) => {...b, ...mallory.toRegisterFields(), ...malSpk.toUploadFields()};

      await alice.addContact(bob); // al refrescar el contacto se detecta el cambio
      final c = alice.messaging.contact(bob.id)!;
      expect(c.status, TrustStatus.changed);
      expect(c.previousSignPub, isNotNull);
      expect(c.identitySignPub, b64urlEncode(mallory.signPublicRaw));
      await expectLater(alice.messaging.send(bob.id, 'secreto'), throwsA(isA<IdentityChangedException>()));
      expect(server.messages, hasLength(1));
    });

    test('A3: el servidor altera un byte del texto cifrado -> mensaje rechazado', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'transferir 50');
      final m = server.messages.single;
      final raw = b64urlDecode(m['ciphertext'] as String);
      raw[5] ^= 0xff;
      m['ciphertext'] = b64urlEncode(raw);

      await bob.messaging.syncPending();
      final r = bob.messaging.messagesWith(alice.id).single;
      expect(r.status, MessageStatus.rejected);
      expect(r.reason, contains('alterado'));
      expect(r.body, isEmpty);
    });

    test('A4: el servidor reinyecta un mensaje con otro id -> replay detectado', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'transferir 50');
      await bob.messaging.syncPending();

      server.messages.add({...server.messages.single, 'id': 'replay-1', 'delivered_at': null});
      await bob.messaging.syncPending();
      final conv = bob.messaging.messagesWith(alice.id);
      expect(conv.where((m) => m.status == MessageStatus.received), hasLength(1));
      expect(conv.last.status, MessageStatus.rejected);
      expect(conv.last.reason, contains('replay'));
    });

    test('si el primer mensaje se pierde, el siguiente crea la sesión', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'a');
      await alice.messaging.send(bob.id, 'b');
      server.messages.removeAt(0); // el primer mensaje se pierde
      await bob.messaging.syncPending();
      final conv = bob.messaging.messagesWith(alice.id);
      expect(conv.single.body, 'b');
      expect(conv.single.status, MessageStatus.received);
    });

    test('si el servidor altera el primer mensaje, se rechaza y la conversación sigue', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'transferir 50');
      final m = server.messages.single;
      final raw = b64urlDecode(m['ciphertext'] as String);
      raw[3] ^= 0x01;
      m['ciphertext'] = b64urlEncode(raw);
      await bob.messaging.syncPending();
      await alice.messaging.send(bob.id, 'mensaje legítimo');
      await bob.messaging.syncPending();
      final conv = bob.messaging.messagesWith(alice.id);
      expect(conv.map((m) => m.status), [MessageStatus.rejected, MessageStatus.received]);
      expect(conv.last.body, 'mensaje legítimo');
    });

    test('un mensaje sin cabecera X3DH de una sesión desconocida se rechaza', () async {
      await alice.addContact(bob);
      await alice.messaging.send(bob.id, 'a');
      server.messages.single
        ..['ephemeral_pub'] = null
        ..['signed_prekey_id'] = null;
      await bob.messaging.syncPending();
      final r = bob.messaging.messagesWith(alice.id).single;
      expect(r.status, MessageStatus.rejected);
      expect(r.reason, contains('no existe la sesión'));
    });
  });

  test('mensajes no leídos: se cuentan al llegar y se reinician al abrir el chat', () async {
    await alice.addContact(bob);
    await alice.messaging.send(bob.id, 'uno');
    await alice.messaging.send(bob.id, 'dos');
    await bob.messaging.syncPending();
    expect(bob.messaging.unreadCount(alice.id), 2);

    await bob.messaging.markRead(alice.id);
    expect(bob.messaging.unreadCount(alice.id), 0);

    // Se conserva al volver a cargar el almacén.
    await alice.messaging.send(bob.id, 'tres');
    await bob.messaging.syncPending();
    await bob.messaging.load();
    expect(bob.messaging.unreadCount(alice.id), 1);
    // Los mensajes propios no cuentan como no leídos.
    expect(alice.messaging.unreadCount(bob.id), 0);
  });
}
