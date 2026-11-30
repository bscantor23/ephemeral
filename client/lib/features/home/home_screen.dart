import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/net/ws_client.dart';
import '../../services/account_service.dart';
import '../../services/messaging_service.dart';
import '../../services/models.dart';
import '../chat/chat_screen.dart';
import '../contacts/directory_screen.dart';
import '../contacts/trust_badge.dart';
import '../settings/settings_screen.dart';

/// Lista de conversaciones.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final MessagingService _messaging;

  @override
  void initState() {
    super.initState();
    _messaging = context.read<MessagingService>()..start();
  }

  @override
  void dispose() {
    // Al cerrar sesión o expirar el token se desconecta el WebSocket.
    _messaging.stop();
    super.dispose();
  }

  void _openChat(String peerId) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(peerId: peerId)));

  Future<void> _newChat() async {
    final peerId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const DirectoryScreen()),
    );
    if (peerId != null && mounted) _openChat(peerId);
  }

  @override
  Widget build(BuildContext context) {
    final account = context.read<AccountService>();
    final messaging = context.watch<MessagingService>();
    final ws = context.read<WsClient>();
    final peers = messaging.conversationPeers;

    return Scaffold(
      appBar: AppBar(
        title: Text('@${account.profile.username}'),
        actions: [
          StreamBuilder<WsStatus>(
            stream: ws.statusChanges,
            initialData: ws.status,
            builder: (_, s) => Tooltip(
              message: s.data == WsStatus.connected ? 'Conectado' : 'Sin conexión en tiempo real',
              child: Icon(Icons.circle,
                  size: 12, color: s.data == WsStatus.connected ? Colors.greenAccent : Colors.orangeAccent),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Ajustes',
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newChat,
        icon: const Icon(Icons.edit),
        label: const Text('Nuevo chat'),
      ),
      body: peers.isEmpty
          ? const Center(child: Text('Aún no hay conversaciones'))
          : ListView.separated(
              itemCount: peers.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final peerId = peers[i];
                final c = messaging.contact(peerId);
                final last = messaging.messagesWith(peerId).lastOrNull;
                return ListTile(
                  leading: CircleAvatar(child: Text((c?.label ?? '?').characters.first.toUpperCase())),
                  title: Row(children: [
                    Flexible(child: Text(c?.label ?? peerId.substring(0, 8), overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 6),
                    if (c != null) TrustBadge(c.status),
                  ]),
                  subtitle: Text(
                    last == null
                        ? '@${c?.username ?? ''}'
                        : last.status == MessageStatus.rejected
                            ? 'Mensaje rechazado'
                            : last.body,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => _openChat(peerId),
                );
              },
            ),
    );
  }
}
