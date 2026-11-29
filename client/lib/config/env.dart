/// Configuración en tiempo de compilación (--dart-define).
///
/// Por defecto se usan rutas relativas al origen de la página, que es como
/// funciona detrás de Nginx en docker compose (/api y /ws).
class Env {
  static const _apiBase = String.fromEnvironment('API_BASE', defaultValue: '/api');
  static const _wsUrl = String.fromEnvironment('WS_URL', defaultValue: '/ws');

  /// Iteraciones de PBKDF2 para el almacén local (sección 8 de PROTOCOL.md).
  static const pbkdf2Iterations = int.fromEnvironment('PBKDF2_ITERATIONS', defaultValue: 600000);

  static Uri get apiBase {
    final uri = Uri.parse(_apiBase);
    return uri.hasScheme ? uri : Uri.base.resolve(_apiBase);
  }

  static Uri get wsUrl {
    final uri = Uri.parse(_wsUrl);
    if (uri.hasScheme) return uri;
    final page = Uri.base;
    return page.replace(scheme: page.scheme == 'https' ? 'wss' : 'ws', path: _wsUrl, query: '');
  }
}
