import 'dart:convert';
import 'dart:typed_data';

import 'package:sembast/sembast.dart';
import 'package:webcrypto/webcrypto.dart';

import '../crypto/encoding.dart';

class VaultNotFoundException implements Exception {
  const VaultNotFoundException(this.username);
  final String username;

  @override
  String toString() => 'No hay claves locales para $username en este dispositivo';
}

class WrongPasswordException implements Exception {
  const WrongPasswordException();

  @override
  String toString() => 'Contraseña incorrecta para el almacén local';
}

/// Nombres de las colecciones del almacén.
abstract final class VaultStore {
  static const keys = 'keys';
  static const sessions = 'sessions';
  static const contacts = 'contacts';
  static const messages = 'messages';
  static const seen = 'seen';
}

const _checkValue = 'ephemeral-vault-v1';

/// Almacén local cifrado (sección 8 de PROTOCOL.md).
///
/// Cada usuario tiene su propia base de datos. Todo lo que se guarda se cifra
/// con AES-256-GCM usando K_local = PBKDF2-SHA256(password, salt). La clave y
/// el nombre del registro van en los datos asociados, para que un registro no
/// se pueda mover a otra posición sin que se detecte.
class Vault {
  Vault._(this._db, this._key, this.username);

  final Database _db;
  final AesGcmSecretKey _key;
  final String username;

  static final _meta = StoreRef<String, Object?>('meta');

  static String _dbName(String username) => 'ephemeral_${username.toLowerCase()}.db';

  static Future<AesGcmSecretKey> _deriveKey(String password, List<int> salt, int iterations) async {
    final pbkdf2 = await Pbkdf2SecretKey.importRawKey(utf8Bytes(password));
    final raw = await pbkdf2.deriveBits(256, Hash.sha256, salt, iterations);
    final key = await AesGcmSecretKey.importRawKey(raw);
    wipe(raw);
    return key;
  }

  static Future<bool> exists(DatabaseFactory factory, String username) async {
    final db = await factory.openDatabase(_dbName(username));
    final salt = await _meta.record('salt').get(db);
    await db.close();
    return salt != null;
  }

  /// Crea un almacén nuevo. Si ya existía uno para el usuario, se reemplaza.
  static Future<Vault> create(
    DatabaseFactory factory,
    String username,
    String password, {
    required int iterations,
  }) async {
    await factory.deleteDatabase(_dbName(username));
    final db = await factory.openDatabase(_dbName(username));
    final salt = Uint8List(16);
    fillRandomBytes(salt);
    final key = await _deriveKey(password, salt, iterations);
    final vault = Vault._(db, key, username);
    await _meta.record('salt').put(db, b64urlEncode(salt));
    await _meta.record('iterations').put(db, iterations);
    await _meta.record('check').put(db, await vault._seal('meta', 'check', _checkValue));
    return vault;
  }

  /// Abre un almacén existente y comprueba la contraseña.
  static Future<Vault> open(DatabaseFactory factory, String username, String password) async {
    final db = await factory.openDatabase(_dbName(username));
    final salt = await _meta.record('salt').get(db) as String?;
    if (salt == null) {
      await db.close();
      throw VaultNotFoundException(username);
    }
    final iterations = await _meta.record('iterations').get(db) as int;
    final key = await _deriveKey(password, b64urlDecode(salt), iterations);
    final vault = Vault._(db, key, username);
    try {
      final check = await vault._open('meta', 'check', await _meta.record('check').get(db) as String);
      if (check != _checkValue) throw const WrongPasswordException();
    } on OperationError {
      await db.close();
      throw const WrongPasswordException();
    }
    return vault;
  }

  Uint8List _aad(String store, String key) => utf8Bytes('vault:v1:$username:$store:$key');

  Future<String> _seal(String store, String key, Object? value) async {
    final iv = Uint8List(12);
    fillRandomBytes(iv);
    final ct = await _key.encryptBytes(utf8Bytes(jsonEncode(value)), iv, additionalData: _aad(store, key));
    return b64urlEncode(concatBytes([iv, ct]));
  }

  Future<Object?> _open(String store, String key, String sealed) async {
    final raw = b64urlDecode(sealed);
    final pt = await _key.decryptBytes(
      Uint8List.sublistView(raw, 12),
      Uint8List.sublistView(raw, 0, 12),
      additionalData: _aad(store, key),
    );
    return jsonDecode(utf8.decode(pt));
  }

  Future<void> put(String store, String key, Object? value) async {
    await StoreRef<String, String>(store).record(key).put(_db, await _seal(store, key, value));
  }

  Future<Object?> get(String store, String key) async {
    final sealed = await StoreRef<String, String>(store).record(key).get(_db);
    if (sealed == null) return null;
    return _open(store, key, sealed);
  }

  Future<Map<String, dynamic>?> getMap(String store, String key) async {
    final v = await get(store, key);
    return v == null ? null : Map<String, dynamic>.from(v as Map);
  }

  /// Todos los registros de una colección, descifrados.
  Future<Map<String, Object?>> all(String store) async {
    final records = await StoreRef<String, String>(store).find(_db);
    return {for (final r in records) r.key: await _open(store, r.key, r.value)};
  }

  Future<void> delete(String store, String key) async {
    await StoreRef<String, String>(store).record(key).delete(_db);
  }

  Future<void> close() => _db.close();
}
