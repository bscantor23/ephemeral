import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:uuid/uuid.dart';

/// Servidor en memoria que imita el contrato de docs/api.yaml para las pruebas.
class FakeServer {
  final _uuid = const Uuid();
  final users = <String, Map<String, dynamic>>{}; // id -> usuario
  final passwords = <String, String>{}; // id -> password
  final tokens = <String, String>{}; // token -> id
  final prekeys = <String, Map<String, dynamic>>{}; // id usuario -> prekey activa
  final messages = <Map<String, dynamic>>[];

  /// Para simular un servidor malicioso que cambia la identidad en el login.
  Map<String, String>? tamperLoginIdentity;

  /// Servidor malicioso: modifica el bundle que entrega para un usuario.
  final bundleTamper = <String, Map<String, dynamic> Function(Map<String, dynamic>)>{};

  late final http.Client client = MockClient(_handle);

  http.Response _json(int status, Object? body) => http.Response(jsonEncode(body), status,
      headers: {'content-type': 'application/json; charset=utf-8'});

  http.Response _error(int status, String detail) => _json(status, {'detail': detail});

  String? _auth(http.Request req) {
    final h = req.headers['Authorization'];
    if (h == null || !h.startsWith('Bearer ')) return null;
    return tokens[h.substring(7)];
  }

  Map<String, dynamic> _publicProfile(Map<String, dynamic> u) => {
        'id': u['id'],
        'username': u['username'],
        'display_name': u['display_name'],
        'identity_sign_pub': u['identity_sign_pub'],
        'identity_dh_pub': u['identity_dh_pub'],
        'has_active_prekey': prekeys.containsKey(u['id']),
        'created_at': u['created_at'],
      };

  Future<http.Response> _handle(http.Request req) async {
    final path = req.url.path.replaceFirst('/api', '');
    final body = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;

    if (req.method == 'POST' && path == '/auth/register') {
      final username = (body['username'] as String).toLowerCase();
      if (users.values.any((u) => u['username'] == username)) return _error(409, 'User already exists');
      final id = _uuid.v4();
      users[id] = {
        'id': id,
        'username': username,
        'display_name': body['display_name'] ?? '',
        'identity_sign_pub': body['identity_sign_pub'],
        'identity_dh_pub': body['identity_dh_pub'],
        'identity_dh_sig': body['identity_dh_sig'],
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      passwords[id] = body['password'] as String;
      return _json(201, users[id]);
    }

    if (req.method == 'POST' && path == '/auth/login') {
      final entry = users.entries.where((e) => e.value['username'] == body['username']).firstOrNull;
      if (entry == null || passwords[entry.key] != body['password']) {
        return _error(401, 'Invalid credentials');
      }
      final token = _uuid.v4();
      tokens[token] = entry.key;
      return _json(200, {
        'access_token': token,
        'token_type': 'bearer',
        'expires_at': DateTime.now().toUtc().add(const Duration(minutes: 60)).toIso8601String(),
        'user': {...entry.value, ...?tamperLoginIdentity},
      });
    }

    final me = _auth(req);
    if (me == null) return _error(401, 'Not authenticated');

    if (req.method == 'POST' && path == '/auth/logout') {
      tokens.removeWhere((_, v) => v == me);
      return http.Response('', 204);
    }
    if (req.method == 'GET' && path == '/auth/me') return _json(200, users[me]);

    if (req.method == 'POST' && path == '/keys/prekey') {
      final now = DateTime.now().toUtc();
      final pk = {
        'id': _uuid.v4(),
        'user_id': me,
        'signed_prekey_pub': body['signed_prekey_pub'],
        'signature': body['signature'],
        'is_active': true,
        'created_at': now.toIso8601String(),
        'expires_at': now.add(const Duration(days: 7)).toIso8601String(),
      };
      prekeys[me] = pk;
      return _json(201, pk);
    }

    final bundleMatch = RegExp(r'^/keys/([^/]+)/bundle$').firstMatch(path);
    if (req.method == 'GET' && bundleMatch != null) {
      final id = bundleMatch.group(1)!;
      final u = users[id];
      final pk = prekeys[id];
      if (u == null || pk == null) return _error(404, 'Bundle not found');
      final bundle = {
        'user_id': id,
        'identity_sign_pub': u['identity_sign_pub'],
        'identity_dh_pub': u['identity_dh_pub'],
        'identity_dh_sig': u['identity_dh_sig'],
        'signed_prekey_id': pk['id'],
        'signed_prekey_pub': pk['signed_prekey_pub'],
        'signature': pk['signature'],
        'expires_at': pk['expires_at'],
      };
      return _json(200, bundleTamper[id]?.call(bundle) ?? bundle);
    }

    if (req.method == 'GET' && path == '/users') {
      final q = req.url.queryParameters['search']?.toLowerCase() ?? '';
      final list = users.values
          .where((u) => u['username'].toString().contains(q) || u['display_name'].toString().toLowerCase().contains(q))
          .map(_publicProfile)
          .toList();
      return _json(200, {'users': list, 'total': list.length, 'limit': 50, 'offset': 0});
    }

    final userMatch = RegExp(r'^/users/([^/]+)$').firstMatch(path);
    if (req.method == 'GET' && userMatch != null) {
      final u = users[userMatch.group(1)];
      return u == null ? _error(404, 'User not found') : _json(200, _publicProfile(u));
    }

    if (req.method == 'POST' && path == '/messages') {
      final m = {
        'id': _uuid.v4(),
        'sender_id': me,
        ...body,
        'delivered_at': null,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      messages.add(m);
      return _json(201, m);
    }

    if (req.method == 'GET' && path == '/messages/pending') {
      final list = messages.where((m) => m['recipient_id'] == me && m['delivered_at'] == null).toList();
      return _json(200, {'messages': list, 'count': list.length});
    }

    final ackMatch = RegExp(r'^/messages/([^/]+)/ack$').firstMatch(path);
    if (req.method == 'POST' && ackMatch != null) {
      final m = messages.where((m) => m['id'] == ackMatch.group(1)).firstOrNull;
      if (m == null) return _error(404, 'Message not found');
      if (m['recipient_id'] != me) return _error(403, 'Forbidden');
      m['delivered_at'] = DateTime.now().toUtc().toIso8601String();
      return _json(200, m);
    }

    return _error(404, 'Not Found');
  }
}
