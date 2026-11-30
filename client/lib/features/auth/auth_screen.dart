import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/net/api_client.dart';
import '../../core/storage/vault.dart';
import '../../services/account_service.dart';

final _usernamePattern = RegExp(r'^[a-zA-Z0-9_]{3,32}$');

String describeAuthError(Object e) => switch (e) {
      ApiException() => e.userMessage,
      WrongPasswordException() => 'Contraseña incorrecta',
      VaultNotFoundException() =>
        'Esta cuenta no tiene claves en este navegador. Las claves privadas solo existen en el '
            'dispositivo donde se creó la cuenta.',
      ServerIdentityMismatchException() =>
        'ALERTA: el servidor devolvió claves de identidad que no son las tuyas. No se inició sesión.',
      _ => 'Error inesperado: $e',
    };

/// Inicio de sesión y registro.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _displayName = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _registering = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_username, _displayName, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final account = context.read<AccountService>();
    try {
      if (_registering) {
        await account.register(
          username: _username.text,
          displayName: _displayName.text.trim(),
          password: _password.text,
        );
      } else {
        await account.login(username: _username.text, password: _password.text);
      }
    } catch (e) {
      if (mounted) setState(() => _error = describeAuthError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final expired = context.watch<AccountService>().sessionExpired;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.lock_outline_rounded, size: 64, color: theme.colorScheme.primary),
                  const SizedBox(height: 12),
                  Text('Ephemeral', textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
                  Text('Mensajería cifrada de extremo a extremo',
                      textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 24),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Iniciar sesión')),
                      ButtonSegment(value: true, label: Text('Crear cuenta')),
                    ],
                    selected: {_registering},
                    onSelectionChanged: _busy ? null : (s) => setState(() => _registering = s.first),
                  ),
                  const SizedBox(height: 16),
                  if (expired && !_registering)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('La sesión expiró. Vuelve a iniciar sesión.'),
                    ),
                  TextFormField(
                    controller: _username,
                    decoration: const InputDecoration(labelText: 'Usuario', prefixText: '@'),
                    autofillHints: const [AutofillHints.username],
                    validator: (v) => _usernamePattern.hasMatch(v?.trim() ?? '')
                        ? null
                        : '3 a 32 letras, números o guion bajo',
                  ),
                  if (_registering) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _displayName,
                      decoration: const InputDecoration(labelText: 'Nombre visible'),
                      maxLength: 64,
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Contraseña'),
                    autofillHints: const [AutofillHints.password],
                    validator: (v) => (v?.length ?? 0) >= 8 ? null : 'Mínimo 8 caracteres',
                    onFieldSubmitted: (_) => _registering ? null : _submit(),
                  ),
                  if (_registering) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _confirm,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: 'Confirmar contraseña'),
                      validator: (v) => v == _password.text ? null : 'Las contraseñas no coinciden',
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Las claves se generan en este dispositivo y se guardan cifradas con tu contraseña. '
                      'Si la olvidas no se pueden recuperar.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  if (_busy)
                    ValueListenableBuilder<String?>(
                      valueListenable: context.read<AccountService>().progress,
                      builder: (_, step, __) => step == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(step, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                            ),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(_registering ? 'Crear cuenta' : 'Entrar'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
