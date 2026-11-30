/// Estado de confianza de un contacto (sección 7 de PROTOCOL.md).
enum TrustStatus {
  /// Primera vez que se ve su clave (TOFU); aún no se comparó el safety number.
  unverified,

  /// El usuario comparó el safety number en persona o con el QR.
  verified,

  /// La clave de identidad cambió respecto a la guardada. No se envía hasta que
  /// el usuario lo acepte.
  changed,
}

class Contact {
  Contact({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.identitySignPub,
    required this.identityDhPub,
    this.status = TrustStatus.unverified,
    this.previousSignPub,
  });

  final String userId;
  String username;
  String displayName;

  /// Clave de identidad confiada (base64url).
  String identitySignPub;
  String identityDhPub;
  TrustStatus status;

  /// Clave anterior cuando hubo un cambio, para mostrarla en la alerta.
  String? previousSignPub;

  String get label => displayName.isNotEmpty ? displayName : '@$username';

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'username': username,
        'display_name': displayName,
        'identity_sign_pub': identitySignPub,
        'identity_dh_pub': identityDhPub,
        'status': status.name,
        'previous_sign_pub': previousSignPub,
      };

  factory Contact.fromJson(Map<String, dynamic> j) => Contact(
        userId: j['user_id'] as String,
        username: j['username'] as String,
        displayName: (j['display_name'] as String?) ?? '',
        identitySignPub: j['identity_sign_pub'] as String,
        identityDhPub: j['identity_dh_pub'] as String,
        status: TrustStatus.values.byName(j['status'] as String),
        previousSignPub: j['previous_sign_pub'] as String?,
      );
}

enum MessageDirection { incoming, outgoing }

enum MessageStatus { sending, sent, failed, received, rejected }

/// Mensaje del historial local (ya descifrado).
class ChatMessage {
  ChatMessage({
    required this.localId,
    required this.peerId,
    required this.direction,
    required this.body,
    required this.sentAt,
    required this.status,
    this.serverId,
    this.msgNum,
    this.reason,
  });

  final String localId;
  final String peerId;
  final MessageDirection direction;
  final String body;
  final DateTime sentAt;
  MessageStatus status;
  String? serverId;
  int? msgNum;

  /// Motivo del rechazo o del fallo.
  String? reason;

  Map<String, dynamic> toJson() => {
        'local_id': localId,
        'peer_id': peerId,
        'direction': direction.name,
        'body': body,
        'sent_at': sentAt.toUtc().toIso8601String(),
        'status': status.name,
        'server_id': serverId,
        'msg_num': msgNum,
        'reason': reason,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        localId: j['local_id'] as String,
        peerId: j['peer_id'] as String,
        direction: MessageDirection.values.byName(j['direction'] as String),
        body: j['body'] as String,
        sentAt: DateTime.parse(j['sent_at'] as String),
        status: MessageStatus.values.byName(j['status'] as String),
        serverId: j['server_id'] as String?,
        msgNum: j['msg_num'] as int?,
        reason: j['reason'] as String?,
      );
}
