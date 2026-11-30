import 'package:flutter/foundation.dart';
import 'package:sembast/sembast.dart';

import '../core/crypto/encoding.dart';
import '../core/crypto/identity_keys.dart';
import '../core/net/api_client.dart';
import '../core/storage/vault.dart';

/// Datos del usuario autenticado.
class UserProfile {
  UserProfile(this.id, this.username, this.displayName);

  final String id;
  final String username;
  final String displayName;

  factory UserProfile.fromJson(Map<String, dynamic> j) =>
      UserProfile(j['id'] as String, j['username'] as String, (j['display_name'] as String?) ?? '');

  Map<String, dynamic> toJson() => {'id': id, 'username': username, 'display_name': displayName};
}

/// La identidad que el servidor tiene registrada no coincide con las claves locales.
class ServerIdentityMismatchException implements Exception {
  @override
  String toString() => 'El servidor devolvió claves de identidad distintas a las de este dispositivo';
}

/// La SPK se renueva cuando le queda menos de un día.
const _spkRenewBefore = Duration(days: 1);

/// SPK vencidas que se conservan para descifrar mensajes diferidos.
const _spkKeepAfterExpiry = Duration(days: 14);

/// Registro, inicio de sesión y gestión de las claves propias.
class AccountService extends ChangeNotifier {
  AccountService({required this.api, required this.dbFactory, required this.pbkdf2Iterations}) {
    api.onUnauthorized = _onUnauthorized;
  }

  final ApiClient api;
  final DatabaseFactory dbFactory;
  final int pbkdf2Iterations;

  Vault? _vault;
  IdentityKeys? _identity;
  UserProfile? _profile;
  DateTime? _tokenExpiresAt;

  /// Paso en curso del registro o del inicio de sesión, para mostrarlo en la interfaz.
  final progress = ValueNotifier<String?>(null);

  bool get isLoggedIn => _vault != null && api.token != null;
  bool sessionExpired = false;

  Vault get vault => _vault!;
  IdentityKeys get identity => _identity!;
  UserProfile get profile => _profile!;
  String? get token => api.token;
  DateTime? get tokenExpiresAt => _tokenExpiresAt;

  static String normalizeUsername(String u) => u.trim().toLowerCase();

  /// Registro: genera las claves, registra la cuenta, crea el almacén local,
  /// inicia sesión y publica la primera signed prekey.
  Future<void> register({required String username, required String displayName, required String password}) async {
    username = normalizeUsername(username);
    progress.value = 'Generando claves de identidad…';
    final identity = await IdentityKeys.generate();
    progress.value = 'Registrando la cuenta…';

    final user = await api.register(
      username: username,
      password: password,
      displayName: displayName,
      identityFields: identity.toRegisterFields(),
    );

    progress.value = 'Protegiendo las claves con tu contraseña…';
    final vault = await Vault.create(dbFactory, username, password, iterations: pbkdf2Iterations);
    await vault.put(VaultStore.keys, 'identity', await identity.toJson());
    await vault.put(VaultStore.keys, 'profile', UserProfile.fromJson(user).toJson());
    await vault.close();

    await login(username: username, password: password);
  }

  /// Inicio de sesión: abre el almacén local y luego autentica ante el servidor.
  Future<void> login({required String username, required String password}) async {
    username = normalizeUsername(username);
    // Primero el almacén local: si las claves no están en este dispositivo no
    // tiene sentido abrir sesión en el servidor.
    progress.value = 'Abriendo las claves locales…';
    final Vault vault;
    try {
      vault = await Vault.open(dbFactory, username, password);
    } catch (_) {
      progress.value = null;
      rethrow;
    }
    progress.value = 'Iniciando sesión…';
    try {
      final identity = await IdentityKeys.fromJson((await vault.getMap(VaultStore.keys, 'identity'))!);
      final res = await api.login(username, password);
      api.token = res['access_token'] as String;
      final user = Map<String, dynamic>.from(res['user'] as Map);

      if (user['identity_sign_pub'] != b64urlEncode(identity.signPublicRaw) ||
          user['identity_dh_pub'] != b64urlEncode(identity.dhPublicRaw)) {
        api.token = null;
        throw ServerIdentityMismatchException();
      }

      _vault = vault;
      _identity = identity;
      _profile = UserProfile.fromJson(user);
      _tokenExpiresAt = DateTime.tryParse(res['expires_at'] as String? ?? '');
      sessionExpired = false;
      await vault.put(VaultStore.keys, 'profile', _profile!.toJson());

      progress.value = 'Verificando la signed prekey…';
      await ensureSignedPrekey();
      progress.value = null;
      notifyListeners();
    } catch (_) {
      progress.value = null;
      if (_vault == null) await vault.close();
      rethrow;
    }
  }

  /// Sube una SPK nueva si no hay una vigente en el servidor o está por vencer.
  Future<void> ensureSignedPrekey({bool force = false}) async {
    final current = await vault.getMap(VaultStore.keys, 'spk_current');
    final expiresAt = current == null ? null : DateTime.tryParse(current['expires_at'] as String);
    var needsNew = force || expiresAt == null || expiresAt.difference(DateTime.now().toUtc()) < _spkRenewBefore;
    if (!needsNew) {
      final me = await api.getUser(profile.id);
      needsNew = me['has_active_prekey'] != true;
    }
    if (needsNew) await rotateSignedPrekey();
    await _pruneOldPrekeys();
  }

  Future<void> rotateSignedPrekey() async {
    final spk = await SignedPrekey.generate(identity);
    final res = await api.uploadPrekey(spk.toUploadFields());
    spk.serverId = res['id'] as String;
    await vault.put(VaultStore.keys, 'spk:${spk.serverId}', {
      ...await spk.toJson(),
      'expires_at': res['expires_at'],
    });
    await vault.put(VaultStore.keys, 'spk_current', {'id': spk.serverId, 'expires_at': res['expires_at']});
  }

  /// Busca la privada de una SPK propia por el id del servidor.
  Future<SignedPrekey?> signedPrekeyById(String id) async {
    final json = await vault.getMap(VaultStore.keys, 'spk:$id');
    return json == null ? null : SignedPrekey.fromJson(json);
  }

  Future<void> _pruneOldPrekeys() async {
    final now = DateTime.now().toUtc();
    final all = await vault.all(VaultStore.keys);
    for (final e in all.entries.where((e) => e.key.startsWith('spk:'))) {
      final exp = DateTime.tryParse((e.value as Map)['expires_at'] as String? ?? '');
      if (exp != null && now.difference(exp) > _spkKeepAfterExpiry) {
        await vault.delete(VaultStore.keys, e.key);
      }
    }
  }

  void _onUnauthorized() {
    if (!isLoggedIn) return;
    sessionExpired = true;
    _closeLocal();
  }

  Future<void> logout() async {
    try {
      if (api.token != null) await api.logout();
    } catch (_) {
      // Si el token ya venció, igual se cierra la sesión local.
    }
    await _closeLocal();
  }

  Future<void> _closeLocal() async {
    api.token = null;
    await _vault?.close();
    _vault = null;
    _identity = null;
    _profile = null;
    _tokenExpiresAt = null;
    notifyListeners();
  }
}
