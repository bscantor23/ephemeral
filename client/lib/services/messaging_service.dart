import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/encoding.dart';
import '../core/crypto/errors.dart';
import '../core/crypto/identity_keys.dart';
import '../core/crypto/safety_number.dart';
import '../core/crypto/session.dart';
import '../core/net/api_client.dart';
import '../core/net/ws_client.dart';
import '../core/storage/vault.dart';
import 'account_service.dart';
import 'models.dart';

/// Texto para la interfaz según el motivo de rechazo de un mensaje.
String describeProtocolError(ProtocolException e) => switch (e) {
      InvalidSignatureException() => 'Firma inválida en las claves del remitente (posible suplantación)',
      IdentityChangedException() => 'La clave de identidad del contacto cambió',
      TamperedMessageException() => 'Mensaje alterado: la etiqueta de autenticación no coincide',
      ReplayException() => 'Mensaje repetido (replay) descartado',
      InvalidMessageException() => 'Mensaje inválido: ${e.message}',
    };

/// Envío y recepción de mensajes cifrados (secciones 3 a 6 de PROTOCOL.md).
class MessagingService extends ChangeNotifier {
  MessagingService({required this.account, required this.ws});

  final AccountService account;
  final WsClient ws;
  final _uuid = const Uuid();

  final Map<String, Contact> _contacts = {};
  final Map<String, List<ChatMessage>> _conversations = {};

  /// Cantidad de mensajes entrantes ya vistos por conversación.
  final Map<String, int> _readCounts = {};
  StreamSubscription? _wsSub;

  /// Las operaciones que tocan el estado de las cadenas se hacen de a una para
  /// que el WebSocket y la sincronización de pendientes no se pisen.
  Future<void> _queue = Future.value();

  ApiClient get _api => account.api;
  Vault get _vault => account.vault;
  String get _myId => account.profile.id;

  Map<String, Contact> get contacts => Map.unmodifiable(_contacts);

  Contact? contact(String userId) => _contacts[userId];

  List<ChatMessage> messagesWith(String peerId) => List.unmodifiable(_conversations[peerId] ?? const []);

