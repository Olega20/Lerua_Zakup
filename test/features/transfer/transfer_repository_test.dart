import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/transfer/data/transfer_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Future<(AppDatabase, TransferRepository)> createTransferRepository() async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await database.database;
    final warehouseId = await db.insert('warehouses', {
      'moysklad_id': 'warehouse-1',
      'name': 'Склад назначения',
    });
    await db.insert('warehouses', {
      'moysklad_id': 'warehouse-2',
      'name': 'Склад источник',
    });
    await db.insert('organizations', {
      'moysklad_id': 'organization-1',
      'name': 'Организация 1',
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
      int transfer = 1,
      String relevance = 'relevant',
      int archived = 0,
      int present = 1,
    }) async {
      await db.insert('products', {
        'moysklad_id': id,
        'name': name,
        'kind': 'product',
        'is_transfer': transfer,
        'relevance_status': relevance,
        'is_archived': archived,
        'is_present': present,
      });
    }

    await addProduct(id: 'transfer-1', name: 'Шуруп');
    await addProduct(id: 'transfer-2', name: 'Саморез');
    await addProduct(id: 'transfer-3', name: 'Гайка');
    await addProduct(id: 'transfer-4', name: 'Шайба');
    await addProduct(id: 'not-marked', name: 'Без маркера', transfer: 0);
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
      TransferRepository(
        database: database,
        warehouseJournal: WarehouseJournalRepository(database: database),
      ),
    );
  }

  test('draft contains all and only current relevant products marked for transfer', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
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
      expect(operation['organization_moysklad_id_snapshot'], 'organization-1');
      expect(operation['organization_name_snapshot'], 'Организация 1');
      expect(operation['payload_json'], contains('"name":""'));
      expect(
        operation['payload_json'],
        contains('"destination_warehouse_id":1'),
      );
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

  test('draft quantity is persisted and completed transfer remains editable in history', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
      );
      final row = (await repository.lines(id)).first;
      await repository.updateQuantity(
        operationId: id,
        lineId: row['id'] as int,
        quantity: 12.5,
      );
      await repository.completeDraft(id);

      final completed = await repository.completedTransfers();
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
      final (database, repository) = await createTransferRepository();
      try {
        final first = await repository.createDraft(
          destinationWarehouseId: 1,
          organizationMoyskladId: 'organization-1',
          organizationName: 'Организация 1',
        );
        await repository.createDraft(
          destinationWarehouseId: 1,
          organizationMoyskladId: 'organization-1',
          organizationName: 'Организация 1',
        );
        await repository.createDraft(
          destinationWarehouseId: 1,
          organizationMoyskladId: 'organization-1',
          organizationName: 'Организация 1',
        );
        expect(await repository.drafts(), hasLength(3));
        await expectLater(
          repository.createDraft(
            destinationWarehouseId: 1,
            organizationMoyskladId: 'organization-1',
            organizationName: 'Организация 1',
          ),
          throwsA(isA<StateError>()),
        );
        await repository.deleteTransfer(first);
        await repository.createDraft(
          destinationWarehouseId: 1,
          organizationMoyskladId: 'organization-1',
          organizationName: 'Организация 1',
        );
        expect(await repository.drafts(), hasLength(3));
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('warehouse overview includes warehouse, place and stock', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
      );
      final line = (await repository.lines(id)).first;
      final productId = line['product_id'] as int;
      await (await database.database).insert('product_warehouse_stock', {
        'product_id': productId,
        'warehouse_moysklad_id': 'warehouse-1',
        'warehouse_name': 'Склад назначения',
        'stock': 30.46,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });

      final overview = await repository.productWarehouseOverview([productId]);

      expect(overview, hasLength(1));
      expect(overview.single['warehouse_name'], 'Склад назначения');
      expect(overview.single['location_name'], 'Место 1');
      expect(overview.single['stock'], 30.46);
      expect(overview.single['product_id'], productId);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('selected source warehouse is remembered for each product', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final firstOperation = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
      );
      final firstLine = (await repository.lines(firstOperation)).first;
      await repository.updateSourceWarehouse(
        operationId: firstOperation,
        lineId: firstLine['id'] as int,
        productId: firstLine['product_id'] as int,
        warehouseId: 2,
      );
      final secondOperation = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
      );
      final secondLine = (await repository.lines(secondOperation))
          .firstWhere((line) => line['product_id'] == firstLine['product_id']);
      expect(secondLine['warehouse_id'], 2);
      expect(secondLine['warehouse_name_snapshot'], 'Склад источник');
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('completed transfer can be deleted together with its lines', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft(
        destinationWarehouseId: 1,
        organizationMoyskladId: 'organization-1',
        organizationName: 'Организация 1',
      );
      await repository.completeDraft(id);
      await repository.deleteTransfer(id);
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
      expect(await repository.completedTransfers(), isEmpty);
      expect(await repository.lines(id), isEmpty);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
