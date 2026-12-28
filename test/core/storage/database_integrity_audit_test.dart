import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory directory;
  late AppDatabase appDatabase;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lerua-db-audit-');
    appDatabase = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: '${directory.path}${Platform.pathSeparator}audit.db',
    );
  });

  tearDown(() async {
    await appDatabase.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test(
    'fresh database passes SQLite and foreign-key integrity checks',
    () async {
      final db = await appDatabase.database;

      final foreignKeysEnabled = await db.rawQuery('PRAGMA foreign_keys');
      expect(foreignKeysEnabled.single.values.single, 1);

      final integrity = await db.rawQuery('PRAGMA integrity_check');
      expect(integrity, hasLength(1));
      expect(integrity.single.values.single, 'ok');

      final foreignKeyViolations = await db.rawQuery(
        'PRAGMA foreign_key_check',
      );
      expect(foreignKeyViolations, isEmpty);

      final schemaVersion = await db.rawQuery('PRAGMA user_version');
      expect(schemaVersion.single.values.single, AppDatabase.schemaVersion);

      final migration = await db.query(
        'schema_migrations',
        where: 'version = ?',
        whereArgs: [AppDatabase.schemaVersion],
      );
      expect(migration, hasLength(1));
    },
  );

  test(
    'SQLite rejects invalid domain values and duplicate external IDs',
    () async {
      final db = await appDatabase.database;

      Future<int> insertProduct({
        required String moyskladId,
        String kind = 'product',
      }) {
        return db.insert('products', {
          'moysklad_id': moyskladId,
          'name': 'Audit product',
          'kind': kind,
        });
      }

      await insertProduct(moyskladId: 'audit-product-1');

      await expectLater(
        insertProduct(moyskladId: 'audit-product-1'),
        throwsA(anything),
      );
      await expectLater(
        insertProduct(moyskladId: 'audit-invalid-kind', kind: 'unknown'),
        throwsA(anything),
      );
      await expectLater(
        db.insert('storage_locations', {
          'warehouse_id': 999999,
          'name': 'Orphan location',
          'created_at': 1,
          'updated_at': 1,
        }),
        throwsA(anything),
      );
      await expectLater(
        db.insert('product_custom_units', {
          'product_id': 1,
          'custom_unit_id': 999999,
          'base_quantity': 0,
          'updated_at': 1,
        }),
        throwsA(anything),
      );

      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect(
        (await db.rawQuery('PRAGMA integrity_check')).single.values.single,
        'ok',
      );
    },
  );
}
