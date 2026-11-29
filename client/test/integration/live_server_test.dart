// Prueba contra el servidor real (API + PostgreSQL). No corre en el CI.
//
// Uso (con la API levantada en LIVE_API):
//   LIVE_API=http://127.0.0.1:8000 LIVE_RUN=r1 LIVE_DIR=/tmp/ephemeral-live LIVE_PHASE=normal \
//     flutter test test/integration/live_server_test.dart
//
// Fases:
//   normal         registro, chat en tiempo real, entrega diferida, safety number
//   swap_spk       API con MALICIOUS_MODE=swap_spk (víctima bob_<run>, atacante mallory_<run>)
//   swap_identity  API con MALICIOUS_MODE=swap_identity (mismos usuarios)
//   a3_send        dave envía a erin (desconectada); luego se altera el ciphertext en la BD
//   a3_receive     erin recibe: el mensaje alterado se rechaza y el siguiente sí llega
//   a4_receive     tras reinsertar en la BD un mensaje ya entregado, erin detecta el replay
@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:ephemeral_client/core/crypto/errors.dart';
import 'package:ephemeral_client/core/net/api_client.dart';
import 'package:ephemeral_client/core/net/ws_client.dart';
import 'package:ephemeral_client/services/account_service.dart';
import 'package:ephemeral_client/services/messaging_service.dart';
import 'package:ephemeral_client/services/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';

const _password = 'Password123!';

final _env = Platform.environment;
final _api = _env['LIVE_API'];
final _run = _env['LIVE_RUN'] ?? 'r1';
final _dir = _env['LIVE_DIR'] ?? '${Directory.systemTemp.path}/ephemeral-live';
final _phase = _env['LIVE_PHASE'] ?? 'normal';

class _Device {
  _Device(this.account, this.messaging);
  final AccountService account;
  final MessagingService messaging;

  String get id => account.profile.id;

  static _Device create(String name) {
    final api = Uri.parse(_api!);
    final account = AccountService(
      api: ApiClient(api),
      dbFactory: createDatabaseFactoryIo(rootPath: '$_dir/$name'),
      pbkdf2Iterations: 1000,
    );
    final ws = WsClient(api.replace(scheme: api.scheme == 'https' ? 'wss' : 'ws', path: '/ws'));
    return _Device(account, MessagingService(account: account, ws: ws));
  }

  static Future<_Device> registerOrLogin(String username) async {
    final d = create(username);
    try {
      await d.account.login(username: username, password: _password);
    } catch (_) {
      await d.account.register(username: username, displayName: username.split('_').first, password: _password);
    }
    return d;
  }

  Future<void> close() async {
    await messaging.stop();
    await account.logout();
  }
}

