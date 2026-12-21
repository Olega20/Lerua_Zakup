import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/calendar/domain/supplier_request_lines.dart';

void main() {
  test(
    'keeps the display-unit version when the same base quantity is repeated',
    () {
      final lines = collapseEquivalentSupplierRequestLines([
        {
          'product_moysklad_id_snapshot': 'flour',
          'quantity': 150,
          'calendar_quantity': 150,
          'uom_name_snapshot': 'кг',
          'display_uom_name_snapshot': 'кг',
        },
        {
          'product_moysklad_id_snapshot': 'flour',
          'quantity': 150,
          'calendar_quantity': 3,
          'uom_name_snapshot': 'кг',
          'display_uom_name_snapshot': 'мешка',
          'conversion_factor_snapshot': 50,
        },
      ]);

      expect(lines, hasLength(1));
      expect(lines.single['calendar_quantity'], 3);
      expect(lines.single['display_uom_name_snapshot'], 'мешка');
    },
  );

  test('does not merge different quantities or two custom-unit entries', () {
    final lines = collapseEquivalentSupplierRequestLines([
      {
        'product_moysklad_id_snapshot': 'flour',
        'quantity': 100,
        'uom_name_snapshot': 'кг',
        'display_uom_name_snapshot': 'кг',
      },
      {
        'product_moysklad_id_snapshot': 'flour',
        'quantity': 150,
        'uom_name_snapshot': 'кг',
        'display_uom_name_snapshot': 'кг',
      },
      {
        'product_moysklad_id_snapshot': 'flour',
        'quantity': 200,
        'uom_name_snapshot': 'кг',
        'display_uom_name_snapshot': 'мешка',
      },
      {
        'product_moysklad_id_snapshot': 'flour',
        'quantity': 200,
        'uom_name_snapshot': 'кг',
        'display_uom_name_snapshot': 'мешка',
      },
    ]);

    expect(lines, hasLength(4));
  });
  test(
    'keeps same product and quantity when assigned to different warehouses',
    () {
      final lines = collapseEquivalentSupplierRequestLines([
        {
          'product_moysklad_id_snapshot': 'flour',
          'quantity': 150,
          'calendar_quantity': 3,
          'uom_name_snapshot': 'кг',
          'display_uom_name_snapshot': 'мешка',
          'warehouse_id': 1,
        },
        {
          'product_moysklad_id_snapshot': 'flour',
          'quantity': 150,
          'calendar_quantity': 3,
          'uom_name_snapshot': 'кг',
          'display_uom_name_snapshot': 'мешка',
          'warehouse_id': 2,
        },
      ]);

      expect(lines, hasLength(2));
      expect(lines.map((line) => line['warehouse_id']), [1, 2]);
    },
  );
}
