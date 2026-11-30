import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/crypto/encoding.dart';
import '../../core/net/ws_client.dart';
import '../../core/storage/vault.dart';
import '../../services/account_service.dart';

/// Pantalla temporal de la F2: muestra la sesión, las claves publicadas y el
/// estado del WebSocket. La reemplazan los contactos y el chat en la F3.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Map<String, dynamic>? _spk;

  @override
  void initState() {
    super.initState();
    final account = context.read<AccountService>();
    context.read<WsClient>().connect(account.token!);
    _loadSpk();
  }

  Future<void> _loadSpk() async {
    final spk = await context.read<AccountService>().vault.getMap(VaultStore.keys, 'spk_current');
    if (mounted) setState(() => _spk = spk);
  }

  Future<void> _logout() async {
    final ws = context.read<WsClient>();
    final account = context.read<AccountService>();
    await ws.disconnect();
    await account.logout();
  }

  Future<void> _rotate() async {
    await context.read<AccountService>().rotateSignedPrekey();
    await _loadSpk();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Signed prekey renovada')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = context.watch<AccountService>();
    final ws = context.read<WsClient>();
    final theme = Theme.of(context);
    String short(List<int> raw) => b64urlEncode(raw).substring(0, 16);

    return Scaffold(
      appBar: AppBar(
        title: Text('@${account.profile.username}'),
        actions: [
          StreamBuilder<WsStatus>(
            stream: ws.statusChanges,
            initialData: ws.status,
            builder: (_, s) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Icon(
                Icons.circle,
                size: 12,
                color: s.data == WsStatus.connected ? Colors.greenAccent : Colors.orangeAccent,
              ),
            ),
          ),
          IconButton(onPressed: _logout, icon: const Icon(Icons.logout), tooltip: 'Cerrar sesión'),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(account.profile.displayName, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 16),
          ListTile(
            leading: const Icon(Icons.fingerprint),
            title: const Text('Clave de identidad (firma)'),
            subtitle: Text('${short(account.identity.signPublicRaw)}…'),
          ),
          ListTile(
            leading: const Icon(Icons.key),
            title: const Text('Clave de identidad (acuerdo)'),
            subtitle: Text('${short(account.identity.dhPublicRaw)}…'),
          ),
          ListTile(
            leading: const Icon(Icons.vpn_key_outlined),
            title: const Text('Signed prekey vigente'),
            subtitle: Text(_spk == null ? '…' : 'id ${_spk!['id']}\nvence ${_spk!['expires_at']}'),
            isThreeLine: true,
            trailing: IconButton(onPressed: _rotate, icon: const Icon(Icons.autorenew), tooltip: 'Renovar'),
          ),
          if (account.tokenExpiresAt != null)
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('La sesión expira'),
              subtitle: Text(account.tokenExpiresAt!.toLocal().toString()),
            ),
        ],
      ),
    );
  }
}
