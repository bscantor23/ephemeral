import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/crypto/errors.dart';
import '../../core/net/api_client.dart';
import '../../services/messaging_service.dart';
import '../../services/models.dart';
import '../common/format.dart';
import '../contacts/trust_badge.dart';
import '../verify/verify_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.peerId});

  final String peerId;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _refreshContact();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Vuelve a descargar y verificar las claves del contacto al abrir el chat,
  /// para detectar si el servidor las cambió (A1 / A2).
  Future<void> _refreshContact() async {
    final messaging = context.read<MessagingService>();
    final c = messaging.contact(widget.peerId);
    if (c == null) return;
    try {
      await messaging.addContact({'id': c.userId, 'username': c.username, 'display_name': c.displayName});
    } on InvalidSignatureException {
      _showError('Las claves que entregó el servidor para este contacto no tienen una firma válida. '
          'Puede ser un intento de suplantación.');
    } on ApiException {
      // Sin conexión: se usa la información guardada.
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await context.read<MessagingService>().send(widget.peerId, text);
      _input.clear();
    } on IdentityChangedException {
      _showError('La clave de identidad de este contacto cambió. Revisa la alerta antes de enviar.');
    } on InvalidSignatureException {
      _showError('Las claves del contacto no tienen una firma válida. No se envió el mensaje.');
    } on ApiException catch (e) {
      _showError(e.userMessage);
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        // Mantener el foco para seguir escribiendo después de enviar.
        _focus.requestFocus();
      }
    }
  }

  void _openVerify() =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => VerifyScreen(peerId: widget.peerId)));

  void _showError(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), backgroundColor: Colors.red.shade800));
  }

  @override
  Widget build(BuildContext context) {
    final messaging = context.watch<MessagingService>();
    final contact = messaging.contact(widget.peerId);
    final messages = messaging.messagesWith(widget.peerId);
    final changed = contact?.status == TrustStatus.changed;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      // Lo que está en pantalla queda como leído (no hace nada si no hay nuevos).
      if (mounted) messaging.markRead(widget.peerId);
    });

    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(contact?.label ?? 'Contacto'),
          if (contact != null) TrustBadge(contact.status, showLabel: true),
        ]),
        actions: [
          if (contact != null)
            IconButton(
              icon: const Icon(Icons.qr_code_2),
              tooltip: 'Número de seguridad',
              onPressed: _openVerify,
            ),
        ],
      ),
      body: Column(children: [
        if (changed) _IdentityChangedBanner(contact: contact!, onVerify: _openVerify),
        Expanded(
          child: messages.isEmpty
              ? const _EmptyConversation()
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: messages.length,
                  itemBuilder: (_, i) {
                    final m = messages[i];
                    final newDay = i == 0 || !isSameDay(messages[i - 1].sentAt.toLocal(), m.sentAt.toLocal());
                    if (!newDay) return _Bubble(m);
                    return Column(children: [_DayHeader(m.sentAt), _Bubble(m)]);
                  },
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  focusNode: _focus,
                  autofocus: true,
                  enabled: !changed,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  // Sin esto, la acción "enviar" quita el foco y el siguiente mensaje no se escribe.
                  onEditingComplete: () {},
                  decoration: InputDecoration(
                    hintText: changed ? 'Envío bloqueado: la clave cambió' : 'Mensaje cifrado',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              IconButton(
                onPressed: changed || _sending ? null : _send,
                icon: _sending
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _IdentityChangedBanner extends StatelessWidget {
  const _IdentityChangedBanner({required this.contact, required this.onVerify});

  final Contact contact;
  final VoidCallback onVerify;

  @override
  Widget build(BuildContext context) {
    return MaterialBanner(
      backgroundColor: Colors.red.shade900,
      leading: const Icon(Icons.gpp_bad, color: Colors.white),
      content: Text(
        'La clave de identidad de ${contact.label} cambió. Puede que haya reinstalado la app o que '
        'alguien (incluido el servidor) esté intentando suplantarlo. Compara el número de seguridad '
        'por otro canal antes de continuar.',
        style: const TextStyle(color: Colors.white),
      ),
      actions: [
        TextButton(
          onPressed: onVerify,
          child: const Text('Ver número de seguridad', style: TextStyle(color: Colors.white)),
        ),
        TextButton(
          onPressed: () => context.read<MessagingService>().acceptNewIdentity(contact.userId),
          child: const Text('Aceptar nueva clave', style: TextStyle(color: Colors.white)),
        ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.m);

  final ChatMessage m;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mine = m.direction == MessageDirection.outgoing;
    final rejected = m.status == MessageStatus.rejected;
    final time = formatTime(context, m.sentAt);

    final statusIcon = switch (m.status) {
      MessageStatus.sending => Icons.schedule,
      MessageStatus.sent => Icons.check,
      MessageStatus.failed => Icons.error_outline,
      _ => null,
    };

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: rejected
              ? Colors.red.shade900.withOpacity(0.6)
              : mine
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: rejected ? Border.all(color: Colors.redAccent) : null,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (rejected)
            Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.block, size: 16, color: Colors.redAccent),
              const SizedBox(width: 6),
              Flexible(child: Text(m.reason ?? 'Mensaje rechazado')),
            ])
          else
            SelectableText(m.body),
          const SizedBox(height: 2),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text(time, style: Theme.of(context).textTheme.labelSmall),
            if (statusIcon != null) ...[
              const SizedBox(width: 4),
              Icon(statusIcon, size: 12),
            ],
          ]),
          if (m.status == MessageStatus.failed && m.reason != null)
            Text(m.reason!, style: const TextStyle(color: Colors.redAccent, fontSize: 11)),
        ]),
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader(this.day);

  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(formatDayHeader(day), style: theme.textTheme.labelSmall),
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.lock_outline, size: 40, color: theme.colorScheme.primary),
          const SizedBox(height: 8),
          Text(
            'Los mensajes de esta conversación se cifran en tu dispositivo con una clave distinta para '
            'cada mensaje. Ni el servidor puede leerlos.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text('Compara el número de seguridad (ícono QR) para verificar el contacto.',
              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
        ]),
      ),
    );
  }
}
