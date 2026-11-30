import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/net/ws_client.dart';
import '../../services/account_service.dart';
import '../../services/messaging_service.dart';
import '../../services/models.dart';
import '../chat/chat_screen.dart';
import '../common/format.dart';
import '../contacts/directory_screen.dart';
import '../contacts/trust_badge.dart';
import '../settings/settings_screen.dart';

/// En pantallas anchas la lista y el chat se muestran lado a lado.
const _twoPaneWidth = 900.0;

/// Conversaciones. En web de escritorio usa dos paneles; en móvil, navegación.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final MessagingService _messaging;
  String? _selected;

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

  bool get _wide => MediaQuery.sizeOf(context).width >= _twoPaneWidth;

  void _openChat(String peerId) {
    if (_wide) {
      setState(() => _selected = peerId);
    } else {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(peerId: peerId)));
    }
  }

  Future<void> _newChat() async {
    final peerId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const DirectoryScreen()),
    );
    if (peerId != null && mounted) _openChat(peerId);
  }

  @override
  Widget build(BuildContext context) {
    final list = _ConversationList(selected: _wide ? _selected : null, onOpen: _openChat, onNewChat: _newChat);
    if (!_wide) return list;

    return Row(children: [
      SizedBox(width: 380, child: list),
      const VerticalDivider(width: 1),
      Expanded(
        child: _selected == null
            ? const _EmptyChatPane()
            : ChatScreen(key: ValueKey(_selected), peerId: _selected!),
      ),
    ]);
  }
}

class _ConversationList extends StatelessWidget {
  const _ConversationList({required this.selected, required this.onOpen, required this.onNewChat});

  final String? selected;
  final void Function(String peerId) onOpen;
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final account = context.read<AccountService>();
    final messaging = context.watch<MessagingService>();
    final ws = context.read<WsClient>();
    final theme = Theme.of(context);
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
        onPressed: onNewChat,
        icon: const Icon(Icons.edit),
        label: const Text('Nuevo chat'),
      ),
      body: peers.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.forum_outlined, size: 56, color: theme.colorScheme.outline),
                  const SizedBox(height: 12),
                  const Text('Aún no hay conversaciones'),
                  const SizedBox(height: 4),
                  Text('Usa "Nuevo chat" para buscar a alguien en el directorio.',
                      textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                ]),
              ),
            )
          : ListView.separated(
              itemCount: peers.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
              itemBuilder: (_, i) {
                final peerId = peers[i];
                final c = messaging.contact(peerId);
                final last = messaging.messagesWith(peerId).lastOrNull;
                final unread = messaging.unreadCount(peerId);
                final preview = last == null
                    ? '@${c?.username ?? ''}'
                    : last.status == MessageStatus.rejected
                        ? 'Mensaje rechazado'
                        : '${last.direction == MessageDirection.outgoing ? 'Tú: ' : ''}${last.body}';
                return ListTile(
                  selected: peerId == selected,
                  leading: CircleAvatar(child: Text((c?.label ?? '?').characters.first.toUpperCase())),
                  title: Row(children: [
                    Flexible(child: Text(c?.label ?? peerId.substring(0, 8), overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 6),
                    if (c != null) TrustBadge(c.status),
                  ]),
                  subtitle: Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: last?.status == MessageStatus.rejected ? const TextStyle(color: Colors.redAccent) : null,
                  ),
                  trailing: last == null
                      ? null
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(formatListTime(context, last.sentAt), style: theme.textTheme.labelSmall),
                            const SizedBox(height: 4),
                            if (unread > 0)
                              Badge(label: Text('$unread'), backgroundColor: theme.colorScheme.primary),
                          ],
                        ),
                  onTap: () => onOpen(peerId),
                );
              },
            ),
    );
  }
}

class _EmptyChatPane extends StatelessWidget {
  const _EmptyChatPane();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.lock_outline_rounded, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text('Ephemeral', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text('Elige una conversación. Los mensajes se cifran en este dispositivo.',
              style: theme.textTheme.bodySmall),
        ]),
      ),
    );
  }
}
