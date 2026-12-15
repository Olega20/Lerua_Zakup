import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/backup/data/backup_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('lerua_zakup/platform');

  test('backup creates a SQLite snapshot, exports JSON and restores only a valid database', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lerua-backup-test-',
    );
    final dbPath = '${directory.path}${Platform.pathSeparator}lerua_zakup.db';
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: dbPath,
    );
    Uint8List? backupBytes;
    var partialRestoreRead = false;
    Uint8List? exportBytes;
    final written = <String>[];
    final targetFolders = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'writeBackupFileFromPath':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              written.add(args['fileName'] as String);
              targetFolders.add(args['folderUri'] as String);
              final bytes = await File(args['sourcePath'] as String)
                  .readAsBytes();
              backupBytes = Uint8List.fromList(bytes);
              return 'content://test/${args['fileName']}';
            case 'writeBackupFile':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              written.add(args['fileName'] as String);
              targetFolders.add(args['folderUri'] as String);
              final bytes = args['bytes'];
              exportBytes = Uint8List.fromList(bytes as Uint8List);
              return 'content://test/${args['fileName']}';
            case 'listBackupFiles':
              return <Map<String, Object?>>[];
            case 'chooseBackupFile':
              return 'content://test/restore.db';
            case 'readBackupFileToPath':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              final bytes = backupBytes;
              if (bytes == null) return 0;
              final destination = File(args['destinationPath'] as String);
              await destination.writeAsBytes(
                partialRestoreRead
                    ? bytes.take(bytes.length ~/ 2).toList()
                    : bytes,
                flush: true,
              );
              return bytes.length;
            case 'deleteBackupFile':
            case 'shareBackupFile':
              return true;
            default:
              return null;
          }
        });
    try {
      final db = await database.database;
      await db.insert('app_settings', {
        'key': 'backup_folder_uri',
        'value': 'content://test/tree',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
      await db.insert('products', {
        'moysklad_id': 'product-1',
        'name': 'Тестовый товар',
        'kind': 'product',
        'stock': 3,
        'uom_name': 'шт',
        'relevance_status': 'relevant',
        'is_archived': 0,
        'is_present': 1,
      });
      await db.insert('api_tasks', {
        'task_uid': 'queue-success',
        'task_type': 'products',
        'logical_queue': 'catalog',
        'status': 'succeeded',
        'fifo_sequence': 1,
        'request_json': '{"method":"GET","path":"/entity/product"}',
        'response_json': '{"huge":"payload"}',
        'attempts_count': 1,
        'created_at': 1,
        'updated_at': 2,
      });
      final taskId = (await db.query('api_tasks')).single['id'] as int;
      await db.insert('api_tasks', {
        'task_uid': 'queue-pending',
        'task_type': 'products',
        'logical_queue': 'catalog',
        'status': 'pending',
        'fifo_sequence': 2,
        'request_json': '{"method":"GET","path":"/entity/product"}',
        'attempts_count': 0,
        'created_at': 3,
        'updated_at': 3,
      });
      await db.insert('api_task_attempts', {
        'task_id': taskId,
        'attempt_number': 1,
        'started_at': 1,
        'finished_at': 2,
        'outcome': 'succeeded',
        'response_excerpt': '{"huge":"payload"}',
      });
      await db.insert('api_task_events', {
        'task_id': taskId,
        'event_type': 'created',
        'message': 'created',
        'created_at': 1,
      });
      await db.insert('api_tasks', {
        'task_uid': 'queue-failed',
        'task_type': 'products',
        'logical_queue': 'catalog',
        'status': 'failed',
        'fifo_sequence': 3,
        'request_json': '{"method":"POST","path":"/entity/product"}',
        'response_json': '{"error":"failed"}',
        'attempts_count': 1,
        'created_at': 4,
        'updated_at': 5,
      });
      final failedTask = (await db.query(
        'api_tasks',
        where: 'task_uid = ?',
        whereArgs: ['queue-failed'],
      )).single;
      final failedTaskId = failedTask['id'] as int;
      await db.insert('api_task_attempts', {
        'task_id': failedTaskId,
        'attempt_number': 1,
        'started_at': 4,
        'finished_at': 5,
        'outcome': 'failed',
        'safe_error_code': 'HTTP_ERROR',
        'safe_error_message': 'Request failed',
        'response_excerpt': List<String>.filled(3000, 'x').join(),
      });
      await db.insert('api_task_events', {
        'task_id': failedTaskId,
        'event_type': 'failed',
        'message': 'Request failed',
        'created_at': 5,
      });
      await db.insert('api_queue_state', {
        'logical_queue': 'catalog',
        'is_paused': 0,
        'updated_at': 1,
      });

      final service = BackupService(database: database);
      expect(await service.folderUri(), 'content://test/tree');
      expect(await service.journalRetentionDays(), 30);
      await service.setJournalRetentionDays(60);
      expect(await service.journalRetentionDays(), 60);
      final firstBackup = service.createBackup();
      final concurrentBackup = service.createBackup();
      final backupName = await firstBackup;
      expect(await concurrentBackup, backupName);
      expect(
        written.where((name) => name.endsWith('.db')).length,
        1,
        reason: 'Concurrent backup requests must share one backup operation',
      );
      expect(
        identical(db, await database.database),
        isTrue,
        reason: 'A backup must not close or replace the live database handle',
      );
      expect(backupName, endsWith('.db'));
      expect(backupBytes, isNotNull);
      expect(targetFolders, contains('content://test/tree'));
      expect(utf8.decode(backupBytes!.take(15).toList()), 'SQLite format 3');
      final filteredPath =
          '${directory.path}${Platform.pathSeparator}filtered-backup.db';
      await File(filteredPath).writeAsBytes(backupBytes!, flush: true);
      final filtered = await databaseFactoryFfi.openDatabase(filteredPath);
      expect(await filtered.query('products'), hasLength(1));
      expect(
        await filtered
            .rawQuery('SELECT COUNT(*) AS c FROM api_tasks')
            .then((rows) => rows.single['c']),
        0,
      );
      expect(
        await filtered
            .rawQuery('SELECT COUNT(*) AS c FROM api_task_attempts')
            .then((rows) => rows.single['c']),
        0,
      );
      expect(
        await filtered
            .rawQuery('SELECT COUNT(*) AS c FROM api_task_events')
            .then((rows) => rows.single['c']),
        0,
      );
      await filtered.close();
      final compactedDb = await database.database;
      final retainedTasks = await compactedDb.query('api_tasks');
      expect(retainedTasks, hasLength(2));
      expect(
        retainedTasks.map((row) => row['task_uid']),
        containsAll(['queue-pending', 'queue-failed']),
      );
      final retainedAttempts = await compactedDb.query('api_task_attempts');
      expect(retainedAttempts, hasLength(1));
      expect(
        (retainedAttempts.single['response_excerpt'] as String).length,
        2000,
      );
      final retainedEvents = await compactedDb.query(
        'api_task_events',
        where: 'task_id = ?',
        whereArgs: [failedTaskId],
      );
      expect(retainedEvents, hasLength(1));
      expect(await service.lastBackupAt(), isNotNull);
      await service.shareBackup(backupName);

      await service.exportData(table: 'products', format: 'json');
      expect(written.any((name) => name.endsWith('.json')), isTrue);
      expect(exportBytes, isNotNull);
      expect(jsonDecode(utf8.decode(exportBytes!)) is List, isTrue);

      final validBackupBytes = Uint8List.fromList(backupBytes!);
      await compactedDb.update('products', {'name': 'Изменённое имя'});
      await service.restoreSelectedBackup();
      final restored = await (await database.database).query('products');
      expect(restored.single['name'], 'Тестовый товар');

      // A provider that reports the expected size but returns truncated bytes
      // must not cause the current database to be closed or replaced.
      await (await database.database).update('products', {
        'name': 'База до сбоя чтения',
      });
      partialRestoreRead = true;
      await expectLater(
        service.restoreSelectedBackup(),
        throwsA(isA<FormatException>()),
      );
      partialRestoreRead = false;
      final afterPartialRead = await (await database.database).query(
        'products',
      );
      expect(afterPartialRead.single['name'], 'База до сбоя чтения');

      // A structurally incomplete SQLite file must not be "repaired" by
      // AppDatabase migrations and must never replace the working database.
      final missingTablePath = '${directory.path}/missing-table.db';
      await File(missingTablePath).writeAsBytes(validBackupBytes, flush: true);
      final missingTableDb = await databaseFactoryFfi.openDatabase(
        missingTablePath,
      );
      await missingTableDb.execute('DROP TABLE business_operation_lines');
      await missingTableDb.close();
      backupBytes = await File(missingTablePath).readAsBytes();
      await (await database.database).update('products', {
        'name': 'Оригинальная база сохранена',
      });
      await expectLater(
        service.restoreSelectedBackup(),
        throwsA(isA<FormatException>()),
      );
      final afterMissingTable = await (await database.database).query(
        'products',
      );
      expect(afterMissingTable.single['name'], 'Оригинальная база сохранена');

      // SQLite integrity_check alone does not detect orphaned foreign keys.
      final brokenLinksPath = '${directory.path}/broken-links.db';
      await File(brokenLinksPath).writeAsBytes(validBackupBytes, flush: true);
      final brokenLinksDb = await databaseFactoryFfi.openDatabase(
        brokenLinksPath,
      );
      await brokenLinksDb.execute(
        'INSERT INTO product_storage_assignments '
        '(product_id, warehouse_id, storage_location_id, assigned_at) '
        'VALUES (999, 999, 999, 1)',
      );
      await brokenLinksDb.close();
      backupBytes = await File(brokenLinksPath).readAsBytes();
      await expectLater(
        service.restoreSelectedBackup(),
        throwsA(isA<FormatException>()),
      );
      final afterBrokenLinks = await (await database.database).query(
        'products',
      );
      expect(afterBrokenLinks.single['name'], 'Оригинальная база сохранена');
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await database.close();
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  });
}
