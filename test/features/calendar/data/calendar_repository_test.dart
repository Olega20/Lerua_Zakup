import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('calendar returns completed operation lines grouped by supplier and warehouse snapshots', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'supplier-1',
        'name': 'Поставщик 1',
      });
      final secondSupplierId = await db.insert('suppliers', {
        'moysklad_id': 'supplier-2',
        'name': 'Поставщик 2',
      });
      final warehouseId = await db.insert('warehouses', {
        'moysklad_id': 'warehouse-1',
        'name': 'Склад 1',
      });
      final operationId = await db.insert('business_operations', {
        'operation_uid': 'purchase-calendar-test',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-11-30',
        'created_at': 1,
        'updated_at': 2,
      });
      final secondOperationId = await db.insert('business_operations', {
        'operation_uid': 'order-calendar-test',
        'operation_type': 'order',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-11-30',
        'created_at': 3,
        'updated_at': 4,
      });
      await db.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'product-1',
        'product_name_snapshot': 'Шуруп',
        'quantity': 6,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик 1',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад 1',
      });
      await db.insert('business_operation_lines', {
        'operation_id': secondOperationId,
        'product_moysklad_id_snapshot': 'product-2',
        'product_name_snapshot': 'Гайка',
        'quantity': 3,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик 1',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад 1',
      });

      final repository = CalendarRepository(database: database);
      final rows = await repository.operationsForDate(DateTime(2026, 11, 30));

      expect(rows, hasLength(2));
      expect(
        rows.map((row) => row['supplier_name_snapshot']),
        everyElement('Поставщик 1'),
      );
      expect(
        rows.map((row) => row['warehouse_name_snapshot']),
        everyElement('Склад 1'),
      );
      expect(
        rows.map((row) => row['product_name_snapshot']),
        containsAll(['Шуруп', 'Гайка']),
      );
      expect(
        await repository.operationsForDate(DateTime(2026, 12, 1)),
        isEmpty,
      );

      final cardId = rows.first['supplier_card_id'] as int;
      expect(await repository.linesForSupplierCard(cardId), hasLength(2));
      await repository.updateSupplierCardStatus(cardId, 'confirmed');
      await repository.updateSupplierCardDate(cardId, DateTime(2026, 12, 1));
      expect(
        await repository.operationsForDate(DateTime(2026, 11, 30)),
        isEmpty,
      );
      final moved = await repository.operationsForDate(DateTime(2026, 12, 1));
      expect(moved, hasLength(2));
      expect(
        moved.map((row) => row['request_status']),
        everyElement('confirmed'),
      );

      await repository.reassignLineSupplier(
        moved.first['line_id'] as int,
        secondSupplierId,
      );
      final reassigned = await repository.operationsForDate(
        DateTime(2026, 12, 1),
      );
      expect(reassigned, hasLength(2));
      final newSupplierLine = reassigned.singleWhere(
        (row) => row['supplier_name_snapshot'] == 'Поставщик 2',
      );
      final reassignedCard = newSupplierLine['supplier_card_id'] as int;
      expect(
        await repository.linesForSupplierCard(reassignedCard),
        hasLength(1),
      );

      await repository.deleteLine(newSupplierLine['line_id'] as int);
      expect(
        await repository.operationsForDate(DateTime(2026, 12, 1)),
        hasLength(1),
      );
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