  /// Conversaciones ordenadas por el último mensaje.
  List<String> get conversationPeers {
    final peers = {..._conversations.keys, ..._contacts.keys}.toList();
    DateTime last(String p) => _conversations[p]?.lastOrNull?.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    peers.sort((a, b) => last(b).compareTo(last(a)));
    return peers;
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  // ---------------------------------------------------------------- ciclo de vida

  /// Carga contactos e historial del almacén y conecta el WebSocket.
  Future<void> start() async {
    await load();
    _wsSub = ws.messages.listen((data) => handleIncoming(data).catchError((_) {}));
    ws.onConnected = syncPending;
    ws.connect(account.token!);
  }

  /// Carga contactos e historial del almacén local.
  Future<void> load() async {
    _contacts.clear();
    _conversations.clear();
    for (final v in (await _vault.all(VaultStore.contacts)).values) {
      final c = Contact.fromJson(Map<String, dynamic>.from(v as Map));
      _contacts[c.userId] = c;
    }
    for (final v in (await _vault.all(VaultStore.messages)).values) {
      final m = ChatMessage.fromJson(Map<String, dynamic>.from(v as Map));
      (_conversations[m.peerId] ??= []).add(m);
    }
    for (final list in _conversations.values) {
      list.sort((a, b) => a.sentAt.compareTo(b.sentAt));
    }
    _readCounts.clear();
    for (final e in (await _vault.all(VaultStore.sessions)).entries) {
      if (e.key.startsWith('read:')) _readCounts[e.key.substring(5)] = e.value as int;
    }
    notifyListeners();
  }

  int _incomingCount(String peerId) =>
      (_conversations[peerId] ?? const []).where((m) => m.direction == MessageDirection.incoming).length;

  /// Mensajes recibidos que el usuario aún no ha visto.
  int unreadCount(String peerId) {
    final incoming = _incomingCount(peerId);
    return (incoming - (_readCounts[peerId] ?? 0)).clamp(0, incoming);
  }

  /// Marca como vistos los mensajes de una conversación.
  Future<void> markRead(String peerId) async {
    if (!account.isLoggedIn) return;
    final incoming = _incomingCount(peerId);
    if (_readCounts[peerId] == incoming) return;
    _readCounts[peerId] = incoming;
    await _vault.put(VaultStore.sessions, 'read:$peerId', incoming);
    notifyListeners();
  }

  Future<void> stop() async {
    await _wsSub?.cancel();
    _wsSub = null;
    ws.onConnected = null;
    await ws.disconnect();
    _contacts.clear();
    _conversations.clear();
    _readCounts.clear();
  }

  // ---------------------------------------------------------------- contactos

  /// Busca usuarios en el directorio del servidor (sin incluirse a uno mismo).
  Future<List<Map<String, dynamic>>> searchDirectory(String query) async {
    final res = await _api.listUsers(search: query);
    return (res['users'] as List).cast<Map<String, dynamic>>().where((u) => u['id'] != _myId).toList();
  }

  /// Aplica TOFU: la primera clave se guarda como no verificada; si después
  /// llega otra distinta, el contacto queda en estado `changed`.
  Future<Contact> _trust(RemoteIdentity identity, {String? username, String? displayName}) async {
    final signPub = b64urlEncode(identity.signPublicRaw);
    final dhPub = b64urlEncode(identity.dhPublicRaw);
    var c = _contacts[identity.userId];
    if (c == null) {
      c = Contact(
        userId: identity.userId,
        username: username ?? identity.userId.substring(0, 8),
        displayName: displayName ?? '',
        identitySignPub: signPub,
        identityDhPub: dhPub,
      );
    } else {
      if (username != null) c.username = username;
      if (displayName != null) c.displayName = displayName;
      if (c.identitySignPub != signPub || c.identityDhPub != dhPub) {
        c.previousSignPub = c.identitySignPub;
        c.identitySignPub = signPub;
        c.identityDhPub = dhPub;
        c.status = TrustStatus.changed;
        // La sesión de envío se estableció con la identidad anterior.
        await _vault.delete(VaultStore.sessions, 'out:${c.userId}');
      }
    }
    _contacts[c.userId] = c;
    await _vault.put(VaultStore.contacts, c.userId, c.toJson());
    notifyListeners();
    return c;
  }

  /// Agrega un contacto desde el directorio. Descarga y verifica su bundle.
  Future<Contact> addContact(Map<String, dynamic> profile) async {
    final bundle = await verifyBundle(await _api.getBundle(profile['id'] as String));
    return _trust(bundle.identity,
        username: profile['username'] as String?, displayName: profile['display_name'] as String?);
  }

  /// El usuario acepta la nueva clave de un contacto (vuelve a no verificado).
  Future<void> acceptNewIdentity(String peerId) async {
    final c = _contacts[peerId]!;
    c.status = TrustStatus.unverified;
    c.previousSignPub = null;
    await _vault.put(VaultStore.contacts, c.userId, c.toJson());
    notifyListeners();
  }

  /// Safety number entre el usuario local y el contacto, con la clave de
  /// identidad que se tiene guardada para él.
  Future<List<String>> safetyNumberWith(String peerId) {
    final c = _contacts[peerId]!;
    return computeSafetyNumber(account.identity.signPublicRaw, b64urlDecode(c.identitySignPub));
  }

  Future<void> markVerified(String peerId, {bool verified = true}) async {
    final c = _contacts[peerId]!;
    if (c.status == TrustStatus.changed) return;
    c.status = verified ? TrustStatus.verified : TrustStatus.unverified;
    await _vault.put(VaultStore.contacts, c.userId, c.toJson());
    notifyListeners();
  }

  // ---------------------------------------------------------------- envío

  Future<OutboundSession> _outboundFor(Contact contact) async {
    final stored = await _vault.getMap(VaultStore.sessions, 'out:${contact.userId}');
    if (stored != null) return OutboundSession.fromJson(stored);

    // Sesión nueva: X3DH con el bundle actual, verificado y comparado con TOFU.
    final bundle = await verifyBundle(await _api.getBundle(contact.userId));
    final trusted = await _trust(bundle.identity);
    if (trusted.status == TrustStatus.changed) {
      throw const IdentityChangedException('La clave de identidad del contacto cambió');
    }
    return OutboundSession.start(
      me: account.identity,
      myId: _myId,
      peer: bundle,
      chatSessionId: _uuid.v4(),
    );
  }

  /// Cifra y envía un mensaje. Lanza [ProtocolException] si las claves del
  /// contacto no son válidas o cambiaron.
  Future<ChatMessage> send(String peerId, String text) => _serial(() async {
        final contact = _contacts[peerId];
        if (contact == null) throw const InvalidMessageException('Contacto desconocido');
        if (contact.status == TrustStatus.changed) {
          throw const IdentityChangedException('La clave de identidad del contacto cambió');
        }

        final session = await _outboundFor(contact);
        final plain = PlainMessage(text, DateTime.now().toUtc());
        final wire = await session.encrypt(plain);
        // El estado se guarda antes de enviar: una clave nunca se reutiliza.
        await _vault.put(VaultStore.sessions, 'out:$peerId', session.toJson());

        final msg = ChatMessage(
          localId: _uuid.v4(),
          peerId: peerId,
          direction: MessageDirection.outgoing,
          body: text,
          sentAt: plain.sentAt,
          status: MessageStatus.sending,
          msgNum: wire.msgNum,
        );
        await _saveMessage(msg);

        try {
          final res = await _api.sendMessage(wire.toSendJson());
          msg.serverId = res['id'] as String;
          msg.status = MessageStatus.sent;
        } on ApiException catch (e) {
          msg.status = MessageStatus.failed;
          msg.reason = e.userMessage;
        }
        await _saveMessage(msg);
        return msg;
      });

  // ---------------------------------------------------------------- recepción

  /// Pide al servidor los mensajes que llegaron mientras no había conexión.
  Future<void> syncPending() async {
    final pending = await _api.pendingMessages();
    pending.sort((a, b) => (a['created_at'] as String).compareTo(b['created_at'] as String));
    for (final m in pending) {
      try {
        await handleIncoming(m);
      } on ApiException {
        // Error de red: se reintenta en la próxima sincronización.
      }
    }
  }

  /// Procesa un mensaje entrante (del WebSocket o de pendientes).
  Future<void> handleIncoming(Map<String, dynamic> data) => _serial(() async {
        final serverId = data['id'] as String;
        if (await _vault.get(VaultStore.seen, serverId) != null) {
          // Ya procesado (llegó por WS y por pendientes): solo se confirma.
          await _api.ack(serverId);
          return;
        }
        final wire = WireMessage.fromJson(data);
        if (wire.recipientId != _myId) return;

        try {
          final plain = await _decrypt(wire);
          await _saveMessage(ChatMessage(
            localId: _uuid.v4(),
            peerId: wire.senderId,
            direction: MessageDirection.incoming,
            body: plain.body,
            sentAt: plain.sentAt,
            status: MessageStatus.received,
            serverId: serverId,
            msgNum: wire.msgNum,
          ));
        } on ProtocolException catch (e) {
          // El mensaje se rechaza pero queda registrado para que el usuario lo vea.
          await _saveMessage(ChatMessage(
            localId: _uuid.v4(),
            peerId: wire.senderId,
            direction: MessageDirection.incoming,
            body: '',
            sentAt: DateTime.now().toUtc(),
            status: MessageStatus.rejected,
            serverId: serverId,
            msgNum: wire.msgNum,
            reason: describeProtocolError(e),
          ));
        }
        // Errores de red (ApiException) no llegan aquí: el mensaje queda
        // pendiente en el servidor y se procesa en la próxima sincronización.
        await _vault.put(VaultStore.seen, serverId, true);
        await _api.ack(serverId);
      });

  Future<PlainMessage> _decrypt(WireMessage wire) async {
    final key = 'in:${wire.chatSessionId}';
    final stored = await _vault.getMap(VaultStore.sessions, key);
    InboundSession session;
    if (stored != null) {
      session = InboundSession.fromJson(stored);
    } else {
      // Cualquier mensaje con cabecera X3DH puede crear la sesión: si el primero
      // se perdió o fue alterado, la conversación no queda bloqueada.
      if (wire.ephemeralPub == null || wire.signedPrekeyId == null) {
        throw const InvalidMessageException('no existe la sesión de este mensaje');
      }
      final bundle = await _api.getBundle(wire.senderId);
      final identity = await verifyIdentity(
        userId: wire.senderId,
        identitySignPub: bundle['identity_sign_pub'] as String,
        identityDhPub: bundle['identity_dh_pub'] as String,
        identityDhSig: bundle['identity_dh_sig'] as String,
      );
      if (_contacts[wire.senderId] == null) {
        final profile = await _api.getUser(wire.senderId);
        await _trust(identity,
            username: profile['username'] as String?, displayName: profile['display_name'] as String?);
      } else {
        await _trust(identity);
      }
      final spk = await account.signedPrekeyById(wire.signedPrekeyId!);
      if (spk == null) throw const InvalidMessageException('signed prekey desconocida');
      session = await InboundSession.accept(
        me: account.identity,
        myId: _myId,
        mySignedPrekey: spk,
        peer: identity,
        first: wire,
      );
    }
    final plain = await session.decrypt(wire);
    // Solo se guarda el estado nuevo si el mensaje era auténtico.
    await _vault.put(VaultStore.sessions, key, session.toJson());
    return plain;
  }

  Future<void> _saveMessage(ChatMessage m) async {
    await _vault.put(VaultStore.messages, m.localId, m.toJson());
    final list = _conversations[m.peerId] ??= [];
    if (!list.contains(m)) {
      list.add(m);
      list.sort((a, b) => a.sentAt.compareTo(b.sentAt));
    }
    notifyListeners();
  }
}
