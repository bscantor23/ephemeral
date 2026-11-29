import 'dart:convert';

import 'package:http/http.dart' as http;

/// Error de la API con su código HTTP y el mensaje `detail` del servidor.
class ApiException implements Exception {
  ApiException(this.statusCode, this.detail);

  final int statusCode;
  final String detail;

  bool get isUnauthorized => statusCode == 401;
  bool get isNotFound => statusCode == 404;
  bool get isConflict => statusCode == 409;
  bool get isRateLimited => statusCode == 429;

  /// Mensaje para mostrar en la interfaz.
  String get userMessage => switch (statusCode) {
        0 => 'No se pudo conectar con el servidor',
        401 => 'Sesión inválida o credenciales incorrectas',
        404 => 'No encontrado',
        409 => 'El nombre de usuario ya existe',
        422 => 'Datos inválidos: $detail',
        429 => 'Demasiados intentos, espera un minuto',
        503 => 'Servidor no disponible',
        _ => 'Error $statusCode: $detail',
      };

  @override
  String toString() => 'ApiException($statusCode): $detail';
}

/// Cliente de la API REST (docs/api.yaml).
class ApiClient {
  ApiClient(this.baseUri, {http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final Uri baseUri;
  final http.Client _http;

  String? token;

  /// Se llama cuando el servidor responde 401 a una petición autenticada.
  void Function()? onUnauthorized;

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = baseUri.path.endsWith('/') ? baseUri.path.substring(0, baseUri.path.length - 1) : baseUri.path;
    return baseUri.replace(path: '$base$path', queryParameters: query);
  }

  Map<String, String> _headers({bool auth = true}) => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (auth && token != null) 'Authorization': 'Bearer $token',
      };

  Future<dynamic> _send(String method, String path,
      {Object? body, Map<String, String>? query, bool auth = true}) async {
    final req = http.Request(method, _uri(path, query))..headers.addAll(_headers(auth: auth));
    if (body != null) req.body = jsonEncode(body);

    final http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req));
    } catch (e) {
      throw ApiException(0, e.toString());
    }

    if (res.statusCode >= 200 && res.statusCode < 300) {
      return res.body.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    }
    if (res.statusCode == 401 && auth) onUnauthorized?.call();
    throw ApiException(res.statusCode, _detail(res));
  }

  static String _detail(http.Response res) {
    try {
      final d = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['detail'];
      if (d is String) return d;
      if (d is List && d.isNotEmpty) return (d.first as Map)['msg']?.toString() ?? d.toString();
      return d.toString();
    } catch (_) {
      return res.reasonPhrase ?? '';
    }
  }

  // ---- Auth ----

  Future<Map<String, dynamic>> register({
    required String username,
    required String password,
    required String displayName,
    required Map<String, String> identityFields,
  }) async =>
      await _send('POST', '/auth/register',
          auth: false,
          body: {'username': username, 'password': password, 'display_name': displayName, ...identityFields});

  /// Devuelve `access_token`, `expires_at` y `user`.
  Future<Map<String, dynamic>> login(String username, String password) async =>
      await _send('POST', '/auth/login', auth: false, body: {'username': username, 'password': password});

  Future<void> logout() => _send('POST', '/auth/logout');

  Future<Map<String, dynamic>> me() async => await _send('GET', '/auth/me');

  // ---- Keys ----

  Future<Map<String, dynamic>> uploadPrekey(Map<String, String> fields) async =>
      await _send('POST', '/keys/prekey', body: fields);

  Future<Map<String, dynamic>> getBundle(String userId) async => await _send('GET', '/keys/$userId/bundle');

  // ---- Users ----

  Future<Map<String, dynamic>> listUsers({String? search, int limit = 50, int offset = 0}) async =>
      await _send('GET', '/users', query: {
        if (search != null && search.isNotEmpty) 'search': search,
        'limit': '$limit',
        'offset': '$offset',
      });

  Future<Map<String, dynamic>> getUser(String userId) async => await _send('GET', '/users/$userId');

  // ---- Messages ----

  Future<Map<String, dynamic>> sendMessage(Map<String, dynamic> body) async =>
      await _send('POST', '/messages', body: body);

  Future<List<Map<String, dynamic>>> pendingMessages({int limit = 100}) async {
    final res = await _send('GET', '/messages/pending', query: {'limit': '$limit'}) as Map<String, dynamic>;
    return (res['messages'] as List).cast<Map<String, dynamic>>();
  }

  Future<void> ack(String messageId) => _send('POST', '/messages/$messageId/ack');
}
