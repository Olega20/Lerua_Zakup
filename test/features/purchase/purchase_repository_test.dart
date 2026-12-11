import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Future<(AppDatabase, PurchaseRepository)> createRepository() async {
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
      int purchase = 1,
      String relevance = 'relevant',
      int archived = 0,
      int present = 1,
    }) async {
      await db.insert('products', {
        'moysklad_id': id,
        'name': name,
        'kind': 'product',
        'is_purchase': purchase,
        'relevance_status': relevance,
        'is_archived': archived,
        'is_present': present,
      });
    }

    await addProduct(id: 'purchase-1', name: 'Шуруп');
    await addProduct(id: 'purchase-2', name: 'Саморез');
    await addProduct(id: 'purchase-3', name: 'Гайка');
    await addProduct(id: 'purchase-4', name: 'Шайба');
    await addProduct(id: 'not-marked', name: 'Без маркера', purchase: 0);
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
      PurchaseRepository(
        database: database,
        warehouseJournal: WarehouseJournalRepository(database: database),
      ),
    );
  }

  test('draft contains all and only current relevant products marked for purchase', () async {
    final (database, repository) = await createRepository();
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
        createdAt.day + 0,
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

  test('draft quantity is persisted and completed purchase remains editable in history', () async {
    final (database, repository) = await createRepository();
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
        displayQuantity: 5,
        displayUomName: '\u043f\u0430\u043a',
        customUnitId: 7,
        conversionFactor: 2.5,
      );
      await repository.completeDraft(id);

      final completed = await repository.completedPurchases();
      expect(completed, hasLength(1));
      final savedLines = await repository.lines(id);
      expect(savedLines.first['quantity'], 12.5);
      expect(savedLines.first['display_quantity'], 5);
      expect(
        savedLines.first['display_uom_name_snapshot'],
        '\u043f\u0430\u043a',
      );
      expect(savedLines.first['custom_unit_id_snapshot'], 7);
      expect(savedLines.first['conversion_factor_snapshot'], 2.5);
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
      final (database, repository) = await createRepository();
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
        await repository.deletePurchase(first);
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

  test('completed purchase can be deleted together with its lines', () async {
    final (database, repository) = await createRepository();
    try {
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      await repository.completeDraft(id);
      await repository.deletePurchase(id);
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
      expect(await repository.completedPurchases(), isEmpty);
      expect(await repository.lines(id), isEmpty);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('deletion detaches every journal entry and preserves legacy snapshot values', () async {
    final (database, repository) = await createRepository();
    try {
      final db = await database.database;
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      await repository.completeDraft(id);
      await db.insert('business_operation_supplier_cards', {
        'operation_id': id,
        'supplier_id': 1,
        'calendar_date': '2026-12-11',
        'request_status': 'confirmed',
      });

      final original = (await db.query(
        'warehouse_journal_entries',
        where: 'operation_id = ?',
        whereArgs: [id],
        limit: 1,
      )).single;
      await db.update(
        'warehouse_journal_entries',
        {
          'snapshot_json': jsonEncode(['legacy', 'array']),
        },
        where: 'id = ?',
        whereArgs: [original['id']],
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.insert('warehouse_journal_entries', {
        'entry_uid': 'legacy-extra-$id',
        'entry_type': 'purchase',
        'operation_id': id,
        'state': 'prepared',
        'summary': 'Дополнительная старая запись',
        'snapshot_json': jsonEncode({'legacy_marker': 'keep'}),
        'created_at': now,
        'updated_at': now,
      });

      await repository.deletePurchase(id);

      final entries = await db.query(
        'warehouse_journal_entries',
        where: 'entry_uid IN (?, ?)',
        whereArgs: [original['entry_uid'], 'legacy-extra-$id'],
        orderBy: 'id',
      );
      expect(entries, hasLength(2));
      for (final entry in entries) {
        expect(entry['operation_id'], isNull);
        expect(entry['state'], 'deleted');
        final snapshot = jsonDecode(
          entry['snapshot_json'] as String,
        ) as Map<String, dynamic>;
        expect(snapshot['deleted_operation'], isA<Map<String, dynamic>>());
        expect(snapshot['deleted_lines'], isA<List<dynamic>>());
        final deletedCards =
            snapshot['deleted_supplier_cards'] as List<dynamic>;
        expect(deletedCards, hasLength(1));
        expect(deletedCards.single['request_status'], 'confirmed');
        expect(deletedCards.single['calendar_date'], '2026-12-11');
        final events = await db.query(
          'warehouse_journal_events',
          where: 'journal_entry_id = ? AND event_type = ?',
          whereArgs: [entry['id'], 'operation_deleted'],
        );
        expect(events, hasLength(1));
      }
      final firstSnapshot = jsonDecode(
        entries.first['snapshot_json'] as String,
      ) as Map<String, dynamic>;
      expect(firstSnapshot['legacy_snapshot_value'], ['legacy', 'array']);
      final secondSnapshot = jsonDecode(
        entries.last['snapshot_json'] as String,
      ) as Map<String, dynamic>;
      expect(secondSnapshot['legacy_marker'], 'keep');
      expect(await repository.completedPurchases(), isEmpty);
      expect(await repository.lines(id), isEmpty);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('journal event failure rolls back operation and journal deletion atomically', () async {
    final (database, repository) = await createRepository();
    try {
      final db = await database.database;
      final id = await repository.createDraft(
        selectedLocationsByWarehouse: {
          1: {1},
        },
      );
      await repository.completeDraft(id);
      final before = (await db.query(
        'warehouse_journal_entries',
        where: 'operation_id = ?',
        whereArgs: [id],
        limit: 1,
      )).single;

      await db.execute('''
          CREATE TRIGGER reject_operation_deleted_event
          BEFORE INSERT ON warehouse_journal_events
          WHEN NEW.event_type = 'operation_deleted'
          BEGIN
            SELECT RAISE(ABORT, 'forced journal event failure');
          END
        ''');

      await expectLater(
        repository.deletePurchase(id),
        throwsA(isA<Exception>()),
      );

      final operation = await db.query(
        'business_operations',
        where: 'id = ?',
        whereArgs: [id],
      );
      final lines = await db.query(
        'business_operation_lines',
        where: 'operation_id = ?',
        whereArgs: [id],
      );
      final journal = (await db.query(
        'warehouse_journal_entries',
        where: 'id = ?',
        whereArgs: [before['id']],
        limit: 1,
      )).single;
      expect(operation, hasLength(1));
      expect(lines, isNotEmpty);
      expect(journal['operation_id'], id);
      expect(journal['state'], before['state']);
      expect(journal['snapshot_json'], before['snapshot_json']);
      expect(
        await db.query(
          'warehouse_journal_events',
          where: 'journal_entry_id = ? AND event_type = ?',
          whereArgs: [before['id'], 'operation_deleted'],
        ),
        isEmpty,
      );
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
