import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/crypto/encoding.dart';
import '../../core/storage/vault.dart';
import '../../services/account_service.dart';
import '../../services/messaging_service.dart';

/// Datos de la cuenta, claves publicadas y cierre de sesión.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _spk;

  @override
  void initState() {
    super.initState();
    _loadSpk();
  }

  Future<void> _loadSpk() async {
    final spk = await context.read<AccountService>().vault.getMap(VaultStore.keys, 'spk_current');
    if (mounted) setState(() => _spk = spk);
  }

  Future<void> _rotate() async {
    await context.read<AccountService>().rotateSignedPrekey();
    await _loadSpk();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Signed prekey renovada')));
    }
  }

  Future<void> _logout() async {
    final messaging = context.read<MessagingService>();
    final account = context.read<AccountService>();
    Navigator.of(context).popUntil((r) => r.isFirst);
    await messaging.stop();
    await account.logout();
  }

  @override
  Widget build(BuildContext context) {
    final account = context.watch<AccountService>();
    if (!account.isLoggedIn) return const SizedBox.shrink();
    final theme = Theme.of(context);
    String short(List<int> raw) => '${b64urlEncode(raw).substring(0, 20)}…';

    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: ListView(
        padding: const EdgeInsets.all(8),
        children: [
          ListTile(
            leading: const Icon(Icons.person),
            title: Text(account.profile.displayName.isEmpty ? '@${account.profile.username}' : account.profile.displayName),
            subtitle: Text('@${account.profile.username}'),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text('Claves públicas', style: theme.textTheme.titleSmall),
          ),
          ListTile(
            leading: const Icon(Icons.fingerprint),
            title: const Text('Identidad (firma ECDSA P-256)'),
            subtitle: Text(short(account.identity.signPublicRaw)),
          ),
          ListTile(
            leading: const Icon(Icons.key),
            title: const Text('Identidad (acuerdo ECDH P-256)'),
            subtitle: Text(short(account.identity.dhPublicRaw)),
          ),
          ListTile(
            leading: const Icon(Icons.vpn_key_outlined),
            title: const Text('Signed prekey vigente'),
            subtitle: Text(_spk == null ? '…' : 'Vence ${DateTime.parse(_spk!['expires_at'] as String).toLocal()}'),
            trailing: IconButton(onPressed: _rotate, icon: const Icon(Icons.autorenew), tooltip: 'Renovar ahora'),
          ),
          if (account.tokenExpiresAt != null)
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('La sesión expira'),
              subtitle: Text(account.tokenExpiresAt!.toLocal().toString()),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Cerrar sesión'),
            onTap: _logout,
          ),
        ],
      ),
    );
  }
}
