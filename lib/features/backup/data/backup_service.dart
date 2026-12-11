import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../../core/diagnostics/emergency_diagnostic_sink.dart';
import '../../warehouse_log/data/warehouse_log_repository.dart';
import '../../warehouse_log/domain/warehouse_log_entry.dart';

class _QueueStateRestoreException implements Exception {
  const _QueueStateRestoreException(this.cause, this.restoreError);

  final Object cause;
  final Object restoreError;

  @override
  String toString() =>
      'Не удалось восстановить состояние очереди после оптимизации базы: '
      '$restoreError (исходная ошибка: $cause)';
}

class BackupService {
  BackupService({required this.database, this.warehouseLog});
  final AppDatabase database;
  final WarehouseLogRepository? warehouseLog;
  static const _channel = MethodChannel('lerua_zakup/platform');

  Future<void> _recordError(String component, Object error) async {
    try {
      if (warehouseLog == null) {
        await EmergencyDiagnosticSink.record(component, error);
      } else {
        await warehouseLog!.append(
          WarehouseLogEntry(
            timestamp: DateTime.now(),
            level: WarehouseLogLevel.error,
            type: WarehouseLogEventType.databaseError,
            description: 'Ошибка резервного копирования или экспорта данных.',
            component: component,
            errorCode: 'BACKUP_OPERATION_FAILED',
            recommendedAction: 'Проверьте свободное место в выбранном хранилище. При нехватке места старые копии удаляются автоматически, две последние успешные копии сохраняются.',
            technicalDetails: error.toString(),
          ),
        );
      }
    } catch (journalError) {
      await EmergencyDiagnosticSink.record('$component.journal', journalError);
    }
  }

  Future<Database> get _db => database.database;

  static const _appBackupFolder = 'app://backups';

