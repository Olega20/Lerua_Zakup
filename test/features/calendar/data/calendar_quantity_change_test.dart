import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase database;
  late Database db;
  late CalendarRepository repository;
  late int supplier, warehouse, product, op, card, lineId;
  final date = DateTime(2090, 3, 10);
  const day = '2090-03-10';

  Future<Map<String, Object?>> line(int id) async => (await db.query(
    'business_operation_lines',
    where: 'id=?',
    whereArgs: [id],
  )).single;
  Future<Map<String, Object?>> snapshot([int? id]) async =>
      (await repository.operationsForDate(date))
          .singleWhere((r) => r['line_id'] == (id ?? lineId));
  Future<void> change(
    Map<String, Object?> expected,
    double quantity, {
    bool sent = false,
    DateTime? expectedDate,
  }) => repository.changeRequestLineQuantity(
    expectedLine: expected,
    displayQuantity: quantity,
    expectedDate: expectedDate ?? date,
    acknowledgeSent: sent,
  );
  Future<void> patch(Map<String, Object?> values) => db.update(
    'business_operation_lines',
    values,
    where: 'id=?',
    whereArgs: [lineId],
  );

  setUp(() async {
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    db = await database.database;
    repository = CalendarRepository(database: database);
    supplier = await db.insert('suppliers', {
      'moysklad_id': 'supplier',
      'name': 'Supplier',
    });
    warehouse = await db.insert('warehouses', {
      'moysklad_id': 'warehouse',
      'name': 'Stock',
    });
    product = await db.insert('products', {
      'moysklad_id': 'product',
      'name': 'Flour',
      'kind': 'product',
      'uom_name': 'pcs',
      'purchase_price': 3.5,
    });
    op = await db.insert('business_operations', {
      'operation_uid': 'source-1',
      'operation_type': 'order',
      'business_status': 'completed',
      'calendar_date': day,
      'payload_json': '{"origin":"x"}',
      'organization_moysklad_id_snapshot': 'org',
      'created_at': 1,
      'updated_at': 2,
    });
    card = await db.insert('business_operation_supplier_cards', {
      'operation_id': op,
      'supplier_id': supplier,
      'calendar_date': day,
      'request_status': 'not_sent',
    });
    lineId = await db.insert('business_operation_lines', {
      'operation_id': op,
      'supplier_id': supplier,
      'supplier_name_snapshot': 'Supplier',
      'product_id': product,
      'product_moysklad_id_snapshot': 'product',
      'product_name_snapshot': 'Flour',
      'quantity': 10.0,
      'display_quantity': 5.0,
      'display_uom_name_snapshot': 'pack',
      'custom_uom_name_snapshot': 'pack',
      'conversion_factor_snapshot': 2.0,
      'uom_name_snapshot': 'pcs',
      'warehouse_id': warehouse,
      'warehouse_name_snapshot': 'Stock',
      'storage_location_name_snapshot': 'Shelf',
    });
  });
  tearDown(() => database.close());

  test('custom display quantity changes only amount columns and preserves metadata', () async {
    final before = await line(lineId);
    final beforeOp = (await db.query('business_operations')).single;
    final beforeCard = (await db.query('business_operation_supplier_cards'))
        .single;
    await change(await snapshot(), 4.5);
    final after = await line(lineId);
    expect(after, {...before, 'quantity': 9.0, 'display_quantity': 4.5});
    final current = await snapshot();
    expect(current['calendar_quantity'], 4.5);
    expect(current['quantity'], 9);
    expect(
      (current['purchase_price_snapshot'] as num) *
          (current['quantity'] as num),
      31.5,
    );
    expect((await db.query('business_operations')).single, beforeOp);
    expect(
      (await db.query('business_operation_supplier_cards')).single,
      beforeCard,
    );
    expect(await db.query('api_tasks'), isEmpty);
  });

  test('base-entry mode stores edited base amount while calendar displays custom units', () async {
    await patch({
      'display_quantity': 10.0,
      'display_uom_name_snapshot': 'pcs',
      'use_base_unit_snapshot': 1,
    });
    final before = await snapshot();
    expect(before['calendar_quantity'], 5);
    await change(before, 3.5);
    final after = await line(lineId);
    expect(after['quantity'], 7.0);
    expect(after['display_quantity'], 7.0);
    expect(after['display_uom_name_snapshot'], 'pcs');
    expect(after['use_base_unit_snapshot'], 1);
    expect((await snapshot())['calendar_quantity'], 3.5);
  });

  test('legacy weight line keeps derived null display field and permits fractional weight', () async {
    await patch({
      'uom_name_snapshot': 'kg',
      'display_uom_name_snapshot': null,
      'custom_uom_name_snapshot': null,
      'conversion_factor_snapshot': null,
      'display_quantity': null,
      'quantity': 2.0,
    });
    await change(await snapshot(), 1.25);
    final after = await line(lineId);
    expect(after['quantity'], 1.25);
    expect(after['display_quantity'], isNull);
    expect((await snapshot())['calendar_quantity'], 1.25);
  });

  test('invalid quantity, fractional pieces and inconsistent or unknown conversion are rejected', () async {
    final expected = await snapshot();
    for (final value in [0.0, -1.0, double.nan, double.infinity, 0.25]) {
      await expectLater(change(expected, value), throwsA(anything));
    }
    await patch({'conversion_factor_snapshot': null});
    await expectLater(change(await snapshot(), 2), throwsStateError);
    await patch({'conversion_factor_snapshot': 3.0});
    await expectLater(change(await snapshot(), 2), throwsStateError);
    expect((await line(lineId))['quantity'], 10);
  });

  test(
    'stale quantity/unit/identity and calendar date do not modify current row',
    () async {
      final expected = await snapshot();
      await patch({'warehouse_name_snapshot': 'Other'});
      await expectLater(change(expected, 4), throwsStateError);
      await patch({
        'warehouse_name_snapshot': 'Stock',
        'quantity': 12.0,
        'display_quantity': 6.0,
      });
      await expectLater(change(expected, 4), throwsStateError);
      final current = await snapshot();
      await expectLater(
        change(current, 4, expectedDate: DateTime(2090, 3, 11)),
        throwsStateError,
      );
      await patch({'conversion_factor_snapshot': 2.5});
      await expectLater(change(current, 4), throwsStateError);
      expect((await line(lineId))['quantity'], 12);
    },
  );

  test(
    'sent request requires explicit acknowledgment and stays sent',
    () async {
      await db.update(
        'business_operation_supplier_cards',
        {'request_status': 'confirmed'},
        where: 'id=?',
        whereArgs: [card],
      );
      final expected = await snapshot();
      await expectLater(change(expected, 4), throwsStateError);
      await change(expected, 4, sent: true);
      expect((await snapshot())['request_status'], 'confirmed');
      expect(await db.query('api_tasks'), isEmpty);
      expect((await line(lineId))['quantity'], 8);
    },
  );

  test('any stored receipt fact, queued, uncertain, remote or accepted line is immutable', () async {
    final initial = await line(lineId);
    for (final lock in [
      {'receipt_quantity': 0.0},
      {'receipt_amount': 0.0},
      {'receipt_status': 'uncertain'},
      {'receipt_task_uid': 'physical-invoice-pending'},
      {'receipt_moysklad_id': 'remote-doc'},
      {'receipt_status': 'accepted', 'received_at': 123},
    ]) {
      final expected = await snapshot();
      await patch(lock);
      await expectLater(change(expected, 4), throwsStateError);
      expect((await line(lineId))['quantity'], 10);
      await patch({...initial}..remove('id'));
    }
  });

  test('protected sibling in physical invoice locks requested quantity even before current row queued', () async {
    await db.update(
      'business_operations',
      {'operation_uid': 'calendar-split-invoice-100-1'},
      where: 'id=?',
      whereArgs: [op],
    );
    final siblingOp = await db.insert('business_operations', {
      'operation_uid': 'calendar-split-invoice-100-2',
      'operation_type': 'order',
      'business_status': 'completed',
      'calendar_date': day,
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('business_operation_supplier_cards', {
      'operation_id': siblingOp,
      'supplier_id': supplier,
      'calendar_date': day,
      'request_status': 'not_sent',
    });
    await db.insert('business_operation_lines', {
      'operation_id': siblingOp,
      'supplier_id': supplier,
      'product_moysklad_id_snapshot': 'x',
      'product_name_snapshot': 'X',
      'quantity': 1.0,
      'uom_name_snapshot': 'pcs',
      'receipt_amount': 0.0,
    });
    await expectLater(change(await snapshot(), 4), throwsStateError);
    expect((await line(lineId))['quantity'], 10);
  });

  test('unassigned completed order can change quantity without materializing supplier cards', () async {
    await patch({'supplier_id': null, 'supplier_name_snapshot': null});
    final expected = await snapshot();
    expect(expected['supplier_id'], isNull);
    expect(expected['supplier_card_id'], isNull);
    await change(expected, 2.5);
    final after = await line(lineId);
    expect(after['quantity'], 5);
    expect(after['supplier_id'], isNull);
    expect(await db.query('business_operation_supplier_cards'), hasLength(1));
  });

  test(
    'dangling legacy custom unit is not silently treated as a base conversion',
    () async {
      await patch({
        'custom_unit_id_snapshot': 999999,
        'custom_uom_name_snapshot': null,
        'display_uom_name_snapshot': 'pcs',
        'display_quantity': 10.0,
        'conversion_factor_snapshot': 2.0,
      });
      final ambiguous = await snapshot();
      expect(ambiguous['calendar_quantity'], 10);
      await expectLater(change(ambiguous, 8), throwsStateError);
      await patch({'conversion_factor_snapshot': 1.0});
      final expected = await snapshot();
      expect(expected['calendar_quantity'], 10);
      expect(expected['calendar_uom_name_snapshot'], 'pcs');
      await expectLater(change(expected, 8), throwsStateError);
      expect((await line(lineId))['quantity'], 10);
    },
  );

  test('stale base-entry mode is rejected even when calendar amount and unit stay equal', () async {
    final original = await snapshot();
    await patch({
      'display_quantity': 10.0,
      'display_uom_name_snapshot': 'pcs',
      'use_base_unit_snapshot': 1,
    });
    final current = await snapshot();
    expect(current['calendar_quantity'], original['calendar_quantity']);
    expect(
      current['calendar_uom_name_snapshot'],
      original['calendar_uom_name_snapshot'],
    );
    await expectLater(change(original, 4), throwsStateError);
  });

  test('integral base normalization keeps the matching stored display quantity exact', () async {
    await patch({
      'display_quantity': 2.0,
      'quantity': 6.0,
      'conversion_factor_snapshot': 3.0,
    });
    await change(await snapshot(), 0.3333333334);
    final after = await line(lineId);
    expect(after['quantity'], 1.0);
    expect(after['display_quantity'], 1.0 / 3.0);
  });

  test('same physical invoice is locked by zero quantity historic sibling on another date', () async {
    await db.update(
      'business_operations',
      {'operation_uid': 'calendar-split-invoice-500-1'},
      where: 'id=?',
      whereArgs: [op],
    );
    final otherOp = await db.insert('business_operations', {
      'operation_uid': 'calendar-split-invoice-500-2',
      'operation_type': 'order',
      'business_status': 'completed',
      'calendar_date': '2090-03-11',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('business_operation_supplier_cards', {
      'operation_id': otherOp,
      'supplier_id': supplier,
      'calendar_date': '2090-03-11',
      'request_status': 'not_sent',
    });
    await db.insert('business_operation_lines', {
      'operation_id': otherOp,
      'supplier_id': supplier,
      'product_moysklad_id_snapshot': 'other',
      'product_name_snapshot': 'Other',
      'quantity': 0.0,
      'uom_name_snapshot': 'pcs',
      'received_at': 123,
      'receipt_status': 'accepted',
      'receipt_moysklad_id': 'historic',
    });
    await expectLater(change(await snapshot(), 4), throwsStateError);
    expect((await line(lineId))['quantity'], 10);
  });

  test('stale sent transition cannot authorize edit even when acknowledgment is true', () async {
    final expected = await snapshot();
    await db.update(
      'business_operation_supplier_cards',
      {'request_status': 'not_confirmed'},
      where: 'id=?',
      whereArgs: [card],
    );
    await expectLater(change(expected, 4, sent: true), throwsStateError);
    expect((await line(lineId))['quantity'], 10);
    await change(await snapshot(), 4, sent: true);
    expect((await snapshot())['request_status'], 'not_confirmed');
  });

  test(
    'normalizing discrete base amount cannot store a nonfinite custom display',
    () async {
      const factor = 5.56268464070532e-309;
      const previousDisplay = 1e308;
      await patch({
        'conversion_factor_snapshot': factor,
        'display_quantity': previousDisplay,
        'quantity': previousDisplay * factor,
      });
      final before = await line(lineId);
      expect((double.maxFinite * factor - 1).abs(), lessThan(1e-8));
      expect((1 / factor).isInfinite, isTrue);
      await expectLater(
        change(await snapshot(), double.maxFinite),
        throwsArgumentError,
      );
      expect(await line(lineId), before);
    },
  );
}
