import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/home/domain/dashboard_summary.dart';

void main() {
  final day = DateTime(2027, 1, 2);
  Map<String, Object?> row(
    int id,
    int supplier, {
    String date = '2027-01-02',
    bool accepted = false,
    double? price = 10,
    String? payment = 'Наличные',
  }) => {
    'line_id': id,
    'supplier_id': supplier,
    'operation_id': id,
    'operation_type': 'purchase',
    'operation_uid': 'op-$id',
    'effective_date': date,
    'received_at': accepted ? 1 : null,
    'receipt_status': accepted ? 'accepted' : 'not_accepted',
    'payment_method_name': payment,
    'purchase_price_snapshot': price,
    'quantity': 2,
  };
  test(
    'partial group remains incomplete; cash counts only pending known costs',
    () {
      final summary = DashboardSummary.fromRows(day, [
        row(1, 1, accepted: true),
        row(2, 1),
        row(3, 2, accepted: true),
        row(4, 3, price: null),
        row(5, 4, payment: null),
        row(6, 5, date: '2027-01-04'),
        row(7, 5, date: '2027-01-04'),
      ]);
      expect(summary.total, 4);
      expect(summary.accepted, 1);
      expect(summary.remaining, 3);
      expect(summary.knownCash, 20);
      expect(summary.missingCashPrices, 1);
      expect(summary.unknownPayment, 1);
      expect(summary.nextDate, DateTime(2027, 1, 4));
      expect(summary.nextCount, 1);
    },
  );
  test('empty dashboard has no invented progress or delivery', () {
    final summary = DashboardSummary.fromRows(day, []);
    expect(summary.total, 0);
    expect(summary.nextDate, isNull);
    expect(summary.knownCash, 0);
  });
}
