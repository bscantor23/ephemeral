import 'dart:convert';
import 'dart:typed_data';

import 'aead.dart';
import 'encoding.dart';
import 'errors.dart';
import 'identity_keys.dart';
import 'ratchet.dart';
import 'x3dh.dart';

/// Mensaje en el formato de la API (POST /messages y message.incoming).
class WireMessage {
  WireMessage({
    this.id,
    required this.senderId,
    required this.recipientId,
    required this.chatSessionId,
    required this.msgNum,
    required this.ciphertext,
    this.ephemeralPub,
    this.signedPrekeyId,
    this.protocolVersion = kProtocolVersion,
  });

  final String? id;
  final String senderId;
  final String recipientId;
  final String chatSessionId;
  final int msgNum;
  final String ciphertext;
  final String? ephemeralPub;
  final String? signedPrekeyId;
  final int protocolVersion;

  factory WireMessage.fromJson(Map<String, dynamic> j) => WireMessage(
        id: j['id'] as String?,
        senderId: j['sender_id'] as String,
        recipientId: j['recipient_id'] as String,
        chatSessionId: j['chat_session_id'] as String,
        msgNum: j['msg_num'] as int,
        ciphertext: j['ciphertext'] as String,
        ephemeralPub: j['ephemeral_pub'] as String?,
        signedPrekeyId: j['signed_prekey_id'] as String?,
        protocolVersion: (j['protocol_version'] as int?) ?? kProtocolVersion,
      );

  /// Cuerpo de POST /messages.
  Map<String, dynamic> toSendJson() => {
        'recipient_id': recipientId,
        'chat_session_id': chatSessionId,
        'msg_num': msgNum,
        'ciphertext': ciphertext,
        'ephemeral_pub': ephemeralPub,
        'signed_prekey_id': signedPrekeyId,
        'protocol_version': protocolVersion,
      };

  WireMessage copyWith({String? ciphertext, int? msgNum}) => WireMessage(
        id: id,
        senderId: senderId,
        recipientId: recipientId,
        chatSessionId: chatSessionId,
        msgNum: msgNum ?? this.msgNum,
        ciphertext: ciphertext ?? this.ciphertext,
        ephemeralPub: ephemeralPub,
        signedPrekeyId: signedPrekeyId,
        protocolVersion: protocolVersion,
      );
}

/// Contenido en claro de un mensaje.
class PlainMessage {
  PlainMessage(this.body, this.sentAt);

  final String body;
  final DateTime sentAt;

  Uint8List encode() =>
      utf8Bytes(jsonEncode({'body': body, 'sent_at': sentAt.toUtc().toIso8601String()}));

  static PlainMessage decode(Uint8List data) {
    final j = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    return PlainMessage(j['body'] as String, DateTime.parse(j['sent_at'] as String));
  }
}

/// Sesión de envío (A -> B).
class OutboundSession {
  OutboundSession({
    required this.chatSessionId,
    required this.myId,
    required this.peerId,
    required this.chain,
    this.ephemeralPub,
    this.signedPrekeyId,
  });

  final String chatSessionId;
  final String myId;
  final String peerId;
  final ChainState chain;

  /// Cabecera X3DH. Se envía en todos los mensajes de la sesión para que el
  /// receptor pueda crearla aunque el primer mensaje se pierda o sea alterado.
  final String? ephemeralPub;
  final String? signedPrekeyId;

  static Future<OutboundSession> start({
    required IdentityKeys me,
    required String myId,
    required VerifiedBundle peer,
    required String chatSessionId,
  }) async {
    final init = await x3dhInitiate(me, peer);
    final chain = ChainState.fromSessionKey(init.sessionKey);
    wipe(init.sessionKey);
    return OutboundSession(
      chatSessionId: chatSessionId,
      myId: myId,
      peerId: peer.identity.userId,
      chain: chain,
      ephemeralPub: b64urlEncode(init.ephemeralPublicRaw),
      signedPrekeyId: peer.signedPrekeyId,
    );
  }

