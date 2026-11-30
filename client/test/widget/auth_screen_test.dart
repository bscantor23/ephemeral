import 'package:ephemeral_client/core/net/api_client.dart';
import 'package:ephemeral_client/features/auth/auth_screen.dart';
import 'package:ephemeral_client/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';

import '../support/fake_server.dart';

void main() {
  testWidgets('valida usuario y contraseña antes de enviar', (tester) async {
    final account = AccountService(
      api: ApiClient(Uri.parse('http://test/api'), httpClient: FakeServer().client),
      dbFactory: newDatabaseFactoryMemory(),
      pbkdf2Iterations: 1000,
    );
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: account,
      child: const MaterialApp(home: AuthScreen()),
    ));

    expect(find.text('Ephemeral'), findsOneWidget);
    await tester.tap(find.text('Entrar'));
    await tester.pump();
    expect(find.text('3 a 32 letras, números o guion bajo'), findsOneWidget);
    expect(find.text('Mínimo 8 caracteres'), findsOneWidget);

    await tester.tap(find.text('Crear cuenta').first);
    await tester.pump();
    expect(find.text('Confirmar contraseña'), findsOneWidget);
  });
}
