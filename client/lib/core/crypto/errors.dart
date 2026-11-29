/// Errores del protocolo. Cada uno corresponde a un ataque del modelo de amenazas.
sealed class ProtocolException implements Exception {
  const ProtocolException(this.message);
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Firma de identity_dh_pub o de la signed prekey inválida (A1).
class InvalidSignatureException extends ProtocolException {
  const InvalidSignatureException(super.message);
}

/// La clave de identidad del contacto cambió respecto a la guardada (A2).
class IdentityChangedException extends ProtocolException {
  const IdentityChangedException(super.message);
}

/// Falló la etiqueta GCM: texto cifrado o datos asociados alterados (A3).
class TamperedMessageException extends ProtocolException {
  const TamperedMessageException(super.message);
}

/// msg_num ya procesado (A4).
class ReplayException extends ProtocolException {
  const ReplayException(super.message);
}

/// Mensaje que no se puede procesar (sesión inexistente, SPK desconocida, salto excesivo).
class InvalidMessageException extends ProtocolException {
  const InvalidMessageException(super.message);
}
