import 'dart:typed_data';

import 'package:ephemeral_client/core/crypto/encoding.dart';
import 'package:ephemeral_client/core/crypto/errors.dart';
import 'package:ephemeral_client/core/crypto/identity_keys.dart';
import 'package:ephemeral_client/core/crypto/ratchet.dart';
import 'package:ephemeral_client/core/crypto/safety_number.dart';
import 'package:ephemeral_client/core/crypto/session.dart';
import 'package:flutter_test/flutter_test.dart';

const aliceId = '11111111-1111-4111-8111-111111111111';
const bobId = '22222222-2222-4222-8222-222222222222';
const sessionId = '33333333-3333-4333-8333-333333333333';
const spkId = '44444444-4444-4444-8444-444444444444';

class _User {
  _User(this.id, this.identity, this.spk);
  final String id;
  final IdentityKeys identity;
  final SignedPrekey spk;

  static Future<_User> create(String id) async {
    final ik = await IdentityKeys.generate();
    final spk = await SignedPrekey.generate(ik)..serverId = spkId;
    return _User(id, ik, spk);
  }

  /// Lo que devolvería GET /keys/{id}/bundle.
  Map<String, dynamic> bundle() => {
        'user_id': id,
        ...identity.toRegisterFields(),
        'signed_prekey_id': spk.serverId,
        ...spk.toUploadFields(),
        'expires_at': '2030-01-01T00:00:00Z',
      };
}

Future<OutboundSession> _open(_User alice, _User bob) async {
  final verified = await verifyBundle(bob.bundle());
  return OutboundSession.start(me: alice.identity, myId: alice.id, peer: verified, chatSessionId: sessionId);
}

Future<InboundSession> _accept(_User alice, _User bob, WireMessage first) async {
  final aliceIdentity = await verifyIdentity(
    userId: alice.id,
    identitySignPub: alice.bundle()['identity_sign_pub'] as String,
    identityDhPub: alice.bundle()['identity_dh_pub'] as String,
    identityDhSig: alice.bundle()['identity_dh_sig'] as String,
  );
  return InboundSession.accept(
      me: bob.identity, myId: bob.id, mySignedPrekey: bob.spk, peer: aliceIdentity, first: first);
}

String _flipByte(String b64, int index) {
  final raw = b64urlDecode(b64);
  raw[index] ^= 0x01;
  return b64urlEncode(raw);
}

