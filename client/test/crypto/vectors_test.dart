// Interoperabilidad con la implementación de referencia en Python.
//
// Requiere generar los vectores antes:
//   cd server && uv run python scripts/generate_test_vectors.py
//   cd client && flutter pub run webcrypto:setup && flutter test test/crypto/vectors_test.dart
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:ephemeral_client/core/crypto/encoding.dart';
import 'package:ephemeral_client/core/crypto/identity_keys.dart';
import 'package:ephemeral_client/core/crypto/ratchet.dart';
import 'package:ephemeral_client/core/crypto/safety_number.dart';
import 'package:ephemeral_client/core/crypto/session.dart';
import 'package:ephemeral_client/core/crypto/x3dh.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final file = File('test/crypto/generated/test-vectors.json');
  if (!file.existsSync()) {
    test('vectores de Python', () {}, skip: 'Falta ${file.path}: correr server/scripts/generate_test_vectors.py');
    return;
  }
  final v = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final alice = v['alice'] as Map<String, dynamic>;
  final bob = v['bob'] as Map<String, dynamic>;

  late IdentityKeys bobIdentity;
  late SignedPrekey bobSpk;
  late RemoteIdentity aliceIdentity;

  setUpAll(() async {
    bobIdentity = await IdentityKeys.fromJson(bob['identity'] as Map<String, dynamic>);
    bobSpk = await SignedPrekey.fromJson(bob['signed_prekey'] as Map<String, dynamic>);
    aliceIdentity = await verifyIdentity(
      userId: alice['user_id'] as String,
      identitySignPub: alice['identity_sign_pub'] as String,
      identityDhPub: alice['identity_dh_pub'] as String,
      identityDhSig: alice['identity_dh_sig'] as String,
    );
  });

  test('las firmas hechas en Python se verifican en Dart', () async {
    final bundle = {
      'user_id': bob['user_id'],
      'identity_sign_pub': bob['identity']['sign_pub'],
      'identity_dh_pub': bob['identity']['dh_pub'],
      'identity_dh_sig': bob['identity']['dh_sig'],
      'signed_prekey_id': bob['signed_prekey']['id'],
      'signed_prekey_pub': bob['signed_prekey']['pub'],
      'signature': bob['signed_prekey']['sig'],
    };
    final verified = await verifyBundle(bundle);
    expect(verified.signedPrekeyId, bob['signed_prekey']['id']);
  });

  test('X3DH del receptor da la misma clave de sesión que Python', () async {
    final first = (v['messages'] as List).first as Map<String, dynamic>;
    final sk = await x3dhRespond(
      me: bobIdentity,
      mySignedPrekey: bobSpk,
      peer: aliceIdentity,
      ephemeralPublicRaw: b64urlDecode(first['ephemeral_pub'] as String),
    );
    expect(b64urlEncode(sk), v['x3dh']['session_key']);
  });

  test('la cadena HMAC coincide paso a paso', () async {
    for (final step in (v['chain'] as List).cast<Map<String, dynamic>>()) {
      final r = await chainStep(b64urlDecode(step['ck'] as String));
      expect(b64urlEncode(r.messageKey), step['mk'], reason: 'MK_${step['n']}');
    }
  });

  test('Dart descifra los mensajes cifrados en Python', () async {
    final msgs = (v['messages'] as List).cast<Map<String, dynamic>>();
    final wire = msgs.map(WireMessage.fromJson).toList();
    final session = await InboundSession.accept(
      me: bobIdentity,
      myId: bob['user_id'] as String,
      mySignedPrekey: bobSpk,
      peer: aliceIdentity,
      first: wire.first,
    );
    for (var i = 0; i < wire.length; i++) {
      final plain = await session.decrypt(wire[i]);
      expect(plain.body, msgs[i]['expected_body']);
    }
  });

  test('el safety number coincide con Python', () async {
    final sn = await computeSafetyNumber(
      b64urlDecode(alice['identity_sign_pub'] as String),
      b64urlDecode(bob['identity']['sign_pub'] as String),
    );
    expect(sn, (v['safety_number'] as List).cast<String>());
  });
}