Future<void> _waitFor(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condición no cumplida');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  if (_api == null) {
    test('servidor real', () {}, skip: 'Definir LIVE_API para correr contra el servidor real');
    return;
  }

  final alice = 'alice_$_run';
  final bob = 'bob_$_run';
  final mallory = 'mallory_$_run';

  if (_phase == 'normal') {
    test('registro, chat en tiempo real, entrega diferida y safety number', () async {
      final a = await _Device.registerOrLogin(alice);
      final b = await _Device.registerOrLogin(bob);
      final m = await _Device.registerOrLogin(mallory);
      await m.close();

      // Bob conectado por WebSocket.
      await b.messaging.start();
      await _waitFor(() => b.messaging.ws.status == WsStatus.connected);
      await a.messaging.load();

      final found = await a.messaging.searchDirectory(bob);
      expect(found.map((u) => u['username']), contains(bob));
      await a.messaging.addContact(found.firstWhere((u) => u['username'] == bob));

      await a.messaging.send(b.id, 'Hola Bob, mensaje en tiempo real');
      await _waitFor(() => b.messaging.messagesWith(a.id).isNotEmpty);
      expect(b.messaging.messagesWith(a.id).single.body, 'Hola Bob, mensaje en tiempo real');
      expect(b.messaging.messagesWith(a.id).single.status, MessageStatus.received);

      // Bob responde por su propia sesión; Alice lo recibe por pendientes.
      await b.messaging.send(a.id, 'Hola Alice');
      await a.messaging.syncPending();
      expect(a.messaging.messagesWith(b.id).last.body, 'Hola Alice');

      // Entrega diferida: Bob se desconecta, Alice escribe, Bob vuelve.
      final bobId = b.id;
      await b.close();
      await a.messaging.send(bobId, 'Mensaje mientras estabas desconectado');
      final b2 = _Device.create(bob);
      await b2.account.login(username: bob, password: _password);
      await b2.messaging.load();
      await b2.messaging.syncPending();
      expect(b2.messaging.messagesWith(a.id).map((m) => m.body),
          containsAll(['Hola Bob, mensaje en tiempo real', 'Mensaje mientras estabas desconectado']));

      // Nada quedó pendiente en el servidor.
      expect(await b2.account.api.pendingMessages(), isEmpty);

      // Los dos ven el mismo número de seguridad.
      expect(await a.messaging.safetyNumberWith(b2.id), await b2.messaging.safetyNumberWith(a.id));

      await b2.close();
      await a.close();
    });
  }

  if (_phase == 'swap_spk') {
    test('A1: el servidor entrega la prekey de Mallory en el bundle de Bob', () async {
      final carol = await _Device.registerOrLogin('carol_$_run');
      await carol.messaging.load();
      final bobProfile = (await carol.messaging.searchDirectory(bob)).firstWhere((u) => u['username'] == bob);
      await expectLater(carol.messaging.addContact(bobProfile), throwsA(isA<InvalidSignatureException>()));
      expect(carol.messaging.contact(bobProfile['id'] as String), isNull);
      await carol.close();
    });
  }

  if (_phase == 'swap_identity') {
    test('A2: el servidor entrega la identidad de Mallory como si fuera Bob', () async {
      final a = await _Device.registerOrLogin(alice);
      await a.messaging.load();
      final bobProfile = (await a.messaging.searchDirectory(bob)).firstWhere((u) => u['username'] == bob);
      final bobId = bobProfile['id'] as String;
      final before = await a.messaging.safetyNumberWith(bobId);

      // Lo mismo que hace la pantalla de chat al abrirse.
      await a.messaging.addContact(bobProfile);
      final c = a.messaging.contact(bobId)!;
      expect(c.status, TrustStatus.changed);
      expect(await a.messaging.safetyNumberWith(bobId), isNot(before));
      await expectLater(a.messaging.send(bobId, 'no debería salir'), throwsA(isA<IdentityChangedException>()));
      await a.close();
    });
  }

  final dave = 'dave_$_run';
  final erin = 'erin_$_run';

  if (_phase == 'a3_send') {
    test('A3 (preparación): dave envía un mensaje a erin desconectada', () async {
      final e = await _Device.registerOrLogin(erin);
      final erinId = e.id;
      await e.close();
      final d = await _Device.registerOrLogin(dave);
      await d.messaging.load();
      await d.messaging.addContact(await d.account.api.getUser(erinId));
      await d.messaging.send(erinId, 'Transferir 50 a Erin');
      await d.close();
    });
  }

  if (_phase == 'a3_receive') {
    test('A3: el mensaje alterado en la base de datos se rechaza', () async {
      final e = await _Device.registerOrLogin(erin);
      await e.messaging.load();
      await e.messaging.syncPending();
      final daveId = e.messaging.conversationPeers.single;
      final first = e.messaging.messagesWith(daveId).single;
      expect(first.status, MessageStatus.rejected);
      expect(first.reason, contains('alterado'));
      final erinId = e.id;
      await e.close();

      // El rechazo no consumió la cadena: el siguiente mensaje de dave llega bien.
      final d = await _Device.registerOrLogin(dave);
      await d.messaging.load();
      await d.messaging.send(erinId, 'Mensaje legítimo después del ataque');
      await d.close();

      final e2 = await _Device.registerOrLogin(erin);
      await e2.messaging.load();
      await e2.messaging.syncPending();
      final last = e2.messaging.messagesWith(daveId).last;
      expect(last.status, MessageStatus.received);
      expect(last.body, 'Mensaje legítimo después del ataque');
      await e2.close();
    });
  }

  if (_phase == 'a4_receive') {
    test('A4: un mensaje ya entregado y reinsertado se detecta como replay', () async {
      final e = await _Device.registerOrLogin(erin);
      await e.messaging.load();
      final before = e.messaging.messagesWith(e.messaging.conversationPeers.single).length;
      await e.messaging.syncPending();
      final conv = e.messaging.messagesWith(e.messaging.conversationPeers.single);
      expect(conv.length, before + 1);
      expect(conv.last.status, MessageStatus.rejected);
      expect(conv.last.reason, contains('replay'));
      await e.close();
    });
  }
}
