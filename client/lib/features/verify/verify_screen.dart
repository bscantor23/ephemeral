import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/crypto/safety_number.dart';
import '../../services/messaging_service.dart';
import '../../services/models.dart';
import '../contacts/trust_badge.dart';

/// Número de seguridad del contacto (sección 7 de PROTOCOL.md).
///
/// Los dos usuarios deben ver el mismo número. Se compara en persona, leyendo
/// el QR o pegando el número que el otro envió por un canal distinto.
class VerifyScreen extends StatefulWidget {
  const VerifyScreen({super.key, required this.peerId});

  final String peerId;

  @override
  State<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends State<VerifyScreen> {
  final _compare = TextEditingController();
  List<String>? _groups;
  bool? _matches;

  @override
  void initState() {
    super.initState();
    _compute();
  }

  @override
  void dispose() {
    _compare.dispose();
    super.dispose();
  }

  Future<void> _compute() async {
    final groups = await context.read<MessagingService>().safetyNumberWith(widget.peerId);
    if (mounted) setState(() => _groups = groups);
  }

  void _check() {
    final input = _compare.text;
    setState(() => _matches = parseSafetyNumber(input) == null ? null : safetyNumberMatches(_groups!, input));
    if (parseSafetyNumber(input) == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('El texto no tiene el formato de un número de seguridad (60 dígitos)')),
      );
    }
  }

  Future<void> _acceptNewKey() async {
    final messaging = context.read<MessagingService>();
    await messaging.acceptNewIdentity(widget.peerId);
    setState(() {
      _groups = null;
      _matches = null;
    });
    await _compute();
  }

  @override
  Widget build(BuildContext context) {
    final messaging = context.watch<MessagingService>();
    final contact = messaging.contact(widget.peerId)!;
    final theme = Theme.of(context);
    final groups = _groups;

    return Scaffold(
      appBar: AppBar(title: const Text('Número de seguridad')),
      body: groups == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Center(child: TrustBadge(contact.status, showLabel: true)),
                const SizedBox(height: 12),
                Text(
                  'Compara este número con el que ve ${contact.label} en su dispositivo. Si coinciden, '
                  'nadie se interpuso entre ustedes, ni siquiera el servidor.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
                if (contact.status == TrustStatus.changed) ...[
                  const SizedBox(height: 16),
                  Card(
                    color: Colors.red.shade900,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(children: [
                        const Text(
                          'La clave de identidad de este contacto cambió, así que el número también. '
                          'Antes de aceptarla, confírmala con él por otro canal.',
                          style: TextStyle(color: Colors.white),
                        ),
                        TextButton(
                          onPressed: _acceptNewKey,
                          child: const Text('Aceptar nueva clave', style: TextStyle(color: Colors.white)),
                        ),
                      ]),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Center(
                  child: Container(
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                    child: QrImageView(
                      data: safetyNumberQrPayload(groups),
                      size: 220,
                      backgroundColor: Colors.white,
                      semanticsLabel: 'Código QR del número de seguridad',
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                _NumberGrid(groups),
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copiar número'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: groups.join(' ')));
                      ScaffoldMessenger.of(context)
                          .showSnackBar(const SnackBar(content: Text('Número copiado')));
                    },
                  ),
                ),
                const Divider(height: 32),
                Text('Comparar con el número del contacto', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                TextField(
                  controller: _compare,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'Pega aquí el número que te envió',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() => _matches = null),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton(onPressed: _check, child: const Text('Comparar')),
                ),
                if (_matches != null)
                  ListTile(
                    leading: Icon(_matches! ? Icons.check_circle : Icons.cancel,
                        color: _matches! ? Colors.greenAccent : Colors.redAccent),
                    title: Text(_matches! ? 'Los números coinciden' : 'Los números NO coinciden'),
                    subtitle: Text(_matches!
                        ? 'Puedes marcar el contacto como verificado.'
                        : 'No marques este contacto como verificado: alguien pudo cambiar las claves.'),
                  ),
                const SizedBox(height: 16),
                if (contact.status != TrustStatus.changed)
                  contact.status == TrustStatus.verified
                      ? OutlinedButton.icon(
                          icon: const Icon(Icons.remove_moderator_outlined),
                          label: const Text('Quitar verificación'),
                          onPressed: () => messaging.markVerified(widget.peerId, verified: false),
                        )
                      : FilledButton.icon(
                          icon: const Icon(Icons.verified_user),
                          label: const Text('Marcar como verificado'),
                          onPressed: _matches == false ? null : () => messaging.markVerified(widget.peerId),
                        ),
              ],
            ),
    );
  }
}

class _NumberGrid extends StatelessWidget {
  const _NumberGrid(this.groups);

  final List<String> groups;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleLarge?.copyWith(
          fontFamily: 'monospace',
          letterSpacing: 2,
        );
    return Center(
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 20,
        runSpacing: 10,
        children: [
          for (var i = 0; i < groups.length; i += 4)
            SizedBox(
              width: double.infinity,
              child: Text(groups.sublist(i, i + 4).join('   '), textAlign: TextAlign.center, style: style),
            ),
        ],
      ),
    );
  }
}