void main() {
  late _User alice;
  late _User bob;

  setUp(() async {
    alice = await _User.create(aliceId);
    bob = await _User.create(bobId);
  });

  group('Firmas y bundle', () {
    test('un bundle legítimo se verifica', () async {
      final v = await verifyBundle(bob.bundle());
      expect(v.signedPrekeyId, spkId);
      expect(v.identity.userId, bobId);
    });

    test('A1: el servidor reemplaza la signed prekey -> se rechaza', () async {
      final mallory = await _User.create(bobId);
      final forged = bob.bundle()..['signed_prekey_pub'] = mallory.spk.toUploadFields()['signed_prekey_pub'];
      expect(() => verifyBundle(forged), throwsA(isA<InvalidSignatureException>()));
    });

    test('A1: SPK falsa firmada por otra identidad -> se rechaza', () async {
      final mallory = await _User.create(bobId);
      final forged = bob.bundle()
        ..['signed_prekey_pub'] = mallory.spk.toUploadFields()['signed_prekey_pub']
        ..['signature'] = mallory.spk.toUploadFields()['signature'];
      expect(() => verifyBundle(forged), throwsA(isA<InvalidSignatureException>()));
    });

    test('identity_dh_sig alterada -> se rechaza', () async {
      final b = bob.bundle();
      b['identity_dh_sig'] = _flipByte(b['identity_dh_sig'] as String, 10);
      expect(() => verifyBundle(b), throwsA(isA<InvalidSignatureException>()));
    });

    test('las claves de identidad sobreviven a exportar e importar', () async {
      final restored = await IdentityKeys.fromJson(await alice.identity.toJson());
      final sig = await restored.sign([1, 2, 3]);
      final pub = await verifyIdentity(
        userId: aliceId,
        identitySignPub: b64urlEncode(restored.signPublicRaw),
        identityDhPub: b64urlEncode(restored.dhPublicRaw),
        identityDhSig: b64urlEncode(restored.dhSignature),
      );
      expect(pub.userId, aliceId);
      expect(sig.length, 64);
    });
  });

  group('X3DH + ratchet', () {
    test('Alice y Bob derivan las mismas claves y conversan', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('hola Bob', DateTime.utc(2026, 11, 29)));
      expect(m0.msgNum, 0);
      expect(m0.ephemeralPub, isNotNull);
      expect(m0.signedPrekeyId, spkId);

      final inbound = await _accept(alice, bob, m0);
      expect((await inbound.decrypt(m0)).body, 'hola Bob');

      final m1 = await out.encrypt(PlainMessage('segundo', DateTime.utc(2026, 11, 29)));
      // La cabecera X3DH se repite en todos los mensajes de la sesión.
      expect(m1.ephemeralPub, m0.ephemeralPub);
      expect((await inbound.decrypt(m1)).body, 'segundo');
    });

    test('cada mensaje usa una clave distinta', () async {
      final out = await _open(alice, bob);
      final a = await out.encrypt(PlainMessage('igual', DateTime.utc(2026)));
      final b = await out.encrypt(PlainMessage('igual', DateTime.utc(2026)));
      expect(a.ciphertext, isNot(b.ciphertext));
    });

    test('mensajes fuera de orden se descifran', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('0', DateTime.utc(2026)));
      final m1 = await out.encrypt(PlainMessage('1', DateTime.utc(2026)));
      final m2 = await out.encrypt(PlainMessage('2', DateTime.utc(2026)));
      final inbound = await _accept(alice, bob, m0);
      expect((await inbound.decrypt(m2)).body, '2');
      expect((await inbound.decrypt(m0)).body, '0');
      expect((await inbound.decrypt(m1)).body, '1');
    });

    test('el estado de la sesión sobrevive a serializar', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('0', DateTime.utc(2026)));
      var inbound = await _accept(alice, bob, m0);
      await inbound.decrypt(m0);
      inbound = InboundSession.fromJson(inbound.toJson());
      final restoredOut = OutboundSession.fromJson(out.toJson());
      final m1 = await restoredOut.encrypt(PlainMessage('1', DateTime.utc(2026)));
      expect((await inbound.decrypt(m1)).body, '1');
    });
  });

  group('Ataques', () {
    test('A3: un byte alterado en el texto cifrado -> etiqueta inválida', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('transferir 50', DateTime.utc(2026)));
      final inbound = await _accept(alice, bob, m0);
      final tampered = m0.copyWith(ciphertext: _flipByte(m0.ciphertext, 3));
      expect(() => inbound.decrypt(tampered), throwsA(isA<TamperedMessageException>()));
      // El intento fallido no consume el estado: el original sigue descifrando.
      expect((await inbound.decrypt(m0)).body, 'transferir 50');
    });

    test('A3: alterar msg_num (dato asociado) -> etiqueta inválida', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('a', DateTime.utc(2026)));
      final m1 = await out.encrypt(PlainMessage('b', DateTime.utc(2026)));
      final inbound = await _accept(alice, bob, m0);
      await inbound.decrypt(m0);
      expect(() => inbound.decrypt(m1.copyWith(msgNum: 2)), throwsA(isA<TamperedMessageException>()));
    });

    test('A4: reenviar un mensaje ya recibido -> replay detectado', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('transferir 50', DateTime.utc(2026)));
      final inbound = await _accept(alice, bob, m0);
      await inbound.decrypt(m0);
      expect(() => inbound.decrypt(m0), throwsA(isA<ReplayException>()));
    });

    test('A6: con el estado actual no se recuperan mensajes anteriores', () async {
      final out = await _open(alice, bob);
      final m0 = await out.encrypt(PlainMessage('secreto viejo', DateTime.utc(2026)));
      final inbound = await _accept(alice, bob, m0);
      await inbound.decrypt(m0);

      // El atacante obtiene la cadena actual (CK_1) y la clave del mensaje actual (MK_1).
      final leakedChain = inbound.chain.copy();
      expect(leakedChain.skipped, isEmpty);
      final step = await chainStep(leakedChain.chainKey);
      // HMAC es de un solo sentido: no hay forma de volver a CK_0 / MK_0.
      // Lo que sí se puede comprobar es que CK_1 y MK_1 no descifran m0.
      for (final key in [leakedChain.chainKey, step.messageKey]) {
        final fake = ChainState(chainKey: Uint8List.fromList(key));
        final s = InboundSession(chatSessionId: sessionId, myId: bobId, peerId: aliceId, chain: fake);
        expect(() => s.decrypt(m0), throwsA(isA<TamperedMessageException>()));
      }
    });

    test('A2: si cambia la identidad de Bob cambia el safety number', () async {
      final mallory = await _User.create(bobId);
      final real = await computeSafetyNumber(alice.identity.signPublicRaw, bob.identity.signPublicRaw);
      final fromBobSide = await computeSafetyNumber(bob.identity.signPublicRaw, alice.identity.signPublicRaw);
      final forged = await computeSafetyNumber(alice.identity.signPublicRaw, mallory.identity.signPublicRaw);
      expect(real, fromBobSide);
      expect(real.length, 12);
      expect(real.every((g) => g.length == 5), isTrue);
      expect(forged, isNot(real));
    });
  });

  group('Safety number: comparación', () {
    final groups = List.generate(12, (i) => '${i}1234'.substring(0, 5));

    test('acepta el número con espacios, sin espacios o desde el QR', () {
      expect(safetyNumberMatches(groups, groups.join(' ')), isTrue);
      expect(safetyNumberMatches(groups, groups.join()), isTrue);
      expect(safetyNumberMatches(groups, safetyNumberQrPayload(groups)), isTrue);
    });

    test('un dígito distinto no coincide y el texto inválido se rechaza', () {
      final other = [...groups]..[11] = '99999';
      expect(safetyNumberMatches(groups, other.join(' ')), isFalse);
      expect(parseSafetyNumber('12345 6789'), isNull);
      expect(parseSafetyNumber('hola'), isNull);
    });
  });
}
