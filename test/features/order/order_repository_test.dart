import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/order/data/order_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Future<(AppDatabase, OrderRepository)> createOrderRepository() async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await database.database;
    final warehouseId = await db.insert('warehouses', {
      'moysklad_id': 'warehouse-1',
      'name': 'Склад 1',
    });
    final locationId = await db.insert('storage_locations', {
      'warehouse_id': warehouseId,
      'name': 'Место 1',
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
    final supplierId = await db.insert('suppliers', {
      'moysklad_id': 'supplier-1',
      'name': 'Поставщик 1',
    });
    Future<void> addProduct({
      required String id,
      required String name,
      int order = 1,
      String relevance = 'relevant',
      int archived = 0,
      int present = 1,
    }) async {
      await db.insert('products', {
        'moysklad_id': id,
        'name': name,
        'kind': 'product',
        'is_order': order,
        'relevance_status': relevance,
        'is_archived': archived,
        'is_present': present,
      });
    }

    await addProduct(id: 'order-1', name: 'Шуруп');
    await addProduct(id: 'order-2', name: 'Саморез');
    await addProduct(id: 'order-3', name: 'Гайка');
    await addProduct(id: 'order-4', name: 'Шайба');
    await addProduct(id: 'not-marked', name: 'Без маркера', order: 0);
    await addProduct(
      id: 'irrelevant',
      name: 'Не актуален',
      relevance: 'irrelevant',
    );
    await addProduct(id: 'archived', name: 'Архивный', archived: 1);
    await addProduct(id: 'missing', name: 'Удалён из каталога', present: 0);
    for (final product in await db.query('products')) {
      await db.insert('product_storage_assignments', {
        'product_id': product['id'],
        'warehouse_id': warehouseId,
        'storage_location_id': locationId,
        'assigned_at': DateTime.now().millisecondsSinceEpoch,
      });
      await db.insert('product_supplier_assignments', {
        'product_id': product['id'],
        'supplier_id': supplierId,
        'assigned_at': DateTime.now().millisecondsSinceEpoch,
      });
    }
    return (
      database,
      OrderRepository(
        database: database,
        warehouseJournal: WarehouseJournalRepository(database: database),
      ),
    );
  }

  test('draft contains all and only current relevant products marked for order', () async {
    final (database, repository) = await createOrderRepository();
    try {
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      final operation = (await (await database.database).query(
        'business_operations',
        where: 'id=?',
        whereArgs: [id],
      )).single;
      final createdAt = DateTime.fromMillisecondsSinceEpoch(
        operation['created_at'] as int,
      );
      final expectedCalendarDate = DateTime(
        createdAt.year,
        createdAt.month,
        createdAt.day + 1,
      );
      final expectedDateText =
          '${expectedCalendarDate.year.toString().padLeft(4, '0')}-${expectedCalendarDate.month.toString().padLeft(2, '0')}-${expectedCalendarDate.day.toString().padLeft(2, '0')}';
      expect(operation['calendar_date'], expectedDateText);
      final rows = await repository.lines(id);
      expect(rows, hasLength(4));
      expect(rows.map((row) => row['product_name_snapshot']).toSet(), {
        'Шуруп',
        'Саморез',
        'Гайка',
        'Шайба',
      });
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('draft quantity is persisted and completed order remains editable in history', () async {
    final (database, repository) = await createOrderRepository();
    try {
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      final row = (await repository.lines(id)).first;
      await repository.updateQuantity(
        operationId: id,
        lineId: row['id'] as int,
        quantity: 12.5,
      );
      await repository.completeDraft(id);

      final completed = await repository.completedOrders();
      expect(completed, hasLength(1));
      final savedLines = await repository.lines(id);
      expect(savedLines.first['quantity'], 12.5);
      await repository.updateQuantity(
        operationId: id,
        lineId: row['id'] as int,
        quantity: 20,
      );
      expect((await repository.lines(id)).first['quantity'], 20);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'at most three drafts can exist and deleting one frees a slot',
    () async {
      final (database, repository) = await createOrderRepository();
      try {
        final first = await repository.createDraft(
          selectedLocationsByWarehouse: {
            1: {1},
          },
        );
        await repository.createDraft(
          selectedLocationsByWarehouse: {
            1: {1},
          },
        );
        await repository.createDraft(
          selectedLocationsByWarehouse: {
            1: {1},
          },
        );
        expect(await repository.drafts(), hasLength(3));
        await expectLater(
          repository.createDraft(
            selectedLocationsByWarehouse: {
              1: {1},
            },
          ),
          throwsA(isA<StateError>()),
        );
        await repository.deleteOrder(first);
        await repository.createDraft(
          selectedLocationsByWarehouse: {
            1: {1},
          },
        );
        expect(await repository.drafts(), hasLength(3));
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('completed order can be deleted together with its lines', () async {
    final (database, repository) = await createOrderRepository();
    try {
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      await repository.completeDraft(id);
      await repository.deleteOrder(id);
      final journalEntries = await (await database.database).query(
        'warehouse_journal_entries',
        where: 'operation_id IS NULL AND state = ?',
        whereArgs: ['deleted'],
      );
      expect(journalEntries, hasLength(1));
      final snapshot = jsonDecode(
        journalEntries.single['snapshot_json'] as String,
      ) as Map<String, dynamic>;
      expect(snapshot['deleted_operation'], isA<Map<String, dynamic>>());
      expect(snapshot['deleted_lines'], isA<List<dynamic>>());
      final events = await (await database.database).query(
        'warehouse_journal_events',
        where: 'journal_entry_id = ? AND event_type = ?',
        whereArgs: [journalEntries.single['id'], 'operation_deleted'],
      );
      expect(events, hasLength(1));
      expect(await repository.completedOrders(), isEmpty);
      expect(await repository.lines(id), isEmpty);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
