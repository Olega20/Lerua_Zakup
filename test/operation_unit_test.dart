import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/business_operations/domain/operation_unit.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/order/data/order_repository.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('preserve the chosen unit before consulting the catalog', () async {
    final unit = await resolveOperationUnit(
      {'custom_uom_name_snapshot': 'короб', 'conversion_factor_snapshot': 10},
      7,
      (_) async => throw StateError('unexpected lookup'),
    );
    expect(unit?['name'], 'короб');
    expect(unit?['base_quantity'], 10);
  });

  for (final type in ['purchase', 'order']) {
    test('$type restores the unit for the supplier card', () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      final db = await database.database;
      final supplier = await db.insert('suppliers', {
        'moysklad_id': 's',
        'name': 'Поставщик',
      });
      final id = await db.insert('custom_units', {
        'name': 'пак',
        'created_at': 1,
        'updated_at': 1,
      });
      final operation = await db.insert('business_operations', {
        'operation_uid': type,
        'operation_type': type,
        'business_status': 'completed',
        'calendar_date': '2026-12-24',
        'created_at': 1,
        'updated_at': 1,
      });
      final card = await db.insert('business_operation_supplier_cards', {
        'operation_id': operation,
        'supplier_id': supplier,
        'calendar_date': '2026-12-24',
      });
      final line = await db.insert('business_operation_lines', {
        'operation_id': operation,
        'supplier_id': supplier,
        'product_moysklad_id_snapshot': 'p',
        'product_name_snapshot': 'Мука',
        'quantity': 30,
        'uom_name_snapshot': 'кг',
      });
      final update = type == 'purchase'
          ? PurchaseRepository(database: database).updateQuantity
          : OrderRepository(database: database).updateQuantity;
      await update(
        operationId: operation,
        lineId: line,
        quantity: 30,
        displayQuantity: 3,
        displayUomName: 'Ед.',
        customUnitId: id,
        customUnitName: 'Ед.',
        conversionFactor: 10,
      );
      final calendar = CalendarRepository(database: database);
      final row = (await calendar.linesForSupplierCard(card)).single;
      expect(row['calendar_quantity'], 3);
      expect(row['calendar_uom_name_snapshot'], 'пак');
      final unit = await resolveOperationUnit(
        row,
        id,
        (_) async => {'name': 'пак'},
      );
      expect(unit?['name'], 'пак');

      await db.delete('custom_units', where: 'id = ?', whereArgs: [id]);
      final base = (await calendar.linesForSupplierCard(card)).single;
      expect(base['calendar_quantity'], 30);
      expect(base['calendar_uom_name_snapshot'], 'кг');
    });
  }
}
