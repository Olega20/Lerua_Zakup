import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('calendar export scopes keep selected day and original rows', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(database.close);
    final db = await database.database;
    Future<void> put(String type, String day, double quantity) async {
      final id = await db.insert('business_operations', {
        'operation_uid': 'export-$type-$day',
        'operation_type': type,
        'business_status': 'completed',
        'calendar_date': day,
        'created_at': 1,
        'updated_at': 1,
      });
      await db.insert('business_operation_lines', {
        'operation_id': id,
        'product_moysklad_id_snapshot': 'export-$type',
        'product_name_snapshot': 'Товар $type',
        'quantity': quantity,
        'uom_name_snapshot': 'кг',
        'warehouse_name_snapshot': 'Склад 1',
        'storage_location_name_snapshot': 'Полка 1',
      });
    }

    await put('purchase', '2090-02-01', 1.5);
    await put('order', '2090-02-01', 2.5);
    await put('transfer', '2090-02-01', 3.5);
    await put('order', '2090-02-02', 4.5);
    final date = DateTime(2090, 2, 1);
    final repository = CalendarRepository(database: database);
    final all = await repository.exportRowsForDate(date);
    expect(all, hasLength(3));
    final orders = await repository.exportRowsForDate(
      date,
      operationType: 'order',
    );
    final purchases = await repository.exportRowsForDate(
      date,
      operationType: 'purchase',
    );
    expect(orders, hasLength(1));
    expect(purchases, hasLength(1));
    expect(orders.single['quantity'], 2.5);
    expect(purchases.single['quantity'], 1.5);
    expect(orders.single['storage_location_name'], 'Полка 1');
    expect(purchases.single['calendar_date'], '2090-02-01');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('selected request lines retain identity and move atomically', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(database.close);
    final db = await database.database;
    final supplier1 = await db.insert('suppliers', {
      'moysklad_id': 'batch-supplier-1',
      'name': 'Поставщик 1',
      'relevance_status': 'current',
    });
    final supplier2 = await db.insert('suppliers', {
      'moysklad_id': 'batch-supplier-2',
      'name': 'Поставщик 2',
      'relevance_status': 'current',
    });
    final operation = await db.insert('business_operations', {
      'operation_uid': 'batch-purchase',
      'operation_type': 'purchase',
      'business_status': 'completed',
      'organization_name_snapshot': 'Исходная организация',
      'calendar_date': '2090-02-01',
      'created_at': 1,
      'updated_at': 2,
    });
    final sourceDate = DateTime(2090, 2, 1);
    final otherDate = DateTime(2090, 2, 2);
    final thirdDate = DateTime(2090, 2, 3);
    await db.insert('business_operation_supplier_cards', {
      'operation_id': operation,
      'supplier_id': supplier1,
      'calendar_date': '2090-02-01',
      'request_status': 'confirmed',
    });
    await db.insert('business_operation_supplier_cards', {
      'operation_id': operation,
      'supplier_id': supplier2,
      'calendar_date': '2090-02-02',
      'request_status': 'confirmed',
    });

    Future<int> line(int supplierId, String name) =>
        db.insert('business_operation_lines', {
          'operation_id': operation,
          'supplier_id': supplierId,
          'product_moysklad_id_snapshot': name,
          'product_name_snapshot': name,
          'quantity': 2,
          'uom_name_snapshot': 'шт',
        });

    final first = await line(supplier1, 'Первый');
    final second = await line(supplier1, 'Второй');
    final third = await line(supplier1, 'Третий');
    final other = await line(supplier2, 'Другой');
    final repository = CalendarRepository(database: database);
    final selected = {first, second};

    await db.update(
      'business_operation_lines',
      {'receipt_status': 'uncertain'},
      where: 'id=?',
      whereArgs: [second],
    );
    for (final date in [null, thirdDate]) {
      await expectLater(
        repository.changeRequestLines(
          selected,
          date: date,
          expectedDate: sourceDate,
        ),
        throwsStateError,
      );
    }
    expect(await repository.operationsForDate(sourceDate), hasLength(3));

    await db.update(
      'business_operation_lines',
      {'receipt_status': 'not_accepted'},
      where: 'id=?',
      whereArgs: [second],
    );
    await repository.changeRequestLines(
      selected,
      supplierId: supplier2,
      expectedDate: sourceDate,
    );
    final reassigned = await repository.operationsForDate(sourceDate);
    expect(reassigned, hasLength(3));
    expect(
      reassigned
          .where((row) => row['supplier_id'] == supplier2)
          .map((row) => row['line_id']),
      unorderedEquals(selected),
    );
    expect(
      (await repository.operationsForDate(otherDate)).single['line_id'],
      other,
    );

    await repository.changeRequestLines(
      selected,
      date: thirdDate,
      expectedDate: sourceDate,
    );
    expect(
      (await repository.operationsForDate(sourceDate)).single['line_id'],
      third,
    );
    final moved = await repository.operationsForDate(thirdDate);
    expect(moved.map((row) => row['line_id']), unorderedEquals(selected));
    expect(moved.map((row) => row['quantity']), everyElement(2));
    expect(moved.map((row) => row['request_status']), everyElement('not_sent'));
    await repository.changeRequestLines(selected, expectedDate: thirdDate);
    expect(await repository.operationsForDate(thirdDate), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('supplier reassignment retains a confirmed destination card', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(database.close);
    final db = await database.database;
    final date = DateTime(2090, 3, 10);
    final operationId = await db.insert('business_operations', {
      'operation_uid': 'confirmed-destination',
      'operation_type': 'purchase',
      'business_status': 'completed',
      'calendar_date': '2090-03-10',
      'created_at': 1,
      'updated_at': 2,
    });
    final cards = <int>[];
    final lines = <int>[];
    final suppliers = <int>[];
    for (var index = 0; index < 2; index++) {
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'supplier-$index',
        'name': 'Поставщик $index',
      });
      suppliers.add(supplierId);
      cards.add(
        await db.insert('business_operation_supplier_cards', {
          'operation_id': operationId,
          'supplier_id': supplierId,
          'calendar_date': '2090-03-10',
          'request_status': index == 0 ? 'not_sent' : 'confirmed',
        }),
      );
      lines.add(
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'supplier_id': supplierId,
          'product_moysklad_id_snapshot': 'product-$index',
          'product_name_snapshot': 'Товар $index',
          'quantity': 1,
          'uom_name_snapshot': 'шт',
          if (index == 1) 'receipt_task_uid': 'pending-receipt',
        }),
      );
    }

    final repository = CalendarRepository(database: database);
    await repository.changeRequestLines(
      {lines.first},
      supplierId: suppliers.last,
      expectedDate: date,
    );
    final visible = await repository.operationsForDate(date);
    final existing = visible.singleWhere((row) => row['line_id'] == lines.last);
    expect(existing['supplier_card_id'], cards.last);
    expect(existing['operation_id'], operationId);
    expect(existing['request_status'], 'confirmed');
    expect(existing['receipt_task_uid'], 'pending-receipt');
    final changed = visible.singleWhere((row) => row['line_id'] == lines.first);
    expect(changed['operation_id'], isNot(operationId));
    expect(changed['supplier_id'], suppliers.last);
    expect(changed['request_status'], 'not_sent');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'moving every unassigned line keeps the operation and journal',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      final db = await database.database;
      final sourceDate = DateTime(2090, 3, 11);
      final targetDate = DateTime(2090, 3, 12);
      final operationId = await db.insert('business_operations', {
        'operation_uid': 'unassigned-move',
        'operation_type': 'order',
        'business_status': 'completed',
        'calendar_date': '2090-03-11',
        'created_at': 1,
        'updated_at': 2,
      });
      final journalId = await db.insert('warehouse_journal_entries', {
        'entry_uid': 'unassigned-move-event',
        'entry_type': 'order',
        'operation_id': operationId,
        'state': 'prepared',
        'summary': 'Заказ',
        'created_at': 1,
        'updated_at': 2,
      });
      final lines = <int>{};
      for (var index = 0; index < 2; index++) {
        lines.add(
          await db.insert('business_operation_lines', {
            'operation_id': operationId,
            'product_moysklad_id_snapshot': 'unassigned-$index',
            'product_name_snapshot': 'Товар $index',
            'quantity': 1,
            'uom_name_snapshot': 'шт',
          }),
        );
      }
      final repository = CalendarRepository(database: database);
      await repository.changeRequestLines(
        lines,
        date: targetDate,
        expectedDate: sourceDate,
      );

      expect(await repository.operationsForDate(sourceDate), isEmpty);
      final moved = await repository.operationsForDate(targetDate);
      expect(
        moved.map((row) => row['operation_id']),
        everyElement(operationId),
      );
      expect(
        moved.map((row) => row['operation_uid']),
        everyElement('unassigned-move'),
      );
      expect(moved.map((row) => row['line_id']), unorderedEquals(lines));
      final entries = await db.query(
        'warehouse_journal_entries',
        where: 'id=?',
        whereArgs: [journalId],
      );
      expect(entries.single['operation_id'], operationId);
      expect(entries.single['state'], 'prepared');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('calendar line deletion waits for a concurrent SQLite writer', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lerua-calendar-delete-busy-',
    );
    final path = '${directory.path}${Platform.pathSeparator}calendar.db';
    final first = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    final second = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    final releaseWriter = Completer<void>();
    try {
      final firstDb = await first.database;
      final secondDb = await second.database;
      final operationId = await firstDb.insert('business_operations', {
        'operation_uid': 'calendar-delete-busy',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'payload_json': '{}',
        'created_at': 1,
        'updated_at': 1,
      });
      final lineId = await firstDb.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'calendar-delete-product',
        'product_name_snapshot': 'Товар для удаления',
        'quantity': 1,
        'uom_name_snapshot': 'шт',
      });

      final writer = secondDb.transaction((txn) async {
        await txn.insert('app_settings', {
          'key': 'hold_calendar_delete_write',
          'value': '1',
          'updated_at': 1,
        });
        await releaseWriter.future;
      });
      final releaseTimer =
          Future<void>.delayed(const Duration(milliseconds: 150)).then((_) {
            if (!releaseWriter.isCompleted) releaseWriter.complete();
          });

      await CalendarRepository(database: first).deleteLine(lineId);
      await releaseTimer;
      await writer;

      final remaining = await firstDb.query(
        'business_operation_lines',
        where: 'id=?',
        whereArgs: [lineId],
      );
      expect(remaining, isEmpty);
    } finally {
      if (!releaseWriter.isCompleted) releaseWriter.complete();
      await first.close();
      await second.close();
      await directory.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'quick calendar request creates dated lines and supplier card atomically',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final warehouseId = await db.insert('warehouses', {
          'moysklad_id': 'quick-calendar-warehouse',
          'name': 'Основной склад',
        });
        final locationId = await db.insert('storage_locations', {
          'warehouse_id': warehouseId,
          'name': 'Основное хранение',
          'created_at': 1,
          'updated_at': 1,
        });
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'quick-calendar-supplier',
          'name': 'Поставщик для быстрой заявки',
        });
        final productId = await db.insert('products', {
          'moysklad_id': 'quick-calendar-product',
          'name': 'Товар для быстрой заявки',
          'kind': 'product',
          'uom_name': 'шт',
          'is_order': 1,
        });
        await db.insert('product_storage_assignments', {
          'product_id': productId,
          'warehouse_id': warehouseId,
          'storage_location_id': locationId,
          'assigned_at': 1,
        });
        await db.insert('product_supplier_assignments', {
          'product_id': productId,
          'supplier_id': supplierId,
          'assigned_at': 1,
        });

        final repository = CalendarRepository(database: database);
        await expectLater(
          repository.createQuickRequest(
            date: DateTime(2026, 12, 21),
            operationType: 'order',
            warehouseId: warehouseId,
            items: [
              {'product_id': productId, 'quantity': 1},
              {'product_id': productId + 999, 'quantity': 1},
            ],
          ),
          throwsA(isA<StateError>()),
        );
        expect(await db.query('business_operations'), isEmpty);

        final operationId = await repository.createQuickRequest(
          date: DateTime(2026, 12, 21),
          operationType: 'order',
          warehouseId: warehouseId,
          items: [
            {'product_id': productId, 'quantity': 3.5},
          ],
        );

        final rows = await repository.operationsForDate(DateTime(2026, 12, 21));
        expect(rows, hasLength(1));
        expect(rows.single['operation_id'], operationId);
        expect(rows.single['operation_type'], 'order');
        expect(rows.single['calendar_date'], '2026-12-21');
        expect(
          rows.single['product_name_snapshot'],
          'Товар для быстрой заявки',
        );
        expect(rows.single['calendar_quantity'], 3.5);
        expect(rows.single['warehouse_name_snapshot'], 'Основной склад');
        expect(rows.single['supplier_id'], supplierId);
        expect(rows.single['request_status'], 'not_sent');
        expect(
          await repository.linesForSupplierCard(
            rows.single['supplier_card_id'] as int,
          ),
          hasLength(1),
        );
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'splitting mixed supplier requests preserves source documents and statuses',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'split-supplier',
          'name': 'Поставщик разделения',
        });
        final firstWarehouse = await db.insert('warehouses', {
          'moysklad_id': 'split-warehouse-1',
          'name': 'Склад 1',
        });
        final firstLocation = await db.insert('storage_locations', {
          'warehouse_id': firstWarehouse,
          'name': 'Хранение 1',
          'created_at': 1,
          'updated_at': 1,
        });
        final firstProduct = await db.insert('products', {
          'moysklad_id': 'split-product-1',
          'name': 'Товар 1',
          'kind': 'product',
          'uom_name': 'шт',
          'is_order': 1,
        });
        await db.insert('product_storage_assignments', {
          'product_id': firstProduct,
          'warehouse_id': firstWarehouse,
          'storage_location_id': firstLocation,
          'assigned_at': 1,
        });
        await db.insert('product_supplier_assignments', {
          'product_id': firstProduct,
          'supplier_id': supplierId,
          'assigned_at': 1,
        });

        final secondWarehouse = await db.insert('warehouses', {
          'moysklad_id': 'split-warehouse-2',
          'name': 'Склад 2',
        });
        final secondLocation = await db.insert('storage_locations', {
          'warehouse_id': secondWarehouse,
          'name': 'Хранение 2',
          'created_at': 1,
          'updated_at': 1,
        });
        final secondProduct = await db.insert('products', {
          'moysklad_id': 'split-product-2',
          'name': 'Товар 2',
          'kind': 'product',
          'uom_name': 'кг',
          'is_order': 1,
        });
        await db.insert('product_storage_assignments', {
          'product_id': secondProduct,
          'warehouse_id': secondWarehouse,
          'storage_location_id': secondLocation,
          'assigned_at': 1,
        });
        await db.insert('product_supplier_assignments', {
          'product_id': secondProduct,
          'supplier_id': supplierId,
          'assigned_at': 1,
        });

        final repository = CalendarRepository(database: database);
        final originalOperationId = await repository.createQuickRequest(
          date: DateTime(2026, 12, 22),
          operationType: 'order',
          warehouseId: firstWarehouse,
          items: [
            {'product_id': firstProduct, 'quantity': 2},
          ],
        );
        final secondOriginalOperationId = await repository.createQuickRequest(
          date: DateTime(2026, 12, 22),
          operationType: 'order',
          warehouseId: secondWarehouse,
          items: [
            {'product_id': secondProduct, 'quantity': 4},
          ],
        );
        final card = (await repository.operationsForDate(
          DateTime(2026, 12, 22),
        )).first;
        final cardId = card['supplier_card_id'] as int;
        await repository.updateSupplierCardStatus(cardId, 'confirmed');
        await db.update(
          'business_operations',
          {
            'operation_type': 'purchase',
            'organization_moysklad_id_snapshot': 'split-org-2',
            'organization_name_snapshot': 'Организация 2',
            'payload_json': '{"source":"different_document","id":"source-2"}',
          },
          where: 'id=?',
          whereArgs: [secondOriginalOperationId],
        );
        final secondCard = (await db.query(
          'business_operation_supplier_cards',
          where: 'operation_id=? AND supplier_id=?',
          whereArgs: [secondOriginalOperationId, supplierId],
        )).single;
        await db.update(
          'business_operation_supplier_cards',
          {'request_status': 'not_confirmed'},
          where: 'id=?',
          whereArgs: [secondCard['id']],
        );

        expect(
          await repository.splitSupplierRequestsByWarehouse(
            supplierId: supplierId,
            date: DateTime(2026, 12, 22),
          ),
          2,
        );

        final rows = await repository.operationsForDate(DateTime(2026, 12, 22));
        expect(rows, hasLength(2));
        expect(rows.map((row) => row['operation_id']).toSet(), hasLength(2));
        expect(rows.map((row) => row['warehouse_id']).toSet(), {
          firstWarehouse,
          secondWarehouse,
        });
        expect(rows.map((row) => row['line_id']).toSet(), hasLength(2));
        expect(rows.map((row) => row['operation_type']).toSet(), {
          'order',
          'purchase',
        });
        expect(rows.map((row) => row['request_status']).toSet(), {
          'confirmed',
          'not_confirmed',
        });
        expect(
          rows.every((row) => row['calendar_date'] == '2026-12-22'),
          isTrue,
        );
        final splitOperationIds = rows
            .map((row) => row['operation_id'] as int)
            .toList();
        final splitOperations = await db.query(
          'business_operations',
          where: 'id IN (?,?)',
          whereArgs: splitOperationIds,
        );
        expect(
          splitOperations.map((row) => row['organization_name_snapshot']),
          contains('Организация 2'),
        );
        expect(
          splitOperations.map((row) => row['payload_json']),
          contains('{"source":"different_document","id":"source-2"}'),
        );
        expect(
          await db.query(
            'business_operations',
            where: 'id IN (?,?)',
            whereArgs: [originalOperationId, secondOriginalOperationId],
          ),
          isEmpty,
        );
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('receiving marks only selected purchase/order lines and preserves unreceived lines', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'receive-supplier',
        'name': 'Поставщик',
      });
      final operationId = await db.insert('business_operations', {
        'operation_uid': 'receive-test',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-12-01',
        'created_at': 1,
        'updated_at': 2,
      });
      final first = await db.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'receive-1',
        'product_name_snapshot': 'Товар 1',
        'quantity': 2,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик',
      });
      final second = await db.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'receive-2',
        'product_name_snapshot': 'Товар 2',
        'quantity': 3,
        'uom_name_snapshot': '\u043a\u0433',
        'display_quantity': 1.5,
        'display_uom_name_snapshot': '\u043f\u0430\u043a',
        'conversion_factor_snapshot': 2,
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик',
      });
      final repository = CalendarRepository(database: database);
      final card = (await repository.operationsForDate(DateTime(2026, 12, 1)))
          .first;
      final changed = await repository.receiveLines([
        first,
      ], receivedAt: DateTime(2026, 12, 1, 10));
      expect(changed, 1);
      expect(await repository.receiveLines([first]), 0);
      final rows = await repository.operationsForDate(DateTime(2026, 12, 1));
      expect(rows, hasLength(2));
      expect(
        rows.singleWhere((row) => row['line_id'] == first)['received_at'],
        isNotNull,
      );
      expect(
        rows.singleWhere((row) => row['line_id'] == second)['received_at'],
        isNull,
      );
      expect(
        (await repository.linesForSupplierCard(card['supplier_card_id'] as int))
            .map((row) => row['id']),
        [second],
      );
      expect(await repository.receiveLines([second]), 1);
      final allReceived = await repository.operationsForDate(
        DateTime(2026, 12, 1),
      );
      expect(allReceived.every((row) => row['received_at'] != null), isTrue);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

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
        'uom_name_snapshot': '\u043a\u0433',
        'display_quantity': 1.5,
        'display_uom_name_snapshot': '\u043f\u0430\u043a',
        'conversion_factor_snapshot': 2,
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик 1',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад 1',
      });

      await db.insert('business_operation_lines', {
        'operation_id': secondOperationId,
        'product_moysklad_id_snapshot': 'product-zero',
        'product_name_snapshot': 'Нулевой товар',
        'quantity': 0,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик 1',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад 1',
      });
      final zeroOnlyOperationId = await db.insert('business_operations', {
        'operation_uid': 'zero-only-calendar-test',
        'operation_type': 'transfer',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-11-30',
        'created_at': 5,
        'updated_at': 6,
      });
      await db.insert('business_operation_lines', {
        'operation_id': zeroOnlyOperationId,
        'product_moysklad_id_snapshot': 'product-zero-only',
        'product_name_snapshot': 'Только нулевой товар',
        'quantity': 0,
        'uom_name_snapshot': 'шт',
        'supplier_id': secondSupplierId,
        'supplier_name_snapshot': 'Поставщик 2',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад 1',
      });

      final transferOperationId = await db.insert('business_operations', {
        'operation_uid': 'transfer-calendar-test',
        'operation_type': 'transfer',
        'business_status': 'completed',
        'organization_name_snapshot': 'Организация 1',
        'payload_json':
            '{"name":"","destination_warehouse_name":"Склад назначения"}',
        'calendar_date': '2026-12-02',
        'created_at': 7,
        'updated_at': 8,
      });
      await db.insert('business_operation_lines', {
        'operation_id': transferOperationId,
        'product_moysklad_id_snapshot': 'transfer-product',
        'product_name_snapshot': 'Перемещаемый товар',
        'quantity': 8,
        'uom_name_snapshot': 'шт',
        'warehouse_id': warehouseId,
        'warehouse_name_snapshot': 'Склад источник',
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

      final transferRows = await repository.operationsForDate(
        DateTime(2026, 12, 2),
      );
      expect(transferRows, hasLength(1));
      expect(transferRows.single['operation_type'], 'transfer');
      expect(transferRows.single['supplier_id'], isNull);
      expect(
        transferRows.single['operation_payload_json'],
        contains('Склад назначения'),
      );
      expect(transferRows.single['warehouse_name_snapshot'], 'Склад источник');
      expect(transferRows.single['calendar_quantity'], 8);

      final customUnitLine = rows.singleWhere(
        (row) => row['product_moysklad_id_snapshot'] == 'product-2',
      );
      expect(customUnitLine['calendar_quantity'], 1.5);
      expect(
        customUnitLine['calendar_uom_name_snapshot'],
        '\u043f\u0430\u043a',
      );

      final cardId = rows.first['supplier_card_id'] as int;
      final cardLines = await repository.linesForSupplierCard(cardId);
      expect(cardLines, hasLength(2));
      final customCardLine = cardLines.singleWhere(
        (row) => row['product_moysklad_id_snapshot'] == 'product-2',
      );
      expect(customCardLine['calendar_quantity'], 1.5);
      expect(
        customCardLine['calendar_uom_name_snapshot'],
        '\u043f\u0430\u043a',
      );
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
  test(
    'completed purchase without supplier remains visible in calendar',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final operationId = await db.insert('business_operations', {
          'operation_uid': 'purchase-without-supplier',
          'operation_type': 'purchase',
          'business_status': 'completed',
          'payload_json': '{}',
          'calendar_date': '2026-12-03',
          'created_at': 1,
          'updated_at': 2,
        });
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'product-no-supplier',
          'product_name_snapshot': 'Товар без поставщика',
          'quantity': 4,
          'uom_name_snapshot': 'шт',
          'supplier_id': null,
          'supplier_name_snapshot': null,
        });

        final rows = await CalendarRepository(database: database)
            .operationsForDate(DateTime(2026, 12, 3));

        expect(rows, hasLength(1));
        expect(rows.single['product_name_snapshot'], 'Товар без поставщика');
        expect(rows.single['supplier_id'], isNull);
        expect(rows.single['supplier_card_id'], isNull);
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  test('creates supplier cards only for the requested calendar date', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'lazy-card-supplier',
        'name': 'Поставщик',
      });
      Future<int> addOperation(String uid, String date, int timestamp) async {
        final operationId = await db.insert('business_operations', {
          'operation_uid': uid,
          'operation_type': 'purchase',
          'business_status': 'completed',
          'payload_json': '{}',
          'calendar_date': date,
          'created_at': timestamp,
          'updated_at': timestamp,
        });
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': '$uid-product',
          'product_name_snapshot': uid,
          'quantity': 1,
          'uom_name_snapshot': 'шт',
          'supplier_id': supplierId,
          'supplier_name_snapshot': 'Поставщик',
        });
        return operationId;
      }

      final firstOperation = await addOperation('first-date', '2026-12-10', 1);
      final secondOperation = await addOperation(
        'second-date',
        '2026-12-11',
        2,
      );
      final repository = CalendarRepository(database: database);

      expect(
        await repository.operationsForDate(DateTime(2026, 12, 10)),
        hasLength(1),
      );
      var cards = await db.query(
        'business_operation_supplier_cards',
        orderBy: 'operation_id',
      );
      expect(cards, hasLength(1));
      expect(cards.single['operation_id'], firstOperation);

      expect(
        await repository.operationsForDate(DateTime(2026, 12, 11)),
        hasLength(1),
      );
      cards = await db.query(
        'business_operation_supplier_cards',
        orderBy: 'operation_id',
      );
      expect(cards, hasLength(2));
      expect(cards.map((row) => row['operation_id']), [
        firstOperation,
        secondOperation,
      ]);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('parallel calendar loads on separate connections tolerate SQLite write contention', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lerua-calendar-busy-',
    );
    final path = '${directory.path}${Platform.pathSeparator}calendar.db';
    final firstDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    final secondDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    try {
      final db = await firstDatabase.database;
      await secondDatabase.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'busy-calendar-supplier',
        'name': 'Поставщик для параллельной загрузки',
      });
      final operationId = await db.insert('business_operations', {
        'operation_uid': 'busy-calendar-operation',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-12-14',
        'created_at': 1,
        'updated_at': 1,
      });
      await db.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'busy-calendar-product',
        'product_name_snapshot': 'Товар',
        'quantity': 1,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик для параллельной загрузки',
      });

      final firstRepository = CalendarRepository(database: firstDatabase);
      final secondRepository = CalendarRepository(database: secondDatabase);
      final results = await Future.wait(
        List.generate(
          12,
          (index) => (index.isEven ? firstRepository : secondRepository)
              .operationsForDate(DateTime(2026, 12, 14)),
        ),
      );

      expect(results, everyElement(hasLength(1)));
      final cards = await db.query(
        'business_operation_supplier_cards',
        where: 'supplier_id=? AND calendar_date=?',
        whereArgs: [supplierId, '2026-12-14'],
      );
      expect(cards, hasLength(1));
    } finally {
      await firstDatabase.close();
      await secondDatabase.close();
      await directory.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('accepted calendar line can be restored to the pending list', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'restore-supplier',
        'name': 'Поставщик',
      });
      final operationId = await db.insert('business_operations', {
        'operation_uid': 'restore-operation',
        'operation_type': 'purchase',
        'business_status': 'completed',
        'payload_json': '{}',
        'created_at': 1,
        'updated_at': 1,
      });
      final lineId = await db.insert('business_operation_lines', {
        'operation_id': operationId,
        'product_moysklad_id_snapshot': 'restore-product',
        'product_name_snapshot': 'Товар',
        'quantity': 1,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик',
        'received_at': 123,
        'receipt_status': 'accepted',
        'receipt_task_uid': 'old-task',
        'receipt_moysklad_id': 'old-doc',
      });
      await db.insert('business_operation_supplier_cards', {
        'operation_id': operationId,
        'supplier_id': supplierId,
        'calendar_date': '2026-12-19',
        'request_status': 'confirmed',
      });
      final repository = CalendarRepository(database: database);
      await repository.restoreAcceptedLine(lineId);
      final line = (await db.query(
        'business_operation_lines',
        where: 'id=?',
        whereArgs: [lineId],
      )).single;
      expect(line['received_at'], isNull);
      expect(line['receipt_status'], 'not_accepted');
      expect(line['receipt_task_uid'], isNull);
      expect(line['receipt_moysklad_id'], isNull);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'supplier cards can be merged only for the same supplier and date',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'merge-supplier',
          'name': 'Поставщик',
        });
        final cardIds = <int>[];
        final lineIds = <int>[];
        for (var index = 0; index < 2; index++) {
          final operationId = await db.insert('business_operations', {
            'operation_uid': 'merge-operation-$index',
            'operation_type': 'order',
            'business_status': 'completed',
            'payload_json': '{}',
            'created_at': 1,
            'updated_at': 1,
          });
          cardIds.add(
            await db.insert('business_operation_supplier_cards', {
              'operation_id': operationId,
              'supplier_id': supplierId,
              'calendar_date': '2026-12-19',
              'request_status': 'confirmed',
            }),
          );
          lineIds.add(
            await db.insert('business_operation_lines', {
              'operation_id': operationId,
              'product_moysklad_id_snapshot': 'merge-product-$index',
              'product_name_snapshot': 'Товар $index',
              'quantity': 1,
              'uom_name_snapshot': 'шт',
              'supplier_id': supplierId,
              'supplier_name_snapshot': 'Поставщик',
            }),
          );
        }
        final repository = CalendarRepository(database: database);
        await repository.mergeSupplierCards(cardIds);
        final lines = await db.query('business_operation_lines');
        expect(lines, hasLength(2));
        expect(lines.map((line) => line['operation_id']).toSet(), hasLength(1));
        expect(
          await db.query('business_operation_supplier_cards'),
          hasLength(1),
        );
        expect(
          (await db.query('business_operation_supplier_cards'))
              .single['request_status'],
          'not_sent',
        );
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'deleting supplier card removes all supplier lines from its calendar entry',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'delete-card-supplier',
          'name': 'Поставщик',
        });
        final operationId = await db.insert('business_operations', {
          'operation_uid': 'delete-card-operation',
          'operation_type': 'order',
          'business_status': 'completed',
          'payload_json': '{}',
          'created_at': 1,
          'updated_at': 1,
        });
        final cardId = await db.insert('business_operation_supplier_cards', {
          'operation_id': operationId,
          'supplier_id': supplierId,
          'calendar_date': '2026-12-19',
          'request_status': 'not_sent',
        });
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'delete-card-product',
          'product_name_snapshot': 'Товар',
          'quantity': 1,
          'uom_name_snapshot': 'шт',
          'supplier_id': supplierId,
          'supplier_name_snapshot': 'Поставщик',
        });
        await CalendarRepository(database: database).deleteSupplierCard(cardId);
        expect(await db.query('business_operation_supplier_cards'), isEmpty);
        expect(await db.query('business_operation_lines'), isEmpty);
        expect(await db.query('business_operations'), isEmpty);
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'unreceived supplier entries roll forward to the requested calendar day',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'roll-supplier',
          'name': 'Поставщик',
        });
        final today = DateTime.now();
        final todayKey =
            '${today.year.toString().padLeft(4, '0')}-'
            '${today.month.toString().padLeft(2, '0')}-'
            '${today.day.toString().padLeft(2, '0')}';
        final overdue = today.subtract(const Duration(days: 1));
        final overdueKey =
            '${overdue.year.toString().padLeft(4, '0')}-'
            '${overdue.month.toString().padLeft(2, '0')}-'
            '${overdue.day.toString().padLeft(2, '0')}';
        final operationId = await db.insert('business_operations', {
          'operation_uid': 'roll-operation',
          'operation_type': 'order',
          'business_status': 'completed',
          'payload_json': '{}',
          'calendar_date': overdueKey,
          'created_at': 1,
          'updated_at': 1,
        });
        await db.insert('business_operation_supplier_cards', {
          'operation_id': operationId,
          'supplier_id': supplierId,
          'calendar_date': overdueKey,
          'request_status': 'not_sent',
        });
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'roll-product',
          'product_name_snapshot': 'Товар',
          'quantity': 1,
          'uom_name_snapshot': 'шт',
          'supplier_id': supplierId,
          'supplier_name_snapshot': 'Поставщик',
        });
        await CalendarRepository(database: database).operationsForDate(today);
        final card = (await db.query('business_operation_supplier_cards'))
            .single;
        expect(card['calendar_date'], todayKey);
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  test(
    'sharing a legacy split supplier card is isolated by its operation',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final supplierId = await db.insert('suppliers', {
          'moysklad_id': 'share-multi-warehouse-supplier',
          'name': 'Поставщик двух складов',
        });
        final firstWarehouse = await db.insert('warehouses', {
          'moysklad_id': 'share-warehouse-1',
          'name': 'Первый склад',
        });
        final secondWarehouse = await db.insert('warehouses', {
          'moysklad_id': 'share-warehouse-2',
          'name': 'Второй склад',
        });
        final cardIds = <int>[];
        for (var index = 0; index < 2; index++) {
          final warehouseId = index == 0 ? firstWarehouse : secondWarehouse;
          final operationId = await db.insert('business_operations', {
            'operation_uid': 'calendar-split-share-$index',
            'operation_type': 'order',
            'business_status': 'completed',
            'payload_json': '{}',
            'calendar_date': '2026-12-21',
            'created_at': 1,
            'updated_at': 1,
          });
          cardIds.add(
            await db.insert('business_operation_supplier_cards', {
              'operation_id': operationId,
              'supplier_id': supplierId,
              'calendar_date': '2026-12-21',
              'request_status': 'not_sent',
            }),
          );
          await db.insert('business_operation_lines', {
            'operation_id': operationId,
            'product_moysklad_id_snapshot': 'share-product-$index',
            'product_name_snapshot': 'Товар склада ${index + 1}',
            'quantity': index + 1,
            'uom_name_snapshot': 'шт',
            'supplier_id': supplierId,
            'supplier_name_snapshot': 'Поставщик двух складов',
            'warehouse_id': warehouseId,
            'warehouse_name_snapshot': index == 0
                ? 'Первый склад'
                : 'Второй склад',
          });
        }

        final lines = await CalendarRepository(database: database)
            .linesForSupplierCard(cardIds.first);
        expect(lines, hasLength(1));
        expect(lines.single['warehouse_id'], firstWarehouse);
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('ordinary supplier card shares all same-supplier same-date requests regardless of timestamp', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'card-isolation-supplier',
        'name': 'Card isolation supplier',
      });
      final cardIds = <int>[];
      for (var index = 0; index < 2; index++) {
        final operationId = await db.insert('business_operations', {
          'operation_uid': 'card-isolation-operation-$index',
          'operation_type': 'purchase',
          'business_status': 'completed',
          'payload_json': '{}',
          'calendar_date': '2026-12-18',
          'created_at': index + 1,
          'updated_at': index + 1,
        });
        cardIds.add(
          await db.insert('business_operation_supplier_cards', {
            'operation_id': operationId,
            'supplier_id': supplierId,
            'calendar_date': '2026-12-18',
            'request_status': 'not_sent',
          }),
        );
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'card-isolation-product-$index',
          'product_name_snapshot': 'Product $index',
          'quantity': index + 1,
          'uom_name_snapshot': 'pcs',
          'supplier_id': supplierId,
          'supplier_name_snapshot': 'Card isolation supplier',
        });
      }

      final repository = CalendarRepository(database: database);
      final selectedLines = await repository.linesForSupplierCard(
        cardIds.first,
      );
      expect(selectedLines, hasLength(2));
      expect(
        selectedLines.map((l) => l['product_moysklad_id_snapshot']),
        unorderedEquals([
          'card-isolation-product-0',
          'card-isolation-product-1',
        ]),
      );
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('splitting combines compatible source rows by warehouse, not storage location', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await database.database;
      final supplierId = await db.insert('suppliers', {
        'moysklad_id': 'warehouse-only-supplier',
        'name': 'Поставщик',
      });
      final warehouseId = await db.insert('warehouses', {
        'moysklad_id': 'warehouse-only-store',
        'name': 'Основной склад',
      });
      final firstLocation = await db.insert('storage_locations', {
        'warehouse_id': warehouseId,
        'name': 'Стеллаж А',
        'created_at': 1,
        'updated_at': 1,
      });
      final secondLocation = await db.insert('storage_locations', {
        'warehouse_id': warehouseId,
        'name': 'Стеллаж Б',
        'created_at': 1,
        'updated_at': 1,
      });

      for (var index = 0; index < 2; index++) {
        final operationId = await db.insert('business_operations', {
          'operation_uid': 'warehouse-only-source-$index',
          'operation_type': 'order',
          'business_status': 'completed',
          'payload_json': '{}',
          'calendar_date': '2026-12-23',
          'created_at': index + 1,
          'updated_at': index + 1,
        });
        await db.insert('business_operation_supplier_cards', {
          'operation_id': operationId,
          'supplier_id': supplierId,
          'calendar_date': '2026-12-23',
          'request_status': 'not_sent',
        });
        await db.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_moysklad_id_snapshot': 'warehouse-only-product-$index',
          'product_name_snapshot': 'Товар $index',
          'quantity': index + 1,
          'uom_name_snapshot': 'шт',
          'supplier_id': supplierId,
          'supplier_name_snapshot': 'Поставщик',
          'warehouse_id': warehouseId,
          'warehouse_name_snapshot': 'Основной склад',
          'storage_location_id': index == 0 ? firstLocation : secondLocation,
        });
      }

      final otherWarehouseId = await db.insert('warehouses', {
        'moysklad_id': 'warehouse-only-store-2',
        'name': 'Дополнительный склад',
      });
      final otherOperationId = await db.insert('business_operations', {
        'operation_uid': 'warehouse-only-source-other',
        'operation_type': 'order',
        'business_status': 'completed',
        'payload_json': '{}',
        'calendar_date': '2026-12-23',
        'created_at': 3,
        'updated_at': 3,
      });
      await db.insert('business_operation_supplier_cards', {
        'operation_id': otherOperationId,
        'supplier_id': supplierId,
        'calendar_date': '2026-12-23',
        'request_status': 'not_sent',
      });
      await db.insert('business_operation_lines', {
        'operation_id': otherOperationId,
        'product_moysklad_id_snapshot': 'warehouse-only-product-other',
        'product_name_snapshot': 'Товар другого склада',
        'quantity': 1,
        'uom_name_snapshot': 'шт',
        'supplier_id': supplierId,
        'supplier_name_snapshot': 'Поставщик',
        'warehouse_id': otherWarehouseId,
        'warehouse_name_snapshot': 'Дополнительный склад',
      });

      final repository = CalendarRepository(database: database);
      expect(
        await repository.splitSupplierRequestsByWarehouse(
          supplierId: supplierId,
          date: DateTime(2026, 12, 23),
        ),
        2,
      );

      final rows = await repository.operationsForDate(DateTime(2026, 12, 23));
      expect(rows, hasLength(3));
      expect(rows.map((row) => row['operation_id']).toSet(), hasLength(2));
      expect(rows.map((row) => row['warehouse_id']).toSet(), {
        warehouseId,
        otherWarehouseId,
      });
      expect(rows.map((row) => row['product_moysklad_id_snapshot']).toSet(), {
        'warehouse-only-product-0',
        'warehouse-only-product-1',
        'warehouse-only-product-other',
      });
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
