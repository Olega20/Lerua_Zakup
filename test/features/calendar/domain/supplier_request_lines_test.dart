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
    'receipt uses the alphabetically first warehouse per source operation',
    () {
      final lines = useFirstAlphabeticalWarehousePerOperation([
        {
          'operation_id': 10,
          'line_id': 1,
          'warehouse_id': 2,
          'warehouse_name_snapshot': 'Склад Я',
          'warehouse_moysklad_id_snapshot': 'warehouse-y',
          'storage_location_id': 100,
        },
        {
          'operation_id': 10,
          'line_id': 2,
          'warehouse_id': 1,
          'warehouse_name_snapshot': 'склад А',
          'warehouse_moysklad_id_snapshot': 'warehouse-a',
          'storage_location_id': 200,
        },
        {
          'operation_id': 20,
          'line_id': 3,
          'warehouse_id': 3,
          'warehouse_name_snapshot': 'Склад Б',
          'warehouse_moysklad_id_snapshot': 'warehouse-b',
        },
        {
          'operation_id': 20,
          'line_id': 4,
          'warehouse_id': 4,
          'warehouse_name_snapshot': 'Склад В',
          'warehouse_moysklad_id_snapshot': 'warehouse-v',
        },
      ]);

      expect(lines, hasLength(4));
      expect(
        lines
            .where((line) => line['operation_id'] == 10)
            .map((line) => line['warehouse_moysklad_id_snapshot'])
            .toSet(),
        {'warehouse-a'},
      );
      expect(
        lines
            .where((line) => line['operation_id'] == 20)
            .map((line) => line['warehouse_moysklad_id_snapshot'])
            .toSet(),
        {'warehouse-b'},
      );
      expect(
        lines
            .where((line) => line['operation_id'] == 10)
            .map((line) => line['warehouse_name_snapshot'])
            .toSet(),
        {'склад А'},
      );
      // The local storage location never affects warehouse selection.
      expect(lines.first['storage_location_id'], 100);
    },
  );
}