  Future<WireMessage> encrypt(PlainMessage message) async {
    final (n, mk) = await chain.nextSendingKey();
    final aad = buildAad(senderId: myId, recipientId: peerId, msgNum: n, chatSessionId: chatSessionId);
    final ct = await encryptWithMessageKey(mk, message.encode(), aad);
    return WireMessage(
      senderId: myId,
      recipientId: peerId,
      chatSessionId: chatSessionId,
      msgNum: n,
      ciphertext: b64urlEncode(ct),
      ephemeralPub: ephemeralPub,
      signedPrekeyId: signedPrekeyId,
    );
  }

  Map<String, dynamic> toJson() => {
        'chat_session_id': chatSessionId,
        'my_id': myId,
        'peer_id': peerId,
        'chain': chain.toJson(),
        'ephemeral_pub': ephemeralPub,
        'signed_prekey_id': signedPrekeyId,
      };

  static OutboundSession fromJson(Map<String, dynamic> j) => OutboundSession(
        chatSessionId: j['chat_session_id'] as String,
        myId: j['my_id'] as String,
        peerId: j['peer_id'] as String,
        chain: ChainState.fromJson(Map<String, dynamic>.from(j['chain'] as Map)),
        ephemeralPub: j['ephemeral_pub'] as String?,
        signedPrekeyId: j['signed_prekey_id'] as String?,
      );
}

/// Sesión de recepción (B recibe de A).
class InboundSession {
  InboundSession({
    required this.chatSessionId,
    required this.myId,
    required this.peerId,
    required this.chain,
  });

  final String chatSessionId;
  final String myId;
  final String peerId;
  ChainState chain;

  /// Crea la sesión a partir del primer mensaje que llegue con cabecera X3DH.
  static Future<InboundSession> accept({
    required IdentityKeys me,
    required String myId,
    required SignedPrekey mySignedPrekey,
    required RemoteIdentity peer,
    required WireMessage first,
  }) async {
    if (first.ephemeralPub == null) {
      throw const InvalidMessageException('El primer mensaje no trae clave efímera');
    }
    if (first.senderId != peer.userId) {
      throw const InvalidMessageException('El remitente no coincide con la identidad verificada');
    }
    final sk = await x3dhRespond(
      me: me,
      mySignedPrekey: mySignedPrekey,
      peer: peer,
      ephemeralPublicRaw: b64urlDecode(first.ephemeralPub!),
    );
    final chain = ChainState.fromSessionKey(sk);
    wipe(sk);
    return InboundSession(chatSessionId: first.chatSessionId, myId: myId, peerId: peer.userId, chain: chain);
  }

  /// Descifra. El estado de la cadena solo cambia si el descifrado funciona.
  Future<PlainMessage> decrypt(WireMessage msg) async {
    if (msg.chatSessionId != chatSessionId || msg.senderId != peerId || msg.recipientId != myId) {
      throw const InvalidMessageException('El mensaje no pertenece a esta sesión');
    }
    if (msg.protocolVersion != kProtocolVersion) {
      throw InvalidMessageException('Versión de protocolo ${msg.protocolVersion} no soportada');
    }
    final candidate = chain.copy();
    final mk = await candidate.receivingKey(msg.msgNum);
    final aad = buildAad(
        senderId: msg.senderId, recipientId: msg.recipientId, msgNum: msg.msgNum, chatSessionId: chatSessionId);
    final Uint8List pt;
    try {
      pt = await decryptWithMessageKey(mk, b64urlDecode(msg.ciphertext), aad);
    } catch (_) {
      candidate.dispose();
      rethrow;
    }
    chain.dispose();
    chain = candidate;
    return PlainMessage.decode(pt);
  }

  Map<String, dynamic> toJson() => {
        'chat_session_id': chatSessionId,
        'my_id': myId,
        'peer_id': peerId,
        'chain': chain.toJson(),
      };

  static InboundSession fromJson(Map<String, dynamic> j) => InboundSession(
        chatSessionId: j['chat_session_id'] as String,
        myId: j['my_id'] as String,
        peerId: j['peer_id'] as String,
        chain: ChainState.fromJson(Map<String, dynamic>.from(j['chain'] as Map)),
      );
}
