import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/backup/data/backup_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test(
    'filtered backup copies legacy columns and applies new NOT NULL defaults',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lerua-backup-schema-',
      );
      final sourcePath = '${directory.path}/source.db';
      final targetPath = '${directory.path}/target.db';

      final source = await databaseFactoryFfi.openDatabase(sourcePath);
      await source.execute('''
      CREATE TABLE business_operation_lines (
        id INTEGER PRIMARY KEY,
        product_name_snapshot TEXT NOT NULL
      )
    ''');
      await source.insert('business_operation_lines', {
        'id': 7,
        'product_name_snapshot': 'Сироп',
      });
      await source.close();

      final target = await databaseFactoryFfi.openDatabase(targetPath);
      try {
        await target.execute('''
        CREATE TABLE business_operation_lines (
          id INTEGER PRIMARY KEY,
          product_name_snapshot TEXT NOT NULL,
          receipt_use_base_unit INTEGER NOT NULL DEFAULT 0
        )
      ''');
        await target.execute('ATTACH DATABASE ? AS source', [sourcePath]);

        await target.transaction((transaction) async {
          await copyTableWithCompatibleColumns(
            transaction,
            'business_operation_lines',
          );
        });

        final rows = await target.query('business_operation_lines');
        expect(rows, hasLength(1));
        expect(rows.single['id'], 7);
        expect(rows.single['product_name_snapshot'], 'Сироп');
        expect(rows.single['receipt_use_base_unit'], 0);
      } finally {
        await target.execute('DETACH DATABASE source');
        await target.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
