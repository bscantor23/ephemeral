import 'package:ephemeral_client/core/crypto/identity_keys.dart';
import 'package:ephemeral_client/core/net/api_client.dart';
import 'package:ephemeral_client/core/storage/vault.dart';
import 'package:ephemeral_client/services/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

import '../support/fake_server.dart';

// En las pruebas se usan pocas iteraciones para que corran rápido.
const _iterations = 1000;

void main() {
  late FakeServer server;
  late AccountService account;

  AccountService newDevice() => AccountService(
        api: ApiClient(Uri.parse('http://test/api'), httpClient: server.client),
        dbFactory: newDatabaseFactoryMemory(),
        pbkdf2Iterations: _iterations,
      );

  setUp(() {
    server = FakeServer();
    account = AccountService(
      api: ApiClient(Uri.parse('http://test/api'), httpClient: server.client),
      dbFactory: newDatabaseFactoryMemory(),
      pbkdf2Iterations: _iterations,
    );
  });

  group('Vault', () {
    test('guarda y recupera datos cifrados; contraseña incorrecta falla', () async {
      final f = newDatabaseFactoryMemory();
      final v = await Vault.create(f, 'alice', 'Password123!', iterations: _iterations);
      await v.put(VaultStore.keys, 'x', {'secreto': 42});
      await v.close();

      final reopened = await Vault.open(f, 'alice', 'Password123!');
      expect(await reopened.get(VaultStore.keys, 'x'), {'secreto': 42});
      await reopened.close();

      expect(() => Vault.open(f, 'alice', 'otra-clave'), throwsA(isA<WrongPasswordException>()));
      expect(() => Vault.open(f, 'bob', 'Password123!'), throwsA(isA<VaultNotFoundException>()));
    });
  });

  group('Registro e inicio de sesión', () {
    test('el registro publica claves verificables y una SPK firmada', () async {
      await account.register(username: 'Alice', displayName: 'Alice', password: 'Password123!');
      expect(account.isLoggedIn, isTrue);
      expect(account.profile.username, 'alice');

      // Lo que vería otro usuario al pedir el bundle: debe verificar.
      final bundle = await account.api.getBundle(account.profile.id);
      final verified = await verifyBundle(bundle);
      expect(verified.identity.userId, account.profile.id);

      // La privada de esa SPK está en el almacén local.
      expect(await account.signedPrekeyById(verified.signedPrekeyId), isNotNull);

      // Las privadas no viajan al servidor.
      final stored = server.users[account.profile.id]!;
      expect(stored.keys, isNot(contains('sign_jwk')));
      expect(stored.toString(), isNot(contains('"d"')));
    });

    test('al volver a iniciar sesión se recuperan las mismas claves', () async {
      await account.register(username: 'alice', displayName: 'Alice', password: 'Password123!');
      final signPub = account.identity.signPublicRaw;
      final spkCount = server.prekeys.length;
      await account.logout();
      expect(account.isLoggedIn, isFalse);

      await account.login(username: 'alice', password: 'Password123!');
      expect(account.identity.signPublicRaw, signPub);
      // La SPK sigue vigente, no se sube otra.
      expect(server.prekeys.length, spkCount);
    });

    test('usuario duplicado -> 409', () async {
      await account.register(username: 'alice', displayName: 'A', password: 'Password123!');
      await account.logout();
      expect(
        () => newDevice().register(username: 'alice', displayName: 'A', password: 'Password123!'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
      );
    });

    test('en un dispositivo sin claves locales el login falla', () async {
      await account.register(username: 'alice', displayName: 'A', password: 'Password123!');
      expect(() => newDevice().login(username: 'alice', password: 'Password123!'),
          throwsA(isA<VaultNotFoundException>()));
    });

    test('si el servidor devuelve otra identidad en el login se rechaza', () async {
      await account.register(username: 'alice', displayName: 'A', password: 'Password123!');
      await account.logout();
      final mallory = await IdentityKeys.generate();
      server.tamperLoginIdentity = mallory.toRegisterFields();
      expect(() => account.login(username: 'alice', password: 'Password123!'),
          throwsA(isA<ServerIdentityMismatchException>()));
    });

    test('un 401 en una petición autenticada cierra la sesión local', () async {
      await account.register(username: 'alice', displayName: 'A', password: 'Password123!');
      server.tokens.clear(); // el token expira en el servidor
      await expectLater(account.api.me(), throwsA(isA<ApiException>()));
      await Future<void>.delayed(Duration.zero);
      expect(account.sessionExpired, isTrue);
      expect(account.isLoggedIn, isFalse);
    });

    test('rotar la SPK publica una nueva y conserva la anterior', () async {
      await account.register(username: 'alice', displayName: 'A', password: 'Password123!');
      final first = (await account.api.getBundle(account.profile.id))['signed_prekey_id'] as String;
      await account.rotateSignedPrekey();
      final second = (await account.api.getBundle(account.profile.id))['signed_prekey_id'] as String;
      expect(second, isNot(first));
      expect(await account.signedPrekeyById(first), isNotNull);
      expect(await account.signedPrekeyById(second), isNotNull);
    });
  });
}
