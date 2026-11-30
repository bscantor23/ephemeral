import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import 'encoding.dart';
import 'identity_keys.dart';

final _salt = Uint8List(32);
final _info = utf8Bytes('Ephemeral-E2EE-X3DH');

Future<Uint8List> _deriveSessionKey(Uint8List dh1, Uint8List dh2, Uint8List dh3) async {
  final ikm = concatBytes([dh1, dh2, dh3]);
  try {
    final hkdf = await HkdfSecretKey.importRawKey(ikm);
    return await hkdf.deriveBits(256, Hash.sha256, _salt, _info);
  } finally {
    wipe(ikm);
    wipe(dh1);
    wipe(dh2);
    wipe(dh3);
  }
}

class X3dhInitResult {
  X3dhInitResult(this.sessionKey, this.ephemeralPublicRaw);

  final Uint8List sessionKey;
  final Uint8List ephemeralPublicRaw;
}

/// Lado del emisor (sección 3 de PROTOCOL.md). El bundle ya debe estar verificado.
Future<X3dhInitResult> x3dhInitiate(IdentityKeys me, VerifiedBundle peer) async {
  // La privada efímera solo vive dentro de esta función: no se exporta ni se
  // persiste, así que se pierde al terminar el cálculo.
  final ephemeral = await EcdhPrivateKey.generateKey(EllipticCurve.p256);
  final ephemeralPub = await ephemeral.publicKey.exportRawKey();

  final dh1 = await me.dhPrivate.deriveBits(256, peer.signedPrekey);
  final dh2 = await ephemeral.privateKey.deriveBits(256, peer.identity.dhPublic);
  final dh3 = await ephemeral.privateKey.deriveBits(256, peer.signedPrekey);

  final sk = await _deriveSessionKey(dh1, dh2, dh3);
  return X3dhInitResult(sk, ephemeralPub);
}

/// Lado del receptor.
Future<Uint8List> x3dhRespond({
  required IdentityKeys me,
  required SignedPrekey mySignedPrekey,
  required RemoteIdentity peer,
  required Uint8List ephemeralPublicRaw,
}) async {
  final ephemeral = await EcdhPublicKey.importRawKey(ephemeralPublicRaw, EllipticCurve.p256);
  final dh1 = await mySignedPrekey.privateKey.deriveBits(256, peer.dhPublic);
  final dh2 = await me.dhPrivate.deriveBits(256, ephemeral);
  final dh3 = await mySignedPrekey.privateKey.deriveBits(256, ephemeral);
  return _deriveSessionKey(dh1, dh2, dh3);
}
