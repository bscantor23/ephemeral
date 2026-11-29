import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import 'encoding.dart';
import 'errors.dart';

const maxSkippedKeys = 50;

final _msgKeyConst = Uint8List.fromList([0x01]);
final _chainKeyConst = Uint8List.fromList([0x02]);

/// Un paso de la cadena: MK_n = HMAC(CK_n, 0x01), CK_{n+1} = HMAC(CK_n, 0x02).
Future<({Uint8List messageKey, Uint8List nextChainKey})> chainStep(Uint8List chainKey) async {
  final hmac = await HmacSecretKey.importRawKey(chainKey, Hash.sha256);
  final mk = await hmac.signBytes(_msgKeyConst);
  final next = await hmac.signBytes(_chainKeyConst);
  return (messageKey: mk, nextChainKey: next);
}

/// Estado de una cadena (de envío o de recepción).
class ChainState {
  ChainState({required this.chainKey, this.nextIndex = 0, Map<int, Uint8List>? skipped})
      : skipped = skipped ?? {};

  factory ChainState.fromSessionKey(Uint8List sessionKey) =>
      ChainState(chainKey: Uint8List.fromList(sessionKey));

  Uint8List chainKey;
  int nextIndex;

  /// Claves de mensajes saltados (para mensajes fuera de orden).
  final Map<int, Uint8List> skipped;

  ChainState copy() => ChainState(
        chainKey: Uint8List.fromList(chainKey),
        nextIndex: nextIndex,
        skipped: {for (final e in skipped.entries) e.key: Uint8List.fromList(e.value)},
      );

  /// Envío: devuelve (n, MK_n) y avanza la cadena borrando CK_n.
  Future<(int, Uint8List)> nextSendingKey() async {
    final step = await chainStep(chainKey);
    final n = nextIndex;
    wipe(chainKey);
    chainKey = step.nextChainKey;
    nextIndex++;
    return (n, step.messageKey);
  }

  /// Recepción: obtiene MK_n para [n]. Modifica este objeto, así que el llamador
  /// debe trabajar sobre una [copy] y conservarla solo si el descifrado funciona.
  Future<Uint8List> receivingKey(int n) async {
    if (n < nextIndex) {
      final mk = skipped.remove(n);
      if (mk == null) {
        throw ReplayException('Mensaje $n ya procesado');
      }
      return mk;
    }
    if (n - nextIndex > maxSkippedKeys) {
      throw InvalidMessageException('Salto de ${n - nextIndex} mensajes excede el máximo');
    }
    while (nextIndex < n) {
      final step = await chainStep(chainKey);
      skipped[nextIndex] = step.messageKey;
      wipe(chainKey);
      chainKey = step.nextChainKey;
      nextIndex++;
    }
    final step = await chainStep(chainKey);
    wipe(chainKey);
    chainKey = step.nextChainKey;
    nextIndex++;
    while (skipped.length > maxSkippedKeys) {
      wipe(skipped.remove(skipped.keys.first));
    }
    return step.messageKey;
  }

  void dispose() {
    wipe(chainKey);
    for (final k in skipped.values) {
      wipe(k);
    }
    skipped.clear();
  }

  Map<String, dynamic> toJson() => {
        'ck': b64urlEncode(chainKey),
        'n': nextIndex,
        'skipped': {for (final e in skipped.entries) '${e.key}': b64urlEncode(e.value)},
      };

  static ChainState fromJson(Map<String, dynamic> json) => ChainState(
        chainKey: b64urlDecode(json['ck'] as String),
        nextIndex: json['n'] as int,
        skipped: {
          for (final e in (json['skipped'] as Map? ?? {}).entries)
            int.parse(e.key as String): b64urlDecode(e.value as String),
        },
      );
}
