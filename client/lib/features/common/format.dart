import 'package:flutter/material.dart';

const _months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];

bool isSameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

String formatTime(BuildContext context, DateTime t) =>
    TimeOfDay.fromDateTime(t.toLocal()).format(context);

/// Hora si es de hoy, "Ayer" o la fecha corta.
String formatListTime(BuildContext context, DateTime t) {
  final local = t.toLocal();
  final now = DateTime.now();
  if (isSameDay(local, now)) return formatTime(context, local);
  if (isSameDay(local, now.subtract(const Duration(days: 1)))) return 'Ayer';
  return '${local.day} ${_months[local.month - 1]}';
}

/// Encabezado de día en el chat.
String formatDayHeader(DateTime t) {
  final local = t.toLocal();
  final now = DateTime.now();
  if (isSameDay(local, now)) return 'Hoy';
  if (isSameDay(local, now.subtract(const Duration(days: 1)))) return 'Ayer';
  return '${local.day} de ${_months[local.month - 1]} de ${local.year}';
}
