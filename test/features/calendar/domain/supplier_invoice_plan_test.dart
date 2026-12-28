import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/calendar/domain/supplier_invoice_plan.dart';

Map<String, Object?> item(
  int id,
  String store,
  String name, {
  double quantity = 2,
  double factor = 3,
  int cents = 12345,
  String org = 'org',
  String supplier = 's',
  String kind = 'product',
}) => {
  'line': {
    'id': id,
    'organization_moysklad_id_snapshot': org,
    'supplier_moysklad_id': supplier,
    'product_moysklad_id_snapshot': 'p',
    'product_name_snapshot': 'P',
    'product_kind_snapshot': kind,
    'warehouse_moysklad_id_snapshot': store,
    'warehouse_name_snapshot': name,
    'uom_name_snapshot': 'kg',
    'conversion_factor_snapshot': factor,
  },
  'displayQuantity': quantity,
  'totalAmountCents': cents,
};
void main() {
  test(
    'primary and distinct destinations preserve base quantities and money',
    () {
      final plan = previewSupplierInvoice([
        item(1, 'b', 'B'),
        item(2, 'a', 'A', quantity: 1),
        item(3, 'c', 'C', quantity: 4),
        item(4, 'b', 'B', quantity: 3),
      ]);
      expect(plan.primaryWarehouseId, 'a');
      expect(plan.movements.map((m) => m.destinationId), ['b', 'c']);
      expect(plan.movements.first.entries.map((e) => e.quantity), [6, 9]);
      final steps = plan.steps('id', '2026-12-28 12:00:00');
      expect(steps.map((s) => s.kind), ['supply', 'move', 'move']);
      final positions = steps.first.body['positions'] as List;
      expect(positions.length, 4);
      expect(
        (positions.first['price'] as num) *
            (positions.first['quantity'] as num),
        closeTo(12345, 0.00001),
      );
      expect((steps[1].body['positions'] as List).map((p) => p['quantity']), [
        6,
        9,
      ]);
      expect(
        (steps[1].body['positions'] as List).first.containsKey('price'),
        isFalse,
      );
    },
  );
  test('one store only creates one receipt; different org / service destination rejected', () {
    expect(
      previewSupplierInvoice([item(1, 'a', 'A')])
          .steps('x', '2026-01-01 00:00:00')
          .length,
      1,
    );
    expect(
      () => previewSupplierInvoice([
        item(1, 'a', 'A'),
        item(2, 'b', 'B', org: 'other'),
      ]),
      throwsStateError,
    );
    expect(
      () => previewSupplierInvoice([
        item(1, 'a', 'A'),
        item(2, 'b', 'B', kind: 'service'),
      ]),
      throwsStateError,
    );
    expect(
      () => previewSupplierInvoice([item(1, 'a', 'A'), item(1, 'b', 'B')]),
      throwsArgumentError,
    );
  });
}