  Future<String?> folderUri() async {
    final rows = await (await _db).query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['backup_folder_uri'],
      limit: 1,
    );
    final selected = rows.isEmpty ? null : rows.first['value'] as String?;
    return selected == null || selected.trim().isEmpty
        ? _appBackupFolder
        : selected;
  }

  Future<void> shareBackup(String fileName, {String? uri}) async {
    if (!fileName.startsWith('lerua_zakup_') || !fileName.endsWith('.db')) {
      throw ArgumentError.value(fileName, 'fileName');
    }
    await _channel.invokeMethod<bool>('shareBackupFile', {
      'fileName': fileName,
      if (uri != null) 'uri': uri,
    });
  }

  Future<void> chooseFolder() async {
    try {
      await _chooseFolderInternal();
    } catch (error) {
      await _recordError('Выбор папки резервного копирования', error);
      rethrow;
    }
  }

  Future<void> _chooseFolderInternal() async {
    final uri = await _channel.invokeMethod<String>('chooseBackupFolder');
    if (uri == null) return;
    final db = await _db;
    final previous = await folderUri();
    if (previous != uri) {
      await db.delete(
        'app_settings',
        where: 'key = ?',
        whereArgs: ['backup_last_success_at'],
      );
    }
    await db.insert('app_settings', {
      'key': 'backup_folder_uri',
      'value': uri,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<DateTime?> lastBackupAt() async {
    final rows = await (await _db).query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['backup_last_success_at'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final value = int.tryParse(rows.first['value'] as String);
    return value == null ? null : DateTime.fromMillisecondsSinceEpoch(value);
  }

  Future<int> journalRetentionDays() async {
    final rows = await (await _db).query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['journal_retention_days'],
      limit: 1,
    );
    if (rows.isEmpty) return 30;
    final value = int.tryParse(rows.first['value'] as String);
    return value != null && value > 0 ? value : 30;
  }

  Future<void> setJournalRetentionDays(int days) async {
    if (days < 1 || days > 3650) throw ArgumentError.value(days);
    final now = DateTime.now().millisecondsSinceEpoch;
    await (await _db).insert('app_settings', {
      'key': 'journal_retention_days',
      'value': '$days',
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> ensureDailyBackup() async {
    final folder = await folderUri();
    if (folder == null) return;
    final last = await lastBackupAt();
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 24)) {
      return;
    }
    await createBackup();
  }

  Future<String> createBackup() async {
    try {
      return await _createBackupInternal();
    } catch (error) {
      await _recordError('Создание резервной копии', error);
      rethrow;
    }
  }

  Future<String> _createBackupInternal() async {
    final folder = await folderUri();
    if (folder == null) {
      throw StateError('Сначала выберите папку резервного копирования');
    }
    final now = DateTime.now();
    final name =
        'lerua_zakup_${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}${now.millisecond.toString().padLeft(3, '0')}.db';
    // Compact first so the temporary backup snapshot does not compete with
    // the old multi-gigabyte database for the last free megabytes.
    try {
      await _compactDatabasePreservingIncompleteTasks();
    } catch (error) {
      await _recordError('Оптимизация локальной базы данных', error);
      if (error is _QueueStateRestoreException) rethrow;
    }
    final snapshotPath = await _createFilteredBackupSnapshot();
    String? uri;
    try {
      final snapshot = File(snapshotPath);
      final snapshotBytes = await snapshot.length();
      await _ensureAvailableBackupSpace(folder, snapshotBytes);
      while (uri == null) {
        try {
          final writtenUri = await _channel.invokeMethod<String>(
            'writeBackupFileFromPath',
            {'folderUri': folder, 'fileName': name, 'sourcePath': snapshotPath},
          );
          if (writtenUri == null) {
            throw StateError('Не удалось сохранить резервную копию');
          }
          uri = writtenUri;
        } catch (error) {
          if (!_isNoSpaceError(error) || !await _deleteOldestBackup()) {
            rethrow;
          }
        }
      }
      try {
        final verifiedBytes = await _channel.invokeMethod<int>(
          'verifyBackupFile',
          {'uri': uri},
        );
        if (verifiedBytes != null &&
            verifiedBytes >= 0 &&
            verifiedBytes != snapshotBytes) {
          throw FormatException(
            'Размер резервной копии не совпадает с размером базы данных',
          );
        }
        final roundTripPath = '$snapshotPath.roundtrip';
        try {
          final copiedBytes = await _channel.invokeMethod<int>(
            'readBackupFileToPath',
            {'uri': uri, 'destinationPath': roundTripPath},
          );
          final roundTripFile = File(roundTripPath);
          if (copiedBytes == null ||
              copiedBytes != snapshotBytes ||
              !await roundTripFile.exists() ||
              await roundTripFile.length() != snapshotBytes) {
            throw const FormatException(
              'Сохранённая копия не прошла проверку полного чтения',
            );
          }
          await _validateSnapshotAgainstSource(
            roundTripPath,
            snapshotPath,
            includeQueueData: false,
          );
        } finally {
          await _deleteDatabaseSidecars(roundTripPath);
          final roundTripFile = File(roundTripPath);
          if (await roundTripFile.exists()) await roundTripFile.delete();
        }
      } catch (_) {
        await _channel.invokeMethod<bool>('deleteBackupFile', {'uri': uri});
        rethrow;
      }
    } finally {
      await _deleteSnapshotFiles(snapshotPath);
    }
    final db = await _db;
    await db.insert('app_settings', {
      'key': 'backup_last_success_at',
      'value': '${now.millisecondsSinceEpoch}',
      'updated_at': now.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _rotate(folder);
    await _pruneAfterBackup(now);
    return name;
  }

  /// Builds a small, consistent SQLite snapshot instead of copying the live
  /// database (which can contain gigabytes of disposable API queue payloads).
  Future<String> _createFilteredBackupSnapshot({
    bool includeQueueData = false,
  }) async {
    final sourceDb = await _db;
    final checkpoint = await sourceDb.rawQuery('PRAGMA wal_checkpoint(FULL)');
    final busy = checkpoint.isEmpty
        ? 0
        : (checkpoint.first.values.first as num?)?.toInt() ?? 0;
    if (busy != 0) {
      throw StateError(
        'База данных занята и не может быть безопасно скопирована',
      );
    }
    final sourcePath = await database.databaseFilePath;
    if (!await File(sourcePath).exists()) {
      throw StateError('Файл базы данных не найден');
    }
    final snapshotPath =
        '$sourcePath.backup_snapshot_${DateTime.now().microsecondsSinceEpoch}.db';
    final snapshotDatabase = database.atPath(snapshotPath);
    try {
      final targetDb = await snapshotDatabase.database;
      await targetDb.execute('ATTACH DATABASE ? AS source', [sourcePath]);
      await targetDb.transaction((txn) async {
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        final tables = await txn.rawQuery(
          "SELECT name FROM source.sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
        );
        const excluded = {
          'api_tasks',
          'api_task_attempts',
          'api_task_events',
          'api_queue_state',
          'journal_api_task_links',
        };
        for (final row in tables) {
          final table = row['name'] as String;
          if (excluded.contains(table)) continue;
          await copyTableWithCompatibleColumns(
            txn,
            table,
            replaceConflicts: table == 'schema_migrations',
          );
        }
        if (includeQueueData) {
          const retainedStatuses =
              "'pending','running','retry_wait','uncertain','failed'";
          await txn.execute(
            "INSERT INTO main.api_tasks SELECT id,task_uid,task_type,logical_queue,status,fifo_sequence,request_json,CASE WHEN length(response_json)>2000 THEN substr(response_json,1,2000) ELSE response_json END,attempts_count,next_attempt_at,started_at,finished_at,created_at,updated_at FROM source.api_tasks WHERE status IN ($retainedStatuses)",
          );
          await txn.execute(
            "INSERT INTO main.api_task_attempts SELECT a.id,a.task_id,a.attempt_number,a.started_at,a.finished_at,a.http_status_code,a.outcome,a.safe_error_code,a.safe_error_message,CASE WHEN length(a.response_excerpt)>2000 THEN substr(a.response_excerpt,1,2000) ELSE a.response_excerpt END FROM source.api_task_attempts a INNER JOIN source.api_tasks t ON t.id=a.task_id WHERE t.status IN ($retainedStatuses) AND a.outcome <> 'succeeded'",
          );
          await txn.execute(
            "INSERT INTO main.api_task_events SELECT e.* FROM source.api_task_events e INNER JOIN source.api_tasks t ON t.id=e.task_id WHERE t.status IN ($retainedStatuses)",
          );
          await txn.execute(
            'INSERT INTO main.api_queue_state SELECT * FROM source.api_queue_state',
          );
          await txn.execute(
            "INSERT INTO main.journal_api_task_links SELECT l.* FROM source.journal_api_task_links l INNER JOIN source.api_tasks t ON t.id=l.task_id WHERE t.status IN ($retainedStatuses)",
          );
        }
      });
      await targetDb.execute('DETACH DATABASE source');
      await targetDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await targetDb.rawQuery('PRAGMA journal_mode=DELETE');
      await snapshotDatabase.close();
      await _validateSnapshotAgainstSource(
        snapshotPath,
        sourcePath,
        includeQueueData: includeQueueData,
      );
      return snapshotPath;
    } catch (_) {
      await snapshotDatabase.close();
      await _deleteSnapshotFiles(snapshotPath);
      rethrow;
    }
  }

  /// Rebuilds the live database without successful API task payloads.
  /// A filtered snapshot is created first; the live file is swapped only after
  /// all user tables and every unfinished/failed task have been copied.
  Future<void> _compactDatabasePreservingIncompleteTasks() async {
    final db = await _db;
    final previousQueueState = await db.query('api_queue_state');
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('api_queue_state', {
      'logical_queue': '__all__',
      'is_paused': 1,
      'pause_reason': 'Оптимизация базы данных',
      'requires_resume_confirmation': 0,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    String? snapshotPath;
    try {
      final running = await db.rawQuery(
        "SELECT COUNT(*) AS count FROM api_tasks WHERE status='running'",
      );
      if ((running.single['count'] as int) > 0) {
        throw StateError(
          'Оптимизация отложена: сейчас выполняется запрос к МойСклад',
        );
      }
      snapshotPath = await _createFilteredBackupSnapshot(
        includeQueueData: true,
      );
      await database.replaceWithSnapshot(snapshotPath);
      final compactDb = await _db;
      await compactDb.transaction((txn) async {
        await txn.delete('api_queue_state');
        for (final row in previousQueueState) {
          await txn.insert('api_queue_state', row);
        }
      });
    } catch (error) {
      try {
        // Restore the exact previous queue state even if the database swap
        // already happened. Otherwise a failed post-swap write can leave the
        // global queue permanently paused under the maintenance reason.
        final currentDb = await _db;
        await currentDb.transaction((txn) async {
          await txn.delete('api_queue_state');
          for (final row in previousQueueState) {
            await txn.insert('api_queue_state', row);
          }
        });
      } catch (restoreError) {
        await _recordError(
          'Восстановление состояния очереди после оптимизации',
          restoreError,
        );
        throw _QueueStateRestoreException(error, restoreError);
      }
      rethrow;
    } finally {
      if (snapshotPath != null) {
        await _deleteSnapshotFiles(snapshotPath);
      }
    }
  }

  Future<void> _deleteSnapshotFiles(String path) async {
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<List<Map<String, dynamic>>> backups() async {
    final folder = await folderUri();
    if (folder == null) return [];
    final result = await _channel.invokeListMethod<dynamic>('listBackupFiles', {
      'folderUri': folder,
    });
    return (result ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where(
          (e) =>
              (e['name'] as String? ?? '').startsWith('lerua_zakup_') &&
              (e['name'] as String).endsWith('.db'),
        )
        .toList()
      ..sort((a, b) => (b['modified'] as int).compareTo(a['modified'] as int));
  }

  // SAF providers and internal storage can report the same ENOSPC condition.
  bool _isNoSpaceError(Object error) {
    final details = error.toString().toLowerCase();
    return details.contains('enospc') ||
        details.contains('no space left on device') ||
        details.contains('not enough space');
  }

  Future<void> _ensureAvailableBackupSpace(
    String folder,
    int requiredBytes,
  ) async {
    if (folder != _appBackupFolder) return;
    const safetyMargin = 1024 * 1024;
    var available = await _channel.invokeMethod<int>(
      'getAvailableStorageBytes',
    );
    while (available != null && available < requiredBytes + safetyMargin) {
      if (!await _deleteOldestBackup()) {
        throw FileSystemException(
          'Недостаточно места для резервной копии. '
          'Сохранены две последние успешные копии.',
        );
      }
      available = await _channel.invokeMethod<int>('getAvailableStorageBytes');
    }
  }

  Future<bool> _deleteOldestBackup() async {
    final list = await backups();
    if (list.length <= 2) return false;
    final oldest = list.last;
    final deleted = await _channel.invokeMethod<bool>('deleteBackupFile', {
      'uri': oldest['uri'],
    });
    return deleted == true;
  }

  Future<void> _rotate(String folder) async {
    final list = await backups();
    for (final item in list.skip(30)) {
      await _channel.invokeMethod<bool>('deleteBackupFile', {
        'uri': item['uri'],
      });
    }
  }

  Future<void> _pruneAfterBackup(DateTime now) async {
    final db = await _db;
    final retentionDays = await journalRetentionDays();
    final cutoff = now
        .subtract(Duration(days: retentionDays))
        .millisecondsSinceEpoch;
    await db.transaction((t) async {
      await t.delete(
        'warehouse_journal_entries',
        where: 'created_at < ?',
        whereArgs: [cutoff],
      );
      await t.delete(
        'api_tasks',
        where: "status IN ('succeeded','failed','cancelled') AND finished_at IS NOT NULL AND finished_at < ?",
        whereArgs: [cutoff],
      );
      await t.delete(
        'warehouse_log',
        where: 'timestamp < ?',
        whereArgs: [cutoff],
      );
    });
  }

  Future<void> exportData({
    required String table,
    required String format,
    DateTime? from,
    DateTime? to,
  }) async {
    try {
      await _exportDataInternal(
        table: table,
        format: format,
        from: from,
        to: to,
      );
    } catch (error) {
      await _recordError('Экспорт данных', error);
      rethrow;
    }
  }

  Future<void> _exportDataInternal({
    required String table,
    required String format,
    DateTime? from,
    DateTime? to,
  }) async {
    final allowed = <String>{
      'products',
      'warehouses',
      'organizations',
      'suppliers',
      'payment_methods',
      'warehouse_journal_entries',
      'api_tasks',
      'warehouse_log',
    };
    if (!allowed.contains(table)) throw ArgumentError.value(table);
    final folder = await folderUri();
    if (folder == null) throw StateError('Сначала выберите папку для экспорта');
    final db = await _db;
    final clauses = <String>[];
    final args = <Object?>[];
    final dateColumn = {
      'products': 'last_synced_at',
      'warehouses': 'last_synced_at',
      'organizations': 'last_synced_at',
      'suppliers': 'last_synced_at',
      'payment_methods': 'updated_at',
      'warehouse_journal_entries': 'created_at',
      'api_tasks': 'created_at',
      'warehouse_log': 'timestamp',
    }[table]!;
    if (from != null) {
      clauses.add('$dateColumn >= ?');
      args.add(from.millisecondsSinceEpoch);
    }
    if (to != null) {
      clauses.add('$dateColumn <= ?');
      args.add(
        to
            .add(const Duration(days: 1))
            .subtract(const Duration(milliseconds: 1))
            .millisecondsSinceEpoch,
      );
    }
    final rows = await db.query(
      table,
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: '$dateColumn DESC',
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final extension = format == 'csv' ? 'csv' : 'json';
    final name = 'lerua_export_${table}_$now.$extension';
    final String output;
    if (extension == 'json') {
      output = jsonEncode(rows);
    } else {
      final columns = rows.isEmpty ? <String>[] : rows.first.keys.toList();
      String cell(Object? v) {
        final s = v?.toString() ?? '';
        return '"${s.replaceAll('"', '""')}"';
      }

      output = [
        columns.map(cell).join(','),
        ...rows.map((r) => columns.map((k) => cell(r[k])).join(',')),
      ].join('\r\n');
    }
    await _channel.invokeMethod<String>('writeBackupFile', {
      'folderUri': folder,
      'fileName': name,
      'bytes': Uint8List.fromList(utf8.encode(output)),
    });
  }

  static const _requiredBackupTables = <String>{
    'schema_migrations',
    'app_settings',
    'sync_runs',
    'products',
    'warehouses',
    'storage_locations',
    'product_storage_assignments',
    'product_warehouse_stock',
    'organizations',
    'payment_methods',
    'suppliers',
    'product_supplier_assignments',
    'inventory_sessions',
    'inventory_lines',
    'business_operations',
    'business_operation_lines',
    'custom_units',
    'product_custom_units',
    'product_transfer_source_preferences',
    'business_operation_supplier_cards',
    'warehouse_journal_entries',
    'warehouse_journal_events',
    'api_tasks',
    'api_task_attempts',
    'api_task_events',
    'api_queue_state',
    'journal_api_task_links',
    'warehouse_log',
  };
  static const _filteredQueueTables = <String>{
    'api_tasks',
    'api_task_attempts',
    'api_task_events',
    'api_queue_state',
    'journal_api_task_links',
  };

  Future<Database> _openValidationDatabase(String path) {
    // No schema version or migration callbacks: inspect the file as-is.
    return database.databaseFactoryInstance.openDatabase(
      path,
      options: OpenDatabaseOptions(
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
  }

  Future<void> _validateBackupDatabaseFile(
    String path, {
    String? expectedSchemaPath,
  }) async {
    final file = File(path);
    if (!await file.exists() || await file.length() == 0) {
      throw const FormatException('Файл резервной копии отсутствует или пуст');
    }
    final check = await _openValidationDatabase(path);
    try {
      final integrity = await check.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty ||
          integrity.any((row) => row.values.first != 'ok')) {
        throw const FormatException('Проверка целостности SQLite не пройдена');
      }
      final tables = await check.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
      );
      final tableNames = tables.map((row) => row['name'] as String).toSet();
      final missingTables = _requiredBackupTables.difference(tableNames);
      if (missingTables.isNotEmpty) {
        throw FormatException(
          'В резервной копии отсутствуют обязательные таблицы: ${missingTables.join(', ')}',
        );
      }
      final migrations = await check.rawQuery(
        'SELECT MAX(version) AS version, COUNT(*) AS count FROM schema_migrations',
      );
      final schemaVersion = (migrations.single['version'] as num?)?.toInt();
      final migrationCount = (migrations.single['count'] as num?)?.toInt() ?? 0;
      if ((schemaVersion != 17 && schemaVersion != 18) || migrationCount == 0) {
        throw FormatException(
          'Неподдерживаемая версия структуры базы данных: ${schemaVersion ?? 'не определена'}',
        );
      }

      if (expectedSchemaPath != null && expectedSchemaPath != path) {
        await check.execute('ATTACH DATABASE ? AS expected_schema', [
          expectedSchemaPath,
        ]);
        try {
          final expectedObjects = await check.rawQuery(
            "SELECT type,name,sql FROM expected_schema.sqlite_master "
            "WHERE type IN ('table','index','view','trigger') "
            "AND name NOT LIKE 'sqlite_%' ORDER BY type,name",
          );
          final actualObjects = await check.rawQuery(
            "SELECT type,name,sql FROM main.sqlite_master "
            "WHERE type IN ('table','index','view','trigger') "
            "AND name NOT LIKE 'sqlite_%' ORDER BY type,name",
          );
          if (expectedObjects.length != actualObjects.length ||
              expectedObjects.asMap().entries.any((entry) {
                final actual = actualObjects[entry.key];
                final expected = entry.value;
                return actual['type'] != expected['type'] ||
                    actual['name'] != expected['name'] ||
                    actual['sql'] != expected['sql'];
              })) {
            throw const FormatException(
              'Структура таблиц, индексов или ограничений резервной копии не совпадает с текущей базой',
            );
          }
        } finally {
          await check.execute('DETACH DATABASE expected_schema');
        }
      }
      final foreignKeyErrors = await check.rawQuery('PRAGMA foreign_key_check');
      if (foreignKeyErrors.isNotEmpty) {
        final first = foreignKeyErrors.first;
        throw FormatException(
          'В резервной копии нарушены связи SQLite: таблица ${first['table']}, '
          'родитель ${first['parent']}, строка ${first['rowid']}',
        );
      }
    } finally {
      await check.close();
    }
  }

  Future<void> _validateSnapshotAgainstSource(
    String snapshotPath,
    String sourcePath, {
    required bool includeQueueData,
  }) async {
    await _validateBackupDatabaseFile(
      snapshotPath,
      expectedSchemaPath: sourcePath,
    );
    final check = await _openValidationDatabase(snapshotPath);
    try {
      await check.execute('ATTACH DATABASE ? AS source', [sourcePath]);
      final sourceTables = await check.rawQuery(
        "SELECT name FROM source.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
      );
      final targetTables = await check.rawQuery(
        "SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
      );
      final sourceNames = sourceTables.map((r) => r['name'] as String).toSet();
      final targetNames = targetTables.map((r) => r['name'] as String).toSet();
      if (sourceNames.difference(targetNames).isNotEmpty ||
          targetNames.difference(sourceNames).isNotEmpty) {
        throw const FormatException(
          'Состав таблиц резервной копии не совпадает с исходной базой',
        );
      }
      for (final table in sourceNames) {
        if (_filteredQueueTables.contains(table)) continue;
        final quoted = '"${table.replaceAll('"', '""')}"';
        final sourceColumns = await check.rawQuery(
          'PRAGMA source.table_info($quoted)',
        );
        final targetColumns = await check.rawQuery(
          'PRAGMA main.table_info($quoted)',
        );
        final sourceColumnNames = sourceColumns
            .map((r) => r['name'] as String)
            .toList();
        final targetColumnNames = targetColumns
            .map((r) => r['name'] as String)
            .toList();
        if (sourceColumnNames.isEmpty ||
            sourceColumnNames.length != targetColumnNames.length ||
            sourceColumnNames.asMap().entries.any(
              (e) => targetColumnNames[e.key] != e.value,
            )) {
          throw FormatException(
            'Структура таблицы $table не совпадает с исходной базой',
          );
        }
        final columns = sourceColumnNames
            .map((n) => '"${n.replaceAll('"', '""')}"')
            .join(',');
        final sourceCount = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM source.$quoted',
        );
        final targetCount = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM main.$quoted',
        );
        if (sourceCount.single['count'] != targetCount.single['count']) {
          throw FormatException(
            'Потеряны записи таблицы $table: исходно ${sourceCount.single['count']}, '
            'в копии ${targetCount.single['count']}',
          );
        }
        final missingRows = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM (SELECT $columns FROM source.$quoted EXCEPT SELECT $columns FROM main.$quoted)',
        );
        final extraRows = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM (SELECT $columns FROM main.$quoted EXCEPT SELECT $columns FROM source.$quoted)',
        );
        if ((missingRows.single['count'] as num).toInt() != 0 ||
            (extraRows.single['count'] as num).toInt() != 0) {
          throw FormatException(
            'Содержимое таблицы $table не совпадает с исходной базой',
          );
        }
      }

      if (includeQueueData) {
        const retained =
            "'pending','running','retry_wait','uncertain','failed'";
        final sourceQueries = <String, String>{
          'api_tasks':
              "SELECT id,task_uid,task_type,logical_queue,status,fifo_sequence,request_json,CASE WHEN length(response_json)>2000 THEN substr(response_json,1,2000) ELSE response_json END,attempts_count,next_attempt_at,started_at,finished_at,created_at,updated_at FROM source.api_tasks WHERE status IN ($retained)",
          'api_task_attempts':
              "SELECT a.id,a.task_id,a.attempt_number,a.started_at,a.finished_at,a.http_status_code,a.outcome,a.safe_error_code,a.safe_error_message,CASE WHEN length(a.response_excerpt)>2000 THEN substr(a.response_excerpt,1,2000) ELSE a.response_excerpt END FROM source.api_task_attempts a INNER JOIN source.api_tasks t ON t.id=a.task_id WHERE t.status IN ($retained) AND a.outcome <> 'succeeded'",
          'api_task_events':
              "SELECT e.* FROM source.api_task_events e INNER JOIN source.api_tasks t ON t.id=e.task_id WHERE t.status IN ($retained)",
          'api_queue_state': 'SELECT * FROM source.api_queue_state',
          'journal_api_task_links':
              "SELECT l.* FROM source.journal_api_task_links l INNER JOIN source.api_tasks t ON t.id=l.task_id WHERE t.status IN ($retained)",
        };
        final targetQueries = <String, String>{
          'api_tasks': 'SELECT id,task_uid,task_type,logical_queue,status,fifo_sequence,request_json,response_json,attempts_count,next_attempt_at,started_at,finished_at,created_at,updated_at FROM main.api_tasks',
          'api_task_attempts': 'SELECT id,task_id,attempt_number,started_at,finished_at,http_status_code,outcome,safe_error_code,safe_error_message,response_excerpt FROM main.api_task_attempts',
          'api_task_events': 'SELECT * FROM main.api_task_events',
          'api_queue_state': 'SELECT * FROM main.api_queue_state',
          'journal_api_task_links': 'SELECT * FROM main.journal_api_task_links',
        };
        for (final table in sourceQueries.keys) {
          final sourceRows = sourceQueries[table]!;
          final targetRows = targetQueries[table]!;
          final missingRows = await check.rawQuery(
            'SELECT COUNT(*) AS count FROM ($sourceRows EXCEPT $targetRows)',
          );
          final extraRows = await check.rawQuery(
            'SELECT COUNT(*) AS count FROM ($targetRows EXCEPT $sourceRows)',
          );
          if ((missingRows.single['count'] as num).toInt() != 0 ||
              (extraRows.single['count'] as num).toInt() != 0) {
            throw FormatException(
              'Содержимое сохранённых задач API не совпадает с исходной базой: $table',
            );
          }
        }
      }
      final sourceForeignKeys = await check.rawQuery(
        'PRAGMA source.foreign_key_check',
      );
      if (sourceForeignKeys.isNotEmpty) {
        throw const FormatException(
          'В исходной базе уже есть нарушенные внешние связи',
        );
      }
      final targetForeignKeys = await check.rawQuery(
        'PRAGMA main.foreign_key_check',
      );
      if (targetForeignKeys.isNotEmpty) {
        throw const FormatException(
          'В резервной копии обнаружены потерянные внешние связи',
        );
      }
    } finally {
      try {
        await check.execute('DETACH DATABASE source');
      } catch (_) {}
      await check.close();
    }
  }

  Future<void> _deleteDatabaseSidecars(String path) async {
    for (final suffix in ['-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> restoreSelectedBackup() async {
    try {
      await _restoreSelectedBackupInternal();
    } catch (error) {
      await _recordError('Восстановление базы данных', error);
      rethrow;
    }
  }

  Future<void> _restoreSelectedBackupInternal() async {
    final uri = await _channel.invokeMethod<String>('chooseBackupFile');
    if (uri == null) return;
    final temp = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}lerua_restore_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final copiedBytes = await _channel.invokeMethod<int>(
      'readBackupFileToPath',
      {'uri': uri, 'destinationPath': temp.path},
    );
    if (copiedBytes == null ||
        copiedBytes <= 0 ||
        !await temp.exists() ||
        await temp.length() != copiedBytes) {
      if (await temp.exists()) await temp.delete();
      throw const FormatException(
        'Файл резервной копии пуст или скопирован не полностью',
      );
    }

    String? stagingPath;
    try {
      // Validate before touching the live database. AppDatabase migrations
      // must never be allowed to make a damaged backup look valid.
      final targetPath = await database.databaseFilePath;
      await _validateBackupDatabaseFile(
        temp.path,
        expectedSchemaPath: targetPath,
      );

      // Stage beside the live database so the final rename is on the same
      // filesystem. replaceWithSnapshot keeps a recoverable original until
      // the replacement has opened successfully.
      stagingPath =
          '$targetPath.restore_staging_${DateTime.now().microsecondsSinceEpoch}.db';
      await temp.copy(stagingPath);
      final staging = File(stagingPath);
      if (!await staging.exists() || await staging.length() != copiedBytes) {
        throw const FormatException(
          'Не удалось полностью подготовить файл для восстановления',
        );
      }
      await _validateBackupDatabaseFile(
        stagingPath,
        expectedSchemaPath: targetPath,
      );
      await database.replaceWithSnapshot(stagingPath);
    } finally {
      if (stagingPath != null) {
        await _deleteDatabaseSidecars(stagingPath);
        final staging = File(stagingPath);
        if (await staging.exists()) await staging.delete();
      }
      if (await temp.exists()) await temp.delete();
      await _deleteDatabaseSidecars(temp.path);
    }
  }
}

/// Copies a table from the attached source database while tolerating columns
/// introduced by newer app migrations. Missing destination columns are left
/// to SQLite defaults (for example receipt_use_base_unit DEFAULT 0).
Future<void> copyTableWithCompatibleColumns(
  Transaction transaction,
  String table, {
  bool replaceConflicts = false,
}) async {
  final quoted = '"${table.replaceAll('"', '""')}"';
  final sourceInfo = await transaction.rawQuery(
    'PRAGMA source.table_info($quoted)',
  );
  final targetInfo = await transaction.rawQuery(
    'PRAGMA main.table_info($quoted)',
  );
  final sourceColumns = sourceInfo
      .map((column) => column['name'] as String)
      .toSet();
  final commonColumns = targetInfo
      .map((column) => column['name'] as String)
      .where(sourceColumns.contains)
      .toList();
  if (commonColumns.isEmpty) return;
  final columnList = commonColumns
      .map((column) => '"${column.replaceAll('"', '""')}"')
      .join(',');
  final insertMode = replaceConflicts ? 'INSERT OR REPLACE' : 'INSERT';
  await transaction.execute(
    '$insertMode INTO main.$quoted ($columnList) '
    'SELECT $columnList FROM source.$quoted',
  );
}
