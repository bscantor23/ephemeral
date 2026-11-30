// En Chrome, las 5200 operaciones SHA-512 iniciadas desde initState quedan en
// la zona simulada de testWidgets y avanzan solo con cada pump. El cálculo en
// el navegador ya se prueba en test/crypto/protocol_test.dart.
@TestOn('vm')
library;

import 'package:ephemeral_client/core/net/api_client.dart';
import 'package:ephemeral_client/core/net/ws_client.dart';
import 'package:ephemeral_client/features/verify/verify_screen.dart';
import 'package:ephemeral_client/services/account_service.dart';
import 'package:ephemeral_client/services/messaging_service.dart';
import 'package:ephemeral_client/services/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';

import '../support/fake_server.dart';

Future<MessagingService> _device(FakeServer server, String name) async {
  final account = AccountService(
    api: ApiClient(Uri.parse('http://test/api'), httpClient: server.client),
    dbFactory: newDatabaseFactoryMemory(),
    pbkdf2Iterations: 1000,
  );
  await account.register(username: name, displayName: name, password: 'Password123!');
  final m = MessagingService(account: account, ws: WsClient(Uri.parse('ws://test/ws')));
  await m.load();
  return m;
}

void main() {
  testWidgets('comparar el número del contacto y marcarlo como verificado', (tester) async {
    late MessagingService alice;
    late String bobId;
    late List<String> bobSees;
    await tester.runAsync(() async {
      final server = FakeServer();
      alice = await _device(server, 'alice');
      final bob = await _device(server, 'bob');
      bobId = bob.account.profile.id;
      await alice.addContact(await alice.account.api.getUser(bobId));
      await bob.addContact(await bob.account.api.getUser(alice.account.profile.id));
      bobSees = await bob.safetyNumberWith(alice.account.profile.id);
    });

    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: alice,
      child: MaterialApp(home: VerifyScreen(peerId: bobId)),
    ));
    // El cálculo (5200 SHA-512) es asíncrono real: se espera hasta que termine.
    for (var i = 0; i < 100 && find.text('Comparar').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    expect(find.text('Número de seguridad'), findsOneWidget);
    expect(find.textContaining(bobSees.first), findsOneWidget);

    await tester.enterText(find.byType(TextField), bobSees.join(' '));
    await tester.tap(find.text('Comparar'));
    await tester.pump();
    expect(find.text('Los números coinciden'), findsOneWidget);

    await tester.ensureVisible(find.text('Marcar como verificado'));
    await tester.tap(find.text('Marcar como verificado'));
    // markVerified escribe en el almacén (asíncrono real) y luego notifica.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pumpAndSettle();
    expect(alice.contact(bobId)!.status, TrustStatus.verified);
    expect(find.text('Quitar verificación'), findsOneWidget);
  });
}
