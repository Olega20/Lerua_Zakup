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
  late int supplier, warehouseA, warehouseB, opA, opB, lineA, lineB, lineC;
  final date = DateTime(2090, 3, 10);
  const dateText = '2090-03-10';
  late List<int> group;
  late Map<int, double> quantities;

  Future<Map<String, Object?>> row(int id) async => (await db.query(
    'business_operation_lines',
    where: 'id=?',
    whereArgs: [id],
  )).single;
  Future<int> operation(String uid, String type, String payload) =>
      db.insert('business_operations', {
        'operation_uid': uid,
        'operation_type': type,
        'business_status': 'completed',
        'calendar_date': dateText,
        'organization_moysklad_id_snapshot': 'org',
        'organization_name_snapshot': 'Org',
        'payment_method_id_snapshot': 31,
        'payment_method_name_snapshot': 'Cash',
        'payload_json': payload,
        'created_at': 1,
        'updated_at': 2,
      });
  Future<int> line(
    int op,
    int wh,
    String name,
    double quantity, {
    double? display,
    double? factor,
    double? amount,
  }) => db.insert('business_operation_lines', {
    'operation_id': op,
    'supplier_id': supplier,
    'supplier_name_snapshot': 'Supplier',
    'product_moysklad_id_snapshot': name,
    'product_name_snapshot': name,
    'quantity': quantity,
    'uom_name_snapshot': 'pcs',
    'warehouse_id': wh,
    'warehouse_name_snapshot': wh == warehouseA ? 'A' : 'B',
    'storage_location_name_snapshot': 'Shelf $wh',
    if (display != null) ...{
      'display_quantity': display,
      'display_uom_name_snapshot': 'pack',
      'custom_uom_name_snapshot': 'pack',
      'conversion_factor_snapshot': factor,
    },
    if (amount != null) ...{
      'receipt_quantity': quantity,
      'receipt_amount': amount,
    },
  });
  Future<int> split(
    Map<int, double> selected, {
    List<int>? ids,
    Map<int, double>? expected,
  }) => repository.splitSupplierInvoice(
    supplierId: supplier,
    date: date,
    groupLineIds: ids ?? group,
    selectedDisplayQuantities: selected,
    expectedDisplayQuantities: expected ?? quantities,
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
    warehouseA = await db.insert('warehouses', {
      'moysklad_id': 'a',
      'name': 'A',
    });
    warehouseB = await db.insert('warehouses', {
      'moysklad_id': 'b',
      'name': 'B',
    });
    opA = await operation('source-a', 'order', '{"origin":"a"}');
    opB = await operation('source-b', 'purchase', '{"origin":"b"}');
    for (final op in [opA, opB]) {
      await db.insert('business_operation_supplier_cards', {
        'operation_id': op,
        'supplier_id': supplier,
        'calendar_date': dateText,
        'request_status': 'confirmed',
      });
    }
    lineA = await line(
      opA,
      warehouseA,
      'Same',
      10,
      display: 5,
      factor: 2,
      amount: 10.01,
    );
    lineB = await line(opB, warehouseB, 'Same', 9);
    lineC = await line(opB, warehouseA, 'Remain', 3);
    group = [lineA, lineB, lineC];
    quantities = {lineA: 5, lineB: 9, lineC: 3};
  });
  tearDown(() => database.close());

  test('partial and whole lines form one isolated invoice retaining destination, source metadata, status and totals', () async {
    final newOp = await split({lineA: 2, lineB: 9});
    final rows = await repository.operationsForDate(date);
    expect(rows, hasLength(4));
    final groupKey = physicalInvoiceGroupId(
      rows.firstWhere((r) => r['operation_id'] == newOp)['operation_uid']
          as String?,
    );
    expect(groupKey, isNotNull);
    final selected = rows
        .where(
          (r) =>
              physicalInvoiceGroupId(r['operation_uid'] as String?) == groupKey,
        )
        .toList();
    final remainder = rows
        .where(
          (r) =>
              physicalInvoiceGroupId(r['operation_uid'] as String?) != groupKey,
        )
        .toList();
    final remainderKeys = remainder
        .map((r) => physicalInvoiceGroupId(r['operation_uid'] as String?))
        .toSet();
    expect(remainderKeys, hasLength(1));
    expect(remainderKeys.single, isNotNull);
    expect(remainder.map((r) => r['line_id']), unorderedEquals([lineA, lineC]));
    expect(selected, hasLength(2));
    expect(
      selected
          .map((r) => physicalInvoiceGroupId(r['operation_uid'] as String?))
          .toSet(),
      hasLength(1),
    );
    expect(selected.map((r) => r['operation_id']), contains(newOp));
    expect(selected.map((r) => r['warehouse_id']).toSet(), {
      warehouseA,
      warehouseB,
    });
    expect(selected.map((r) => r['operation_payload_json']).toSet(), {
      '{"origin":"a"}',
      '{"origin":"b"}',
    });
    expect(selected.map((r) => r['request_status']), everyElement('confirmed'));
    final original = await row(lineA);
    final moved = selected.singleWhere((r) => r['warehouse_id'] == warehouseA);
    expect(original['quantity'], 6);
    expect(original['display_quantity'], 3);
    expect(moved['quantity'], 4);
    expect(moved['calendar_quantity'], 2);
    expect(moved['storage_location_name_snapshot'], 'Shelf $warehouseA');
    expect(
      (original['receipt_amount'] as num) + (moved['receipt_amount'] as num),
      closeTo(10.01, 1e-9),
    );
    expect(original['receipt_quantity'], 6);
    expect(moved['receipt_quantity'], 4);
    expect(moved['product_moysklad_id_snapshot'], 'Same');
    expect(
      await repository.linesForSupplierCard(
        selected.first['supplier_card_id'] as int,
      ),
      hasLength(2),
    );
    expect(
      remainder.singleWhere(
        (r) => r['line_id'] == lineC,
      )['operation_payload_json'],
      '{"origin":"b"}',
    );
    final freshOp = await operation('new-ordinary', 'order', '{}');
    await db.insert('business_operation_supplier_cards', {
      'operation_id': freshOp,
      'supplier_id': supplier,
      'calendar_date': dateText,
      'request_status': 'not_sent',
    });
    await line(freshOp, warehouseA, 'Fresh', 1);
    expect(
      await repository.linesForSupplierCard(
        remainder.first['supplier_card_id'] as int,
      ),
      hasLength(2),
    );
    expect(await repository.operationsForDate(date), hasLength(5));
    await repository.updateSupplierCardDate(
      selected.first['supplier_card_id'] as int,
      DateTime(2090, 3, 11),
    );
    expect(await repository.operationsForDate(date), hasLength(3));
    final next = await repository.operationsForDate(DateTime(2090, 3, 11));
    expect(next, hasLength(2));
    expect(
      next
          .map((r) => physicalInvoiceGroupId(r['operation_uid'] as String?))
          .toSet(),
      hasLength(1),
    );
  });

  test('split revalidates exact group, stale quantities, invalid or empty remainder', () async {
    await expectLater(split({lineA: 1}, ids: [lineA, lineB]), throwsStateError);
    await expectLater(split({lineA: 6}), throwsA(anything));
    await expectLater(split({lineA: 0}), throwsA(anything));
    await expectLater(split({lineA: double.nan}), throwsA(anything));
    await expectLater(split({lineA: 5, lineB: 9, lineC: 3}), throwsA(anything));
    await db.update(
      'business_operation_lines',
      {'quantity': 12, 'display_quantity': 6},
      where: 'id=?',
      whereArgs: [lineA],
    );
    await expectLater(split({lineA: 1}), throwsStateError);
    expect(await db.query('business_operations'), hasLength(2));
    expect(await db.query('business_operation_lines'), hasLength(3));
  });

  test('queued or uncertain sibling prevents split atomically and old warehouse split', () async {
    await db.update(
      'business_operation_lines',
      {'receipt_task_uid': 'physical-invoice-pending'},
      where: 'id=?',
      whereArgs: [lineC],
    );
    await expectLater(split({lineA: 2}), throwsStateError);
    await expectLater(
      repository.splitSupplierRequestsByWarehouse(
        supplierId: supplier,
        date: date,
      ),
      throwsStateError,
    );
    expect(await db.query('business_operations'), hasLength(2));
    expect((await row(lineA))['quantity'], 10);
  });

  test('unaccepted MS-linked sibling prevents split', () async {
    await db.update(
      'business_operation_lines',
      {'receipt_moysklad_id': 'remote-doc'},
      where: 'id=?',
      whereArgs: [lineC],
    );
    await expectLater(split({lineA: 2}), throwsStateError);
    expect(await db.query('business_operations'), hasLength(2));
  });

  test('two organizations cannot be put into one physical invoice', () async {
    await db.update(
      'business_operations',
      {'organization_moysklad_id_snapshot': 'other-org'},
      where: 'id=?',
      whereArgs: [opB],
    );
    await expectLater(split({lineA: 2, lineB: 9}), throwsStateError);
    // One compatible part can be detached to resolve a mixed ordinary card.
    await split({lineA: 2});
    expect(await db.query('business_operation_lines'), hasLength(4));
  });

  test('fractional custom package cannot split a discrete base unit into fractions', () async {
    await expectLater(split({lineA: 0.25}), throwsA(anything));
    final newOp = await split({lineA: 0.5});
    final moved = (await db.query(
      'business_operation_lines',
      where: 'operation_id=?',
      whereArgs: [newOp],
    )).single;
    expect(moved['quantity'], 1);
    expect((await row(lineA))['quantity'], 9);
  });

  test('stale destination metadata prevents physical split without changing either row', () async {
    final snapshot = await repository.operationsForDate(date);
    await db.update(
      'business_operation_lines',
      {'warehouse_id': warehouseB, 'warehouse_name_snapshot': 'B'},
      where: 'id=?',
      whereArgs: [lineA],
    );
    await expectLater(
      repository.splitSupplierInvoice(
        supplierId: supplier,
        date: date,
        groupLineIds: group,
        selectedDisplayQuantities: {lineA: 2},
        expectedDisplayQuantities: quantities,
        expectedLines: snapshot,
      ),
      throwsStateError,
    );
    expect(await db.query('business_operations'), hasLength(2));
    expect((await row(lineA))['quantity'], 10);
  });

  test('reserved physical invoice cannot move date, reset status, delete, reassign or mark received', () async {
    final card =
        (await repository.operationsForDate(date)).first['supplier_card_id']
            as int;
    await db.update(
      'business_operation_lines',
      {
        'receipt_task_uid': 'physical-invoice-pending',
        'receipt_moysklad_id': 'receipt-id',
      },
      where: 'id=?',
      whereArgs: [lineA],
    );
    await expectLater(
      repository.updateSupplierCardDate(card, DateTime(2090, 3, 11)),
      throwsStateError,
    );
    await expectLater(
      repository.updateSupplierCardStatus(card, 'not_sent'),
      throwsStateError,
    );
    await expectLater(repository.deleteSupplierCard(card), throwsStateError);
    await expectLater(
      repository.changeRequestLines({lineA}, date: DateTime(2090, 3, 11)),
      throwsStateError,
    );
    await expectLater(repository.deleteLine(lineA), throwsStateError);
    expect(await repository.receiveLines([lineA]), 0);
    await expectLater(
      repository.updateReceiptResult(lineId: lineA, status: 'accepted'),
      throwsStateError,
    );
    await db.update(
      'business_operation_lines',
      {'received_at': 123, 'receipt_status': 'accepted'},
      where: 'id=?',
      whereArgs: [lineA],
    );
    await expectLater(repository.restoreAcceptedLine(lineA), throwsStateError);
    final protected = await row(lineA);
    expect(protected['receipt_moysklad_id'], 'receipt-id');
    expect(protected['receipt_status'], 'accepted');
  });

  test('physical invoice partial date change remains independent when dates reconverge', () async {
    final newOp = await split({lineA: 2, lineB: 9});
    final rows = await repository.operationsForDate(date);
    final originalKey = physicalInvoiceGroupId(
      rows.firstWhere((r) => r['operation_id'] == newOp)['operation_uid']
          as String?,
    );
    final chosen =
        rows.firstWhere((r) => r['operation_id'] == newOp)['line_id'] as int;
    await repository.changeRequestLines(
      {chosen},
      date: DateTime(2090, 3, 11),
      expectedDate: date,
    );
    final detached = (await repository.operationsForDate(DateTime(2090, 3, 11)))
        .single;
    final detachedKey = physicalInvoiceGroupId(
      detached['operation_uid'] as String?,
    );
    expect(detachedKey, isNotNull);
    expect(detachedKey, isNot(originalKey));
    await repository.changeRequestLines(
      {chosen},
      date: date,
      expectedDate: DateTime(2090, 3, 11),
    );
    final returned = (await repository.operationsForDate(date))
        .singleWhere((r) => r['line_id'] == chosen);
    expect(
      physicalInvoiceGroupId(returned['operation_uid'] as String?),
      detachedKey,
    );
    expect(
      await repository.linesForSupplierCard(
        returned['supplier_card_id'] as int,
      ),
      hasLength(1),
    );
  });

  test('overdue physical invoice cannot roll only unlocked sibling if another has a receipt', () async {
    final newOp = await split({lineA: 2, lineB: 9});
    final rows = await repository.operationsForDate(date);
    final key = physicalInvoiceGroupId(
      rows.firstWhere((r) => r['operation_id'] == newOp)['operation_uid']
          as String?,
    );
    final invoice = rows
        .where(
          (r) => physicalInvoiceGroupId(r['operation_uid'] as String?) == key,
        )
        .toList();
    for (final item in invoice) {
      await db.update(
        'business_operation_supplier_cards',
        {'calendar_date': '2000-01-01'},
        where: 'id=?',
        whereArgs: [item['supplier_card_id']],
      );
    }
    await db.update(
      'business_operation_lines',
      {'receipt_task_uid': 'physical-invoice-pending'},
      where: 'id=?',
      whereArgs: [invoice.first['line_id']],
    );
    await repository.operationsForDate(DateTime.now());
    final cards = await db.query(
      'business_operation_supplier_cards',
      where: 'id IN (?,?)',
      whereArgs: invoice.map((r) => r['supplier_card_id']).toList(),
    );
    expect(cards.map((r) => r['calendar_date']), everyElement('2000-01-01'));
    await db.update(
      'business_operation_lines',
      {
        'receipt_status': 'accepted',
        'received_at': 123,
        'receipt_moysklad_id': 'confirmed-remote',
      },
      where: 'id=?',
      whereArgs: [invoice.first['line_id']],
    );
    final otherCard = invoice.last['supplier_card_id'] as int;
    await expectLater(
      repository.updateSupplierCardDate(otherCard, date),
      throwsStateError,
    );
    await expectLater(
      repository.updateSupplierCardStatus(otherCard, 'not_sent'),
      throwsStateError,
    );
    await expectLater(
      repository.deleteSupplierCard(otherCard),
      throwsStateError,
    );
  });

  test(
    'draft actual piece quantity cannot be divided into fractional pieces',
    () async {
      await db.update(
        'business_operation_lines',
        {'receipt_quantity': 3},
        where: 'id=?',
        whereArgs: [lineA],
      );
      await expectLater(split({lineA: 0.5}), throwsStateError);
      expect((await row(lineA))['receipt_quantity'], 3);
    },
  );
}
