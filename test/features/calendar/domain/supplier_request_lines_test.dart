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

  test(
    'receipt uses first alphabetical warehouse among selected request lines',
    () {
      final lines = useFirstAlphabeticalWarehouseForReceipt([
        {
          'operation_id': 10,
          'line_id': 1,
          'warehouse_id': 2,
          'warehouse_name_snapshot': 'Warehouse Y',
          'warehouse_moysklad_id_snapshot': 'warehouse-y',
          'storage_location_id': 100,
        },
        {
          'operation_id': 10,
          'line_id': 2,
          'warehouse_id': 1,
          'warehouse_name_snapshot': 'warehouse A',
          'warehouse_moysklad_id_snapshot': 'warehouse-a',
          'storage_location_id': 200,
        },
        {
          'operation_id': 20,
          'line_id': 3,
          'warehouse_id': 3,
          'warehouse_name_snapshot': 'Warehouse B',
          'warehouse_moysklad_id_snapshot': 'warehouse-b',
        },
        {
          'operation_id': 20,
          'line_id': 4,
          'warehouse_id': 4,
          'warehouse_name_snapshot': 'Warehouse V',
          'warehouse_moysklad_id_snapshot': 'warehouse-v',
        },
      ]);

      expect(lines, hasLength(4));
      expect(
        lines.map((line) => line['warehouse_moysklad_id_snapshot']).toSet(),
        {'warehouse-a'},
      );
      expect(lines.map((line) => line['warehouse_name_snapshot']).toSet(), {
        'warehouse A',
      });
      // All selected requests go to one receipt warehouse, regardless of
      // source operation or local storage location.
      expect(lines.first['storage_location_id'], 100);
      expect(lines[1]['storage_location_id'], 200);
    },
  );

  test('does not select a warehouse absent from the selected card', () {
    final lines = useFirstAlphabeticalWarehouseForReceipt([
      {
        'operation_id': 10,
        'line_id': 1,
        'warehouse_id': 2,
        'warehouse_name_snapshot': 'Warehouse Y',
        'warehouse_moysklad_id_snapshot': 'warehouse-y',
      },
      {
        'operation_id': 20,
        'line_id': 2,
        'warehouse_id': 3,
        'warehouse_name_snapshot': 'Warehouse B',
        'warehouse_moysklad_id_snapshot': 'warehouse-b',
      },
    ]);

    expect(
      lines.map((line) => line['warehouse_moysklad_id_snapshot']).toSet(),
      {'warehouse-b'},
    );
  });
}
