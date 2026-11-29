import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import 'encoding.dart';

const safetyNumberIterations = 5200;

/// Safety number de 60 dígitos (sección 7 de PROTOCOL.md).
/// Devuelve los 12 grupos de 5 dígitos.
Future<List<String>> computeSafetyNumber(Uint8List signPubA, Uint8List signPubB) async {
  final sorted = [signPubA, signPubB]..sort(compareBytes);
  final keys = concatBytes(sorted);

  var h = await Hash.sha512.digestBytes(concatBytes([
    [0x00],
    keys
  ]));
  for (var i = 1; i < safetyNumberIterations; i++) {
    h = await Hash.sha512.digestBytes(concatBytes([h, keys]));
  }

  final groups = <String>[];
  for (var j = 0; j < 12; j++) {
    var value = 0;
    for (var k = 0; k < 5; k++) {
      value = value * 256 + h[j * 5 + k];
    }
    groups.add((value % 100000).toString().padLeft(5, '0'));
  }
  return groups;
}

String safetyNumberQrPayload(List<String> groups) => 'ephemeral-sn:v1:${groups.join()}';
