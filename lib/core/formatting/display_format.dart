/// Groups only a plain decimal display value. Expressions are left untouched.
/// Never use this for stored values, calculator input, or exports.
String moneyDisplay(String raw) {
  if (!RegExp(r'^-?\d+(,\d*)?$').hasMatch(raw)) return raw;
  final parts = raw.split(',');
  final grouped = parts.first.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => '\u00a0',
  );
  return parts.length == 1 ? grouped : '$grouped,${parts[1]}';
}

String compactDateTime(DateTime value) {
  final date = value.toLocal();
  return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}
