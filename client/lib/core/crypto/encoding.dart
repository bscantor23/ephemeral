import 'dart:convert';
import 'dart:typed_data';

/// base64url sin padding, como lo espera la API.
String b64urlEncode(List<int> data) => base64Url.encode(data).replaceAll('=', '');

Uint8List b64urlDecode(String data) {
  final pad = (4 - data.length % 4) % 4;
  return base64Url.decode(data + '=' * pad);
}

Uint8List utf8Bytes(String s) => Uint8List.fromList(utf8.encode(s));

Uint8List concatBytes(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final p in parts) {
    out.add(p);
  }
  return out.toBytes();
}

/// Compara dos arreglos sin cortar en el primer byte distinto.
bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Orden lexicográfico de bytes (para el safety number).
int compareBytes(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

/// Sobrescribe con ceros un buffer con material secreto.
void wipe(Uint8List? data) {
  if (data == null) return;
  data.fillRange(0, data.length, 0);
}
