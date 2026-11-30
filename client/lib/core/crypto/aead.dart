import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import 'encoding.dart';
import 'errors.dart';

const kProtocolVersion = 1;

final _salt = Uint8List(32);
final _info = utf8Bytes('Ephemeral-E2EE-MsgKeys');

/// K_n || IV_n = HKDF(MK_n, 0^32, "Ephemeral-E2EE-MsgKeys", 44)
Future<(AesGcmSecretKey, Uint8List)> _expandMessageKey(Uint8List messageKey) async {
  final hkdf = await HkdfSecretKey.importRawKey(messageKey);
  final okm = await hkdf.deriveBits(44 * 8, Hash.sha256, _salt, _info);
  final key = await AesGcmSecretKey.importRawKey(Uint8List.sublistView(okm, 0, 32));
  final iv = Uint8List.fromList(Uint8List.sublistView(okm, 32, 44));
  wipe(okm);
  return (key, iv);
}

/// Datos asociados: "{sender}:{recipient}:{version}:{msg_num}:{chat_session_id}"
Uint8List buildAad({
  required String senderId,
  required String recipientId,
  required int msgNum,
  required String chatSessionId,
  int version = kProtocolVersion,
}) =>
    utf8Bytes('${senderId.toLowerCase()}:${recipientId.toLowerCase()}:'
        '$version:$msgNum:${chatSessionId.toLowerCase()}');

/// Cifra y borra la clave de mensaje.
Future<Uint8List> encryptWithMessageKey(Uint8List messageKey, Uint8List plaintext, Uint8List aad) async {
  try {
    final (key, iv) = await _expandMessageKey(messageKey);
    return await key.encryptBytes(plaintext, iv, additionalData: aad, tagLength: 128);
  } finally {
    wipe(messageKey);
  }
}

/// Descifra y borra la clave de mensaje. Lanza [TamperedMessageException] si falla la etiqueta.
Future<Uint8List> decryptWithMessageKey(Uint8List messageKey, Uint8List ciphertext, Uint8List aad) async {
  try {
    final (key, iv) = await _expandMessageKey(messageKey);
    return await key.decryptBytes(ciphertext, iv, additionalData: aad, tagLength: 128);
  } on OperationError {
    throw const TamperedMessageException('La etiqueta de autenticación no coincide');
  } finally {
    wipe(messageKey);
  }
}
