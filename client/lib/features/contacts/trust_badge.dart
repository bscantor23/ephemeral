import 'package:flutter/material.dart';

import '../../services/models.dart';

/// Indicador de identidad verificada / no verificada / cambiada.
class TrustBadge extends StatelessWidget {
  const TrustBadge(this.status, {super.key, this.showLabel = false});

  final TrustStatus status;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final (icon, color, label) = switch (status) {
      TrustStatus.verified => (Icons.verified_user, Colors.greenAccent, 'Verificado'),
      TrustStatus.unverified => (Icons.shield_outlined, Colors.amberAccent, 'No verificado'),
      TrustStatus.changed => (Icons.gpp_bad, Colors.redAccent, 'Clave cambiada'),
    };
    final i = Icon(icon, color: color, size: 18);
    if (!showLabel) return Tooltip(message: label, child: i);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      i,
      const SizedBox(width: 4),
      Text(label, style: TextStyle(color: color, fontSize: 12)),
    ]);
  }
}
