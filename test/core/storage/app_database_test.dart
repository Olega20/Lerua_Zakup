import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'write transaction retries SQLITE_BUSY until the competing writer releases',
    () async {
      final directory = await Directory.systemTemp.createTemp('lerua-db-busy-');
      final path = '${directory.path}${Platform.pathSeparator}busy.db';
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
        // Force BEGIN IMMEDIATE to fail immediately so this test exercises
        // AppDatabase's retry loop rather than SQLite's native busy timeout.
        await firstDb.execute('PRAGMA busy_timeout = 0');
        final writer = secondDb.transaction((txn) async {
          await txn.insert('app_settings', {
            'key': 'busy_writer_lock',
            'value': '1',
            'updated_at': 1,
          });
          await releaseWriter.future;
        });
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final release = Future<void>.delayed(const Duration(milliseconds: 250))
            .then((_) {
              if (!releaseWriter.isCompleted) releaseWriter.complete();
            });
        await first.runTransaction(firstDb, (txn) async {
          await txn.insert('app_settings', {
            'key': 'busy_retry_succeeded',
            'value': '1',
            'updated_at': 2,
          });
        }, component: 'test: busy retry');
        await release;
        await writer;
        final rows = await firstDb.query(
          'app_settings',
          where: 'key=?',
          whereArgs: ['busy_retry_succeeded'],
        );
        expect(rows, hasLength(1));
      } finally {
        if (!releaseWriter.isCompleted) releaseWriter.complete();
        await first.close();
        await second.close();
        await directory.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('tracks active and queued write transactions', () async {
    final directory = await Directory.systemTemp.createTemp('lerua-db-queue-');
    final path = directory.path + Platform.pathSeparator + 'queue.db';
    final app = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    try {
      final db = await app.database;
      final first = app.runTransaction(db, (txn) async {
        entered.complete();
        await release.future;
        await txn.insert('app_settings', {
          'key': 'first',
          'value': '1',
          'updated_at': 1,
        });
      }, component: 'First write');
      await entered.future;
      final second = app.runTransaction(db, (txn) async {
        await txn.insert('app_settings', {
          'key': 'second',
          'value': '1',
          'updated_at': 2,
        });
      }, component: 'Second write');
      await Future<void>.delayed(Duration.zero);
      expect(app.activity.value.activeOperation, 'First write');
      expect(app.activity.value.waitingCount, 1);
      release.complete();
      await Future.wait([first, second]);
      await Future<void>.delayed(Duration.zero);
      expect(app.activity.value.isBusy, isFalse);
      expect(app.activity.value.waitingCount, 0);
    } finally {
      if (!release.isCompleted) release.complete();
      await app.close();
      await directory.delete(recursive: true);
    }
  });

  test(
    'upgrades a version 4 database without losing existing products',
    () async {
      final directory = await Directory.systemTemp.createTemp('lerua-db-v4-');
      final path = '${directory.path}${Platform.pathSeparator}legacy.db';
      final oldDb = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, version) async {
            await db.execute(
              'CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE products(id INTEGER PRIMARY KEY, moysklad_id TEXT NOT NULL, name TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE suppliers(id INTEGER PRIMARY KEY, moysklad_id TEXT NOT NULL, name TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE business_operations(id INTEGER PRIMARY KEY, operation_type TEXT, business_status TEXT, payload_json TEXT, created_at INTEGER, updated_at INTEGER)',
            );
            await db.execute(
              'CREATE TABLE business_operation_lines(id INTEGER PRIMARY KEY, operation_id INTEGER, quantity REAL)',
            );
            await db.execute(
              'CREATE TABLE sync_runs(id INTEGER PRIMARY KEY AUTOINCREMENT, reference_type TEXT NOT NULL, started_at INTEGER NOT NULL, finished_at INTEGER, status TEXT NOT NULL, is_complete INTEGER NOT NULL DEFAULT 0, safe_error_code TEXT, safe_error_message TEXT)',
            );
            await db.execute(
              'CREATE TABLE product_warehouse_stock(id INTEGER PRIMARY KEY, product_id INTEGER, warehouse_moysklad_id TEXT, warehouse_name TEXT, stock REAL, updated_at INTEGER)',
            );
            await db.insert('products', {
              'id': 41,
              'moysklad_id': 'existing-product',
              'name': 'Сохранённый товар',
            });
          },
        ),
      );
      await oldDb.close();

      final appDatabase = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: path,
      );
      final db = await appDatabase.database;
      final product = await db.query('products');
      final stockTable = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='product_warehouse_stock'",
      );
      final supplierTable = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='product_supplier_assignments'",
      );

      expect(product.single['moysklad_id'], 'existing-product');
      expect(stockTable, hasLength(1));
      expect(supplierTable, hasLength(1));
      final migratedIndexes = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='index'",
      )).map((row) => row['name']).toSet();
      expect(
        migratedIndexes,
        containsAll([
          'business_operations_calendar_idx',
          'business_operation_lines_calendar_idx',
          'business_operation_supplier_cards_supplier_date_idx',
          'sync_runs_reference_status_finished_idx',
        ]),
      );

      final migrationVersions = await db.query(
        'schema_migrations',
        columns: ['version'],
        orderBy: 'version',
      );
      expect(
        migrationVersions.map((row) => row['version']),
        containsAll(List<int>.generate(12, (index) => index + 5)),
      );
      expect(migrationVersions.map((row) => row['version']), contains(18));
      final productsColumns = await db.rawQuery('PRAGMA table_info(products)');
      expect(
        productsColumns.map((row) => row['name']),
        containsAll([
          'is_purchase',
          'is_order',
          'is_transfer',
          'purchase_price',
        ]),
      );
      final supplierColumns = await db.rawQuery('PRAGMA table_info(suppliers)');
      expect(
        supplierColumns.map((row) => row['name']),
        containsAll([
          'preferred_contact_method',
          'phone_is_custom',
          'include_request_organization',
          'include_request_warehouse',
        ]),
      );
      final operationLineColumns = await db.rawQuery(
        'PRAGMA table_info(business_operation_lines)',
      );
      expect(
        operationLineColumns.map((row) => row['name']),
        containsAll([
          'received_at',
          'receipt_status',
          'receipt_moysklad_id',
          'display_quantity',
          'display_uom_name_snapshot',
          'conversion_factor_snapshot',
        ]),
      );
      await appDatabase.close();
      await directory.delete(recursive: true);
    },
  );

  test('creates one database with all planned business modules', () async {
    final appDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await appDatabase.database;
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final names = rows.map((row) => row['name']).toSet();

    expect(
      names,
      containsAll([
        'products',
        'product_warehouse_stock',
        'product_supplier_assignments',
        'warehouses',
        'storage_locations',
        'organizations',
        'payment_methods',
        'suppliers',
        'inventory_sessions',
        'inventory_lines',
        'business_operations',
        'business_operation_lines',
        'warehouse_journal_entries',
        'warehouse_journal_events',
        'api_tasks',
        'api_task_attempts',
        'api_task_events',
        'api_queue_state',
        'journal_api_task_links',
        'warehouse_log',
        'sync_runs',
        'app_settings',
      ]),
    );

    final productColumns = await db.rawQuery('PRAGMA table_info(products)');
    expect(
      productColumns.map((row) => row['name']),
      contains('purchase_price'),
    );

    final operationLineColumns = await db.rawQuery(
      'PRAGMA table_info(business_operation_lines)',
    );
    expect(
      operationLineColumns.map((row) => row['name']),
      contains('received_at'),
    );

    final columns = await db.rawQuery('PRAGMA table_info(warehouse_log)');
    expect(
      columns.map((row) => row['name']),
      containsAll([
        'component',
        'error_code',
        'recommended_action',
        'technical_details',
        'correlation_id',
        'operation_id',
        'task_id',
        'attempt_number',
      ]),
    );
    final indexNames = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index'",
    )).map((row) => row['name']).toSet();
    expect(
      indexNames,
      containsAll([
        'business_operations_calendar_idx',
        'business_operation_lines_calendar_idx',
        'business_operation_supplier_cards_supplier_date_idx',
        'sync_runs_reference_status_finished_idx',
      ]),
    );
    final currentMigration = await db.query(
      'schema_migrations',
      where: 'version = ?',
      whereArgs: [AppDatabase.schemaVersion],
    );
    expect(currentMigration, hasLength(1));
    await appDatabase.close();
  });

  test('calendar and sync queries use their dedicated indexes', () async {
    final appDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    try {
      final db = await appDatabase.database;
      final plans = <String, String>{};
      final queries = <String, String>{
        'operations': "SELECT id FROM business_operations WHERE business_status='completed' AND (calendar_date='2026-12-12' OR (calendar_date IS NULL AND DATE('now')='2026-12-12'))",
        'lines': 'SELECT id FROM business_operation_lines WHERE operation_id=1 AND supplier_id=1 AND quantity > 0',
        'supplier_cards': "SELECT id FROM business_operation_supplier_cards WHERE supplier_id=1 AND calendar_date='2026-12-12'",
        'sync_runs': "SELECT id FROM sync_runs WHERE reference_type='products' AND status='succeeded' ORDER BY finished_at DESC LIMIT 1",
      };
      for (final entry in queries.entries) {
        final rows = await db.rawQuery('EXPLAIN QUERY PLAN ${entry.value}');
        plans[entry.key] = rows
            .map((row) => row['detail'].toString())
            .join(' ');
      }

      expect(plans['operations'], contains('business_operations_calendar_idx'));
      expect(plans['lines'], contains('business_operation_lines_calendar_idx'));
      expect(
        plans['supplier_cards'],
        contains('business_operation_supplier_cards_supplier_date_idx'),
      );
      expect(
        plans['sync_runs'],
        contains('sync_runs_reference_status_finished_idx'),
      );
    } finally {
      await appDatabase.close();
    }
  });

  test(
    'recovers the original database after an interrupted file replacement',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lerua-db-recovery-',
      );
      final path = '${directory.path}${Platform.pathSeparator}lerua_zakup.db';
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: path,
      );
      try {
        final db = await database.database;
        await db.insert('products', {
          'moysklad_id': 'recovery-product',
          'name': 'Исходный товар',
          'kind': 'product',
          'stock': 1,
          'uom_name': 'шт',
          'relevance_status': 'relevant',
          'is_archived': 0,
          'is_present': 1,
        });
        await database.close();

        final backupPath = '$path.before_compaction_123';
        await File(path).copy(backupPath);
        await File('$path.replacement_in_progress')
            .writeAsString('lerua_zakup.db.before_compaction_123', flush: true);
        await File(path).writeAsString('incomplete replacement', flush: true);

        final recoveredDatabase = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          databasePath: path,
        );
        final recovered = await recoveredDatabase.database;
        final products = await recovered.query('products');
        expect(products, hasLength(1));
        expect(products.single['moysklad_id'], 'recovery-product');
        expect(products.single['name'], 'Исходный товар');
        expect(await File('$path.replacement_in_progress').exists(), isFalse);
        expect(await File(backupPath).exists(), isFalse);
        await recoveredDatabase.close();

        // Compatibility with a crash from an older version that did not have
        // an explicit replacement marker: a missing live file is restored
        // from the newest pre-compaction copy instead of being recreated empty.
        final legacyBackupPath = '$path.before_compaction_456';
        await File(path).copy(legacyBackupPath);
        await File(path).delete();
        final legacyRecoveryDatabase = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          databasePath: path,
        );
        final legacyRecovered = await legacyRecoveryDatabase.database;
        final legacyProducts = await legacyRecovered.query('products');
        expect(legacyProducts, hasLength(1));
        expect(legacyProducts.single['moysklad_id'], 'recovery-product');
        await legacyRecoveryDatabase.close();
      } finally {
        await database.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      }
    },
  );

  test(
    'keeps the live database when a crash happens before backup rename',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lerua-db-marker-',
      );
      final path = '${directory.path}${Platform.pathSeparator}lerua_zakup.db';
      final initial = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: path,
      );
      try {
        final db = await initial.database;
        await db.insert('products', {
          'moysklad_id': 'untouched-product',
          'name': 'Нетронутая база',
          'kind': 'product',
          'stock': 1,
          'uom_name': 'шт',
          'relevance_status': 'relevant',
          'is_archived': 0,
          'is_present': 1,
        });
        await initial.close();
        await File('$path.replacement_in_progress')
            .writeAsString('lerua_zakup.db.before_compaction_999', flush: true);

        final reopened = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          databasePath: path,
        );
        final recovered = await reopened.database;
        final products = await recovered.query('products');
        expect(products, hasLength(1));
        expect(products.single['moysklad_id'], 'untouched-product');
        expect(await File('$path.replacement_in_progress').exists(), isFalse);
        await reopened.close();
      } finally {
        await initial.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      }
    },
  );

  test('rolls back a replacement that cannot be opened', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lerua-db-rollback-',
    );
    final path = '${directory.path}${Platform.pathSeparator}lerua_zakup.db';
    final snapshotPath =
        '${directory.path}${Platform.pathSeparator}broken-snapshot.db';
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );
    try {
      final db = await database.database;
      await db.insert('products', {
        'moysklad_id': 'rollback-product',
        'name': 'Рабочая база',
        'kind': 'product',
        'stock': 1,
        'uom_name': 'шт',
        'relevance_status': 'relevant',
        'is_archived': 0,
        'is_present': 1,
      });
      await File(snapshotPath).writeAsString('not a SQLite database');
      await expectLater(
        database.replaceWithSnapshot(snapshotPath),
        throwsA(anything),
      );

      final restored = await (await database.database).query('products');
      expect(restored, hasLength(1));
      expect(restored.single['moysklad_id'], 'rollback-product');
      expect(restored.single['name'], 'Рабочая база');
      expect(await File('$path.replacement_in_progress').exists(), isFalse);
    } finally {
      await database.close();
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  });
}
