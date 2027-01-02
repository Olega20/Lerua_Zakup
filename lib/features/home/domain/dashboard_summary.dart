/// Read-only aggregate of exact local calendar rows. Count the same supplier
/// or split-invoice groups as the calendar, never individual product lines.
class DashboardSummary {
  const DashboardSummary({
    required this.total,
    required this.accepted,
    required this.knownCash,
    required this.missingCashPrices,
    required this.unknownPayment,
    this.nextDate,
    this.nextCount = 0,
  });
  final int total;
  final int accepted;
  int get remaining => total - accepted;
  final double knownCash;
  final int missingCashPrices;
  final int unknownPayment;
  final DateTime? nextDate;
  final int nextCount;

  static String dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  static String _group(Map<String, Object?> row) {
    final uid = row['operation_uid']?.toString() ?? '';
    final physical = RegExp(r'^calendar-split-invoice-(\d+)-\d+$')
        .firstMatch(uid)
        ?.group(1);
    final split = physical != null
        ? ':invoice-$physical'
        : uid.startsWith('calendar-split-')
        ? ':${row['operation_id']}'
        : '';
    return '${row['supplier_id'] ?? 'none'}:${row['effective_date']}$split';
  }

  static bool _accepted(Map<String, Object?> row) =>
      row['received_at'] != null && row['receipt_status'] != 'uncertain';
  static String paymentBucket(Object? raw) {
    final value =
        raw
            ?.toString()
            .trim()
            .toLowerCase()
            .replaceAll('ё', 'е')
            .replaceAll(RegExp(r'\s+'), ' ') ??
        '';
    if (const {
      'нал',
      'наличные',
      'наличными',
      'наличный',
      'наличный расчет',
      'наличная оплата',
      'оплата наличными',
    }.contains(value)) {
      return 'cash';
    }
    if (const {
      'безнал',
      'безналичные',
      'безналичный',
      'безналичный расчет',
      'безналичная оплата',
      'безналичный платеж',
      'безналом',
      'карта',
      'банковская карта',
      'оплата картой',
      'по карте',
    }.contains(value)) {
      return 'noncash';
    }
    return 'unknown';
  }

  factory DashboardSummary.fromRows(
    DateTime date,
    List<Map<String, Object?>> rows,
  ) {
    final dateStr = dateKey(date);
    final groups = <String, bool>{};
    final future = <String, Set<String>>{};
    final seen = <Object>{};
    double cash = 0;
    var missingPrice = 0, unknown = 0;
    for (final row in rows) {
      if (!const {'purchase', 'order'}.contains(row['operation_type'])) {
        continue;
      }
      final id = row['line_id'];
      if (id == null || !seen.add(id)) continue;
      final day = row['effective_date']?.toString() ?? '';
      final parsed = DateTime.tryParse(day);
      if (parsed == null) continue;
      final delivered = _accepted(row);
      final group = _group(row);
      if (day == dateStr) {
        groups[group] = (groups[group] ?? true) && delivered;
        if (delivered) continue;
        final payment = paymentBucket(row['payment_method_name']);
        if (payment == 'unknown') {
          unknown++;
          continue;
        }
        if (payment != 'cash') continue;
        final price = (row['purchase_price_snapshot'] as num?)?.toDouble();
        final qty = (row['quantity'] as num?)?.toDouble();
        if (price == null ||
            qty == null ||
            !price.isFinite ||
            !qty.isFinite ||
            price <= 0 ||
            qty <= 0 ||
            !(cash + price * qty).isFinite) {
          missingPrice++;
          continue;
        }
        cash += price * qty;
      } else if (day.compareTo(dateStr) > 0 && !delivered) {
        future.putIfAbsent(day, () => <String>{}).add(group);
      }
    }
    final dates = future.keys.toList()..sort();
    final next = dates.isEmpty ? null : dates.first;
    return DashboardSummary(
      total: groups.length,
      accepted: groups.values.where((v) => v).length,
      knownCash: cash,
      missingCashPrices: missingPrice,
      unknownPayment: unknown,
      nextDate: next == null ? null : DateTime.parse(next),
      nextCount: next == null ? 0 : future[next]!.length,
    );
  }
}
