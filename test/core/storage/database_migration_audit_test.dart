import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<String> _createVersion12Database(Directory directory) async {
  final path = '${directory.path}${Platform.pathSeparator}legacy-v12.db';
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 12,
      onConfigure: (database) async {
        await database.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (database, version) async {
        await database.execute(
          'CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)',
        );
        await database.execute(
          "CREATE TABLE products(id INTEGER PRIMARY KEY, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('product','service')))",
        );
        await database.execute(
          'CREATE TABLE warehouses(id INTEGER PRIMARY KEY, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL)',
        );
        await database.execute(
          'CREATE TABLE suppliers(id INTEGER PRIMARY KEY, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, preferred_contact_method TEXT NOT NULL DEFAULT \'share\', phone_is_custom INTEGER NOT NULL DEFAULT 0)',
        );
        await database.execute(
          'CREATE TABLE business_operations(id INTEGER PRIMARY KEY, operation_type TEXT NOT NULL, business_status TEXT NOT NULL, calendar_date TEXT)',
        );
        await database.execute(
          'CREATE TABLE business_operation_lines(id INTEGER PRIMARY KEY, operation_id INTEGER NOT NULL REFERENCES business_operations(id) ON DELETE CASCADE, supplier_id INTEGER REFERENCES suppliers(id), quantity REAL NOT NULL, received_at INTEGER)',
        );
        await database.execute(
          'CREATE TABLE business_operation_supplier_cards(id INTEGER PRIMARY KEY, operation_id INTEGER NOT NULL REFERENCES business_operations(id) ON DELETE CASCADE, supplier_id INTEGER NOT NULL REFERENCES suppliers(id), calendar_date TEXT NOT NULL, request_status TEXT NOT NULL DEFAULT \'not_sent\')',
        );
        await database.execute(
          'CREATE TABLE sync_runs(id INTEGER PRIMARY KEY, reference_type TEXT NOT NULL, finished_at INTEGER, status TEXT NOT NULL)',
        );

        for (var version = 1; version <= 12; version++) {
          await database.insert('schema_migrations', {
            'version': version,
            'applied_at': version * 1000,
          });
        }
        await database.insert('products', {
          'id': 41,
          'moysklad_id': 'migration-product',
          'name': 'Товар до миграции',
          'kind': 'product',
        });
        await database.insert('warehouses', {
          'id': 7,
          'moysklad_id': 'migration-warehouse',
          'name': 'Склад до миграции',
        });
        await database.insert('suppliers', {
          'id': 9,
          'moysklad_id': 'migration-supplier',
          'name': 'Поставщик до миграции',
        });
        await database.insert('business_operations', {
          'id': 11,
          'operation_type': 'purchase',
          'business_status': 'draft',
          'calendar_date': '2026-12-17',
        });
        await database.insert('business_operation_lines', {
          'id': 13,
          'operation_id': 11,
          'supplier_id': 9,
          'quantity': 2.5,
          'received_at': 123456,
        });
      },
    ),
  );
  await db.close();
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('version 12 migration preserves linked business data and reaches a valid v18 schema', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lerua-db-migration-v12-',
    );
    final path = await _createVersion12Database(directory);
    final appDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: path,
    );

    try {
      final db = await appDatabase.database;

      final product = (await db.query(
        'products',
        where: 'id = ?',
        whereArgs: [41],
      )).single;
      final warehouse = (await db.query(
        'warehouses',
        where: 'id = ?',
        whereArgs: [7],
      )).single;
      final supplier = (await db.query(
        'suppliers',
        where: 'id = ?',
        whereArgs: [9],
      )).single;
      final operation = (await db.query(
        'business_operations',
        where: 'id = ?',
        whereArgs: [11],
      )).single;
      final line = (await db.query(
        'business_operation_lines',
        where: 'id = ?',
        whereArgs: [13],
      )).single;

      expect(product['moysklad_id'], 'migration-product');
      expect(product['name'], 'Товар до миграции');
      expect(warehouse['moysklad_id'], 'migration-warehouse');
      expect(supplier['moysklad_id'], 'migration-supplier');
      expect(supplier['include_request_organization'], 1);
      expect(supplier['include_request_warehouse'], 1);
      expect(operation['calendar_date'], '2026-12-17');
      expect(line['quantity'], 2.5);
      expect(line['received_at'], 123456);
      expect(line['receipt_status'], 'not_accepted');
      expect(line['use_base_unit_snapshot'], 0);
      expect(line['receipt_use_base_unit'], 0);

      final versions = (await db.query(
        'schema_migrations',
        columns: ['version'],
        orderBy: 'version',
      )).map((row) => row['version']).toList();
      expect(
        versions,
        List<int>.generate(AppDatabase.schemaVersion, (index) => index + 1),
      );

      final userVersion = await db.rawQuery('PRAGMA user_version');
      expect(userVersion.single.values.single, AppDatabase.schemaVersion);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect(
        (await db.rawQuery('PRAGMA integrity_check')).single.values.single,
        'ok',
      );
    } finally {
      await appDatabase.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });
}
