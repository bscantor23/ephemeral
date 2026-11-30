import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

typedef ChannelConnector = WebSocketChannel Function(Uri uri);

enum WsStatus { disconnected, connecting, connected }

/// WebSocket de entrega en tiempo real (`/ws?token=`).
///
/// Reenvía los eventos `message.incoming`, manda un ping cada 25 s y se
/// reconecta con espera creciente si se cae la conexión.
class WsClient {
  WsClient(this.url, {ChannelConnector? connector}) : _connect = connector ?? WebSocketChannel.connect;

  final Uri url;
  final ChannelConnector _connect;

  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  final _status = StreamController<WsStatus>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _ping;
  Timer? _retry;
  String? _token;
  int _attempt = 0;
  bool _closing = false;

  WsStatus status = WsStatus.disconnected;

  /// Datos de cada `message.incoming`.
  Stream<Map<String, dynamic>> get messages => _messages.stream;
  Stream<WsStatus> get statusChanges => _status.stream;

  /// Se llama cada vez que la conexión queda establecida (para pedir pendientes).
  Future<void> Function()? onConnected;

  void connect(String token) {
    _token = token;
    _closing = false;
    _open();
  }

  void _setStatus(WsStatus s) {
    status = s;
    _status.add(s);
  }

  Future<void> _open() async {
    if (_token == null || _closing) return;
    _setStatus(WsStatus.connecting);
    final uri = url.replace(queryParameters: {'token': _token!});
    try {
      final channel = _connect(uri);
      await channel.ready;
      _channel = channel;
      _attempt = 0;
      _setStatus(WsStatus.connected);
      _sub = channel.stream.listen(_onData, onDone: _onClosed, onError: (_) => _onClosed());
      _ping = Timer.periodic(const Duration(seconds: 25), (_) => _sendJson({'type': 'ping'}));
      await onConnected?.call();
    } catch (_) {
      _onClosed();
    }
  }

  void _onData(dynamic raw) {
    try {
      final data = jsonDecode(raw as String) as Map<String, dynamic>;
      if (data['type'] == 'message.incoming') {
        _messages.add(Map<String, dynamic>.from(data['data'] as Map));
      }
    } catch (_) {
      // Mensajes que no son JSON válido se ignoran.
    }
  }

  void _sendJson(Map<String, dynamic> data) => _channel?.sink.add(jsonEncode(data));

  void _onClosed() {
    _cleanup();
    _setStatus(WsStatus.disconnected);
    if (_closing || _token == null) return;
    // 1, 2, 4, 8, 16, 30, 30... segundos
    final seconds = (1 << _attempt).clamp(1, 30);
    _attempt = (_attempt + 1).clamp(0, 5);
    _retry = Timer(Duration(seconds: seconds), _open);
  }

  void _cleanup() {
    _ping?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
  }

  Future<void> disconnect() async {
    _closing = true;
    _token = null;
    _retry?.cancel();
    _cleanup();
    _setStatus(WsStatus.disconnected);
  }

  Future<void> dispose() async {
    await disconnect();
    await _messages.close();
    await _status.close();
  }
}
