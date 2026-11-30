import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import 'encoding.dart';
import 'errors.dart';

const _curve = EllipticCurve.p256;

/// Claves de identidad del usuario local (sección 2 de PROTOCOL.md).
class IdentityKeys {
  IdentityKeys._(this.signPrivate, this.signPublicRaw, this.dhPrivate, this.dhPublicRaw, this.dhSignature);

  final EcdsaPrivateKey signPrivate;
  final Uint8List signPublicRaw;
  final EcdhPrivateKey dhPrivate;
  final Uint8List dhPublicRaw;

  /// Sign(IK_sign, identity_dh_pub)
  final Uint8List dhSignature;

  static Future<IdentityKeys> generate() async {
    final sign = await EcdsaPrivateKey.generateKey(_curve);
    final dh = await EcdhPrivateKey.generateKey(_curve);
    final signPub = await sign.publicKey.exportRawKey();
    final dhPub = await dh.publicKey.exportRawKey();
    final sig = await sign.privateKey.signBytes(dhPub, Hash.sha256);
    return IdentityKeys._(sign.privateKey, signPub, dh.privateKey, dhPub, sig);
  }

  Future<Uint8List> sign(List<int> data) => signPrivate.signBytes(data, Hash.sha256);

  /// Campos de POST /auth/register.
  Map<String, String> toRegisterFields() => {
        'identity_sign_pub': b64urlEncode(signPublicRaw),
        'identity_dh_pub': b64urlEncode(dhPublicRaw),
        'identity_dh_sig': b64urlEncode(dhSignature),
      };

  /// Se exporta en JWK porque Firefox no exporta PKCS8 de claves EC.
  Future<Map<String, dynamic>> toJson() async => {
        'sign_jwk': await signPrivate.exportJsonWebKey(),
        'sign_pub': b64urlEncode(signPublicRaw),
        'dh_jwk': await dhPrivate.exportJsonWebKey(),
        'dh_pub': b64urlEncode(dhPublicRaw),
        'dh_sig': b64urlEncode(dhSignature),
      };

  static Future<IdentityKeys> fromJson(Map<String, dynamic> json) async {
    final sign = await EcdsaPrivateKey.importJsonWebKey(
        Map<String, dynamic>.from(json['sign_jwk'] as Map), _curve);
    final dh = await EcdhPrivateKey.importJsonWebKey(
        Map<String, dynamic>.from(json['dh_jwk'] as Map), _curve);
    return IdentityKeys._(
      sign,
      b64urlDecode(json['sign_pub'] as String),
      dh,
      b64urlDecode(json['dh_pub'] as String),
      b64urlDecode(json['dh_sig'] as String),
    );
  }
}

/// Signed prekey propia, con la privada.
class SignedPrekey {
  SignedPrekey(this.privateKey, this.publicRaw, this.signature, {this.serverId});

  final EcdhPrivateKey privateKey;
  final Uint8List publicRaw;
  final Uint8List signature;

  /// id que asigna el servidor al subirla (signed_prekey_id).
  String? serverId;

  static Future<SignedPrekey> generate(IdentityKeys identity) async {
    final pair = await EcdhPrivateKey.generateKey(_curve);
    final pub = await pair.publicKey.exportRawKey();
    final sig = await identity.sign(pub);
    return SignedPrekey(pair.privateKey, pub, sig);
  }

  Map<String, String> toUploadFields() => {
        'signed_prekey_pub': b64urlEncode(publicRaw),
        'signature': b64urlEncode(signature),
      };

  Future<Map<String, dynamic>> toJson() async => {
        'jwk': await privateKey.exportJsonWebKey(),
        'pub': b64urlEncode(publicRaw),
        'sig': b64urlEncode(signature),
        'id': serverId,
      };

  static Future<SignedPrekey> fromJson(Map<String, dynamic> json) async {
    final priv = await EcdhPrivateKey.importJsonWebKey(
        Map<String, dynamic>.from(json['jwk'] as Map), _curve);
    return SignedPrekey(
      priv,
      b64urlDecode(json['pub'] as String),
      b64urlDecode(json['sig'] as String),
      serverId: json['id'] as String?,
    );
  }
}

/// Claves públicas de un contacto, ya verificadas.
class RemoteIdentity {
  RemoteIdentity({
    required this.userId,
    required this.signPublicRaw,
    required this.dhPublicRaw,
    required this.dhPublic,
  });

  final String userId;
  final Uint8List signPublicRaw;
  final Uint8List dhPublicRaw;
  final EcdhPublicKey dhPublic;
}

/// Bundle de GET /keys/{id}/bundle después de verificar las dos firmas.
class VerifiedBundle {
  VerifiedBundle(this.identity, this.signedPrekeyId, this.signedPrekey);

  final RemoteIdentity identity;
  final String signedPrekeyId;
  final EcdhPublicKey signedPrekey;
}

Future<bool> _verify(EcdsaPublicKey key, List<int> signature, List<int> data) async {
  if (signature.length != 64) return false;
  return key.verifyBytes(signature, data, Hash.sha256);
}

/// Verifica identity_dh_sig. Lanza [InvalidSignatureException] si no es válida.
Future<RemoteIdentity> verifyIdentity({
  required String userId,
  required String identitySignPub,
  required String identityDhPub,
  required String identityDhSig,
}) async {
  final signRaw = b64urlDecode(identitySignPub);
  final dhRaw = b64urlDecode(identityDhPub);
  final EcdsaPublicKey signKey;
  final EcdhPublicKey dhKey;
  try {
    // importRawKey valida que el punto esté en la curva.
    signKey = await EcdsaPublicKey.importRawKey(signRaw, _curve);
    dhKey = await EcdhPublicKey.importRawKey(dhRaw, _curve);
  } catch (_) {
    throw const InvalidSignatureException('Clave pública con formato inválido');
  }
  if (!await _verify(signKey, b64urlDecode(identityDhSig), dhRaw)) {
    throw const InvalidSignatureException('Firma de identity_dh_pub inválida');
  }
  return RemoteIdentity(userId: userId, signPublicRaw: signRaw, dhPublicRaw: dhRaw, dhPublic: dhKey);
}

/// Verifica un bundle completo (identidad + signed prekey).
Future<VerifiedBundle> verifyBundle(Map<String, dynamic> bundle) async {
  final identity = await verifyIdentity(
    userId: bundle['user_id'] as String,
    identitySignPub: bundle['identity_sign_pub'] as String,
    identityDhPub: bundle['identity_dh_pub'] as String,
    identityDhSig: bundle['identity_dh_sig'] as String,
  );
  final spkRaw = b64urlDecode(bundle['signed_prekey_pub'] as String);
  final signKey = await EcdsaPublicKey.importRawKey(identity.signPublicRaw, _curve);
  if (!await _verify(signKey, b64urlDecode(bundle['signature'] as String), spkRaw)) {
    throw const InvalidSignatureException('Firma de la signed prekey inválida');
  }
  final EcdhPublicKey spk;
  try {
    spk = await EcdhPublicKey.importRawKey(spkRaw, _curve);
  } catch (_) {
    throw const InvalidSignatureException('Signed prekey con formato inválido');
  }
  return VerifiedBundle(identity, bundle['signed_prekey_id'] as String, spk);
}
