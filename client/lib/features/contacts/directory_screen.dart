import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/crypto/errors.dart';
import '../../core/net/api_client.dart';
import '../../services/messaging_service.dart';

/// Búsqueda en el directorio del servidor. Devuelve el id del contacto elegido.
class DirectoryScreen extends StatefulWidget {
  const DirectoryScreen({super.key});

  @override
  State<DirectoryScreen> createState() => _DirectoryScreenState();
}

class _DirectoryScreenState extends State<DirectoryScreen> {
  final _query = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await context.read<MessagingService>().searchDirectory(q.trim());
      if (mounted) setState(() => _results = r);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _select(Map<String, dynamic> user) async {
    try {
      await context.read<MessagingService>().addContact(user);
      if (mounted) Navigator.of(context).pop(user['id'] as String);
    } on InvalidSignatureException {
      _alert(
        'Claves no auténticas',
        'Las claves que entregó el servidor para @${user['username']} no están firmadas por su '
            'identidad. Puede ser un intento de suplantación (MITM). No se inició la conversación.',
      );
    } on ApiException catch (e) {
      _alert('No se pudo agregar', e.isNotFound ? 'El usuario no tiene claves publicadas todavía.' : e.userMessage);
    }
  }

  void _alert(String title, String body) => showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          icon: const Icon(Icons.gpp_bad, color: Colors.redAccent),
          title: Text(title),
          content: Text(body),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Entendido'))],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nuevo chat')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _query,
            autofocus: true,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Buscar por usuario o nombre'),
            onChanged: (q) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 300), () => _search(q));
            },
          ),
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
        Expanded(
          child: ListView.builder(
            itemCount: _results.length,
            itemBuilder: (_, i) {
              final u = _results[i];
              final name = (u['display_name'] as String?)?.isNotEmpty == true ? u['display_name'] as String : '@${u['username']}';
              final hasKeys = u['has_active_prekey'] == true;
              return ListTile(
                leading: CircleAvatar(child: Text(name.characters.first.toUpperCase())),
                title: Text(name),
                subtitle: Text(hasKeys ? '@${u['username']}' : '@${u['username']} · sin claves publicadas'),
                enabled: hasKeys,
                onTap: () => _select(u),
              );
            },
          ),
        ),
      ]),
    );
  }
}
