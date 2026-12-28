import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('native successful task cleanup preserves physical invoice and inventory evidence', () async {
    // Use the exact native WHERE clause and bind arguments, not a second
    // implementation of the predicate. Apply them to an isolated SQLite DB.
    final nativeSource = await File(
      'android/app/src/main/kotlin/com/olega20/leruazakup/MainActivity.kt',
    ).readAsString();
    final deleteCall = RegExp(
      r'deletedTasks\s*=\s*db\.delete\(\s*"api_tasks",\s*"([^"]+)",\s*arrayOf\(([^)]*)\)\s*\)',
      multiLine: true,
    ).firstMatch(nativeSource);
    expect(deleteCall, isNotNull, reason: 'native cleanup SQL contract');
    final where = deleteCall!.group(1)!;
    final args = RegExp(r'"([^"]+)"')
        .allMatches(deleteCall.group(2)!)
        .map((match) => match.group(1)!)
        .toList();
    const protected = <String>[
      'inventory_create',
      'inventory_recalculate_calculated_quantity',
      'inventory_position_update',
      'physicalInvoiceSupply',
      'physicalInvoiceMove',
    ];
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('PRAGMA foreign_keys=ON');
      await db.execute(
        'CREATE TABLE api_tasks(id INTEGER PRIMARY KEY, task_type TEXT NOT NULL, status TEXT NOT NULL)',
      );
      await db.execute(
        'CREATE TABLE api_task_attempts(id INTEGER PRIMARY KEY, task_id INTEGER NOT NULL REFERENCES api_tasks(id) ON DELETE CASCADE)',
      );
      final expected = <int>[];
      for (final type in protected) {
        final id = await db.insert('api_tasks', {
          'task_type': type,
          'status': 'succeeded',
        });
        expected.add(id);
        await db.insert('api_task_attempts', {'task_id': id});
      }
      for (final status in [
        'pending',
        'running',
        'retry_wait',
        'failed',
        'uncertain',
        'cancelled',
      ]) {
        final id = await db.insert('api_tasks', {
          'task_type': 'reference_page',
          'status': status,
        });
        expected.add(id);
        await db.insert('api_task_attempts', {'task_id': id});
      }
      final ordinary = await db.insert('api_tasks', {
        'task_type': 'reference_page',
        'status': 'succeeded',
      });
      await db.insert('api_task_attempts', {'task_id': ordinary});
      final deleted = await db.delete(
        'api_tasks',
        where: where,
        whereArgs: args,
      );
      expect(deleted, 1);
      expect(
        (await db.query(
          'api_tasks',
          columns: ['id'],
          orderBy: 'id',
        )).map((row) => row['id']),
        expected,
      );
      expect(
        (await db.query(
          'api_task_attempts',
          columns: ['task_id'],
          orderBy: 'task_id',
        )).map((row) => row['task_id']),
        expected,
      );
    } finally {
      await db.close();
    }
  });

  test('native cleanup consumes row-returning PRAGMA and enables cascades before transaction', () async {
    final source = await File(
      'android/app/src/main/kotlin/com/olega20/leruazakup/MainActivity.kt',
    ).readAsString();
    final start = source.indexOf('"cleanSuccessfulApiTasks" ->');
    final end = source.indexOf('db.beginTransaction()', start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    final setup = source.substring(start, end);
    expect(
      setup,
      matches(
        RegExp(
          r'db\.rawQuery\("PRAGMA busy_timeout = 60000",\s*null\)\.use\s*\{[^}]*moveToFirst\(\)[^}]*\}',
          multiLine: true,
        ),
      ),
    );
    expect(setup, contains('db.setForeignKeyConstraintsEnabled(true)'));
    expect(setup, isNot(contains('db.execSQL("PRAGMA busy_timeout')));
    expect(setup, isNot(contains('db.execSQL("PRAGMA foreign_keys')));
  });
}
