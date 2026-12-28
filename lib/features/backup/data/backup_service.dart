import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../../core/diagnostics/emergency_diagnostic_sink.dart';
import '../../warehouse_log/data/warehouse_log_repository.dart';
import '../../warehouse_log/domain/warehouse_log_entry.dart';

/// The database replacement is the commit point. Maintenance or cleanup
/// failures after that point are warnings, not a failed restore.
enum BackupRestoreResult { cancelled, restored, restoredWithWarnings }

class BackupService {
  BackupService({
    required this.database,
    this.warehouseLog,
    this.beforeRestore,
    this.afterRestore,
  });
  final AppDatabase database;
  final WarehouseLogRepository? warehouseLog;
  final Future<void> Function()? beforeRestore;
  final Future<void> Function()? afterRestore;
  Future<String>? _backupFuture;
  bool _restoring = false;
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
    await db.transaction((txn) async {
      final rows = await txn.query(
        'app_settings',
        columns: ['value'],
        where: 'key=?',
        whereArgs: ['backup_folder_uri'],
      );
      final value = rows.isEmpty ? null : rows.single['value'] as String?;
      final previous = value == null || value.trim().isEmpty
          ? _appBackupFolder
          : value;
      if (previous != uri) {
        await txn.delete(
          'app_settings',
          where: 'key=?',
          whereArgs: ['backup_last_success_at'],
        );
      }
      await txn.insert('app_settings', {
        'key': 'backup_folder_uri',
        'value': uri,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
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
    if (_restoring) return;
    final folder = await folderUri();
    if (folder == null) return;
    final last = await lastBackupAt();
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 24)) {
      return;
    }
    if (!_restoring) await createBackup();
  }

  Future<String> createBackup() {
    if (_restoring) {
      return Future.error(StateError('Дождитесь завершения восстановления'));
    }
    final active = _backupFuture;
    if (active != null) return active;
    final future = _createBackupGuarded();
    _backupFuture = future;
    return future.whenComplete(() => _backupFuture = null);
  }

  Future<String> _createBackupGuarded() async {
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
    // Trim disposable API history in short transactions. Never replace or
    // close the live database during an ordinary backup: the UI, calendar and
    // repositories continue using this connection while the snapshot is built.
    try {
      await _compactDatabasePreservingIncompleteTasks();
    } catch (error) {
      // Do not write a second error into the locked primary database.
      await EmergencyDiagnosticSink.record('Backup.apiHistoryCleanup', error);
    }
    final snapshotPath = await _createFilteredBackupSnapshot();
    String? uri;
    try {
      final snapshot = File(snapshotPath);
      final snapshotBytes = await snapshot.length();
      await _ensureAvailableBackupSpace(folder, snapshotBytes);
      try {
        uri = await _channel.invokeMethod<String>('writeBackupFileFromPath', {
          'folderUri': folder,
          'fileName': name,
          'sourcePath': snapshotPath,
        });
        if (uri == null) {
          throw StateError('Не удалось сохранить резервную копию');
        }
      } catch (error) {
        if (_isNoSpaceError(error)) {
          throw const FileSystemException(
            'Недостаточно места для новой резервной копии. '
            'Освободите место или выберите другую папку. Старые копии сохранены.',
          );
        }
        rethrow;
      }
      try {
        final verifiedBytes = await _channel.invokeMethod<int>(
          'verifyBackupFile',
          {'uri': uri, 'expectedSchemaVersion': AppDatabase.schemaVersion},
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
          await _verifyIdenticalFiles(roundTripPath, snapshotPath);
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
    await db.transaction((txn) async {
      final rows = await txn.query(
        'app_settings',
        columns: ['value'],
        where: 'key=?',
        whereArgs: ['backup_folder_uri'],
      );
      final value = rows.isEmpty ? null : rows.single['value'] as String?;
      final currentFolder = value == null || value.trim().isEmpty
          ? _appBackupFolder
          : value;
      if (currentFolder != folder) return;
      await txn.insert('app_settings', {
        'key': 'backup_last_success_at',
        'value': '${now.millisecondsSinceEpoch}',
        'updated_at': now.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    try {
      await _rotate(folder, verifiedUri: uri, verifiedName: name);
      await _pruneAfterBackup(now);
    } catch (error) {
      await EmergencyDiagnosticSink.record('Backup.retentionCleanup', error);
    }
    return name;
  }

  /// Builds a small, consistent SQLite snapshot instead of copying the live
  /// database (which can contain gigabytes of disposable API queue payloads).
  Future<String> _createFilteredBackupSnapshot({
    String? inputPath,
    String? outputPath,
    int? migrateFromVersion,
  }) async {
    // ATTACH reads the live database through SQLite's WAL snapshot semantics.
    // A forced FULL checkpoint here would contend with active writers.
    final sourcePath = inputPath ?? await database.databaseFilePath;
    if (!await File(sourcePath).exists()) {
      throw StateError('Файл базы данных не найден');
    }
    final snapshotPath =
        outputPath ??
        '$sourcePath.backup_snapshot_${DateTime.now().microsecondsSinceEpoch}.db';
    final snapshotDatabase = database.atPath(snapshotPath);
    try {
      final targetDb = await snapshotDatabase.database;
      await targetDb.execute('ATTACH DATABASE ? AS source', [sourcePath]);
      // Dedicated snapshot connection. A top-level SAVEPOINT starts deferred,
      // so only the destination takes a write lock. Validate the same WAL snapshot.
      final txn = targetDb;
      await txn.execute('SAVEPOINT copy_snapshot');
      try {
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        // Android SQLite initializes its own locale metadata on each
        // connection. Do not copy or compare this platform-managed row.
        final tables = await txn.rawQuery(
          "SELECT name FROM source.sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata' ORDER BY name",
        );
        final sourceNames = tables.map((row) => row['name'] as String).toSet();
        final targetNames = (await txn.rawQuery(
          "SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'",
        )).map((row) => row['name'] as String).toSet();
        final expectedSourceNames = Set<String>.from(targetNames);
        if (migrateFromVersion != null && migrateFromVersion < 19)
          expectedSourceNames.remove('supplier_invoice_steps');
        if (!setEquals(sourceNames, expectedSourceNames)) {
          throw const FormatException(
            'Набор таблиц резервной копии не совпадает с текущей схемой',
          );
        }
        for (final table in sourceNames) {
          await _matchingColumns(txn, table);
          if (_filteredQueueTables.contains(table)) {
            await _copyInventoryEvidence(txn, table);
            continue;
          }
          await copyTableWithCompatibleColumns(
            txn,
            table,
            replaceConflicts: table == 'schema_migrations',
          );
        }
        await _preserveSequences(txn, sourceNames);
        await _compareAttached(txn, migrateFromVersion: migrateFromVersion);
        await txn.execute('RELEASE copy_snapshot');
      } catch (_) {
        await txn.execute('ROLLBACK TO copy_snapshot');
        await txn.execute('RELEASE copy_snapshot');
        rethrow;
      }
      await targetDb.execute('DETACH DATABASE source');
      await targetDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await targetDb.rawQuery('PRAGMA journal_mode=DELETE');
      await snapshotDatabase.close();
      await _validateBackupDatabaseFile(snapshotPath);
      return snapshotPath;
    } catch (_) {
      await snapshotDatabase.close();
      await _deleteSnapshotFiles(snapshotPath);
      rethrow;
    }
  }

  /// Removes disposable successful API history without replacing the live
  /// database file or holding one long transaction.
  ///
  /// The app's other repositories keep their existing Database handle. Every
  /// batch commits independently so calendar/receipt writes can run between
  /// batches. Failed and unfinished tasks are retained.
  Future<void> _compactDatabasePreservingIncompleteTasks() async {
    const batchSize = 100;

    while (true) {
      final deleted = await database.trackedTransaction(
        'Backup: delete successful API tasks',
        (txn) => txn.rawDelete(
          "DELETE FROM api_tasks WHERE id IN ("
          "SELECT id FROM api_tasks WHERE status='succeeded' AND task_type NOT IN ($_inventoryWriteTypes) "
          "ORDER BY id LIMIT $batchSize)",
        ),
      );
      if (deleted == 0) break;
      await Future<void>.delayed(Duration.zero);
    }

    const retainedStatuses =
        "'pending','running','retry_wait','uncertain','failed'";
    while (true) {
      final changed = await database.trackedTransaction(
        'Backup: trim retained API task responses',
        (txn) => txn.rawUpdate(
          "UPDATE api_tasks SET response_json=substr(response_json,1,2000) "
          "WHERE id IN (SELECT id FROM api_tasks "
          "WHERE status IN ($retainedStatuses) AND task_type NOT IN ($_inventoryWriteTypes) "
          "AND response_json IS NOT NULL AND length(response_json)>2000 "
          "ORDER BY id LIMIT $batchSize)",
        ),
      );
      if (changed == 0) break;
      await Future<void>.delayed(Duration.zero);
    }

    while (true) {
      final changed = await database.trackedTransaction(
        'Backup: trim failed API attempt excerpts',
        (txn) => txn.rawUpdate(
          "UPDATE api_task_attempts "
          "SET response_excerpt=substr(response_excerpt,1,2000) "
          "WHERE id IN (SELECT id FROM api_task_attempts "
          "WHERE outcome <> 'succeeded' AND task_id NOT IN (SELECT id FROM api_tasks WHERE task_type IN ($_inventoryWriteTypes)) AND response_excerpt IS NOT NULL "
          "AND length(response_excerpt)>2000 ORDER BY id LIMIT $batchSize)",
        ),
      );
      if (changed == 0) break;
      await Future<void>.delayed(Duration.zero);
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
    return _backupsForFolder(folder);
  }

  Future<List<Map<String, dynamic>>> _backupsForFolder(String folder) async {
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
      ..sort(
        (a, b) =>
            (b['modified'] as int? ?? 0).compareTo(a['modified'] as int? ?? 0),
      );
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
    const safetyMargin = 1024 * 1024;
    final available = await _channel.invokeMethod<int>(
      'getAvailableStorageBytes',
    );
    // The verified snapshot already exists. Reserve space for its round-trip
    // read, plus the saved copy if it will reside on this filesystem.
    final required =
        requiredBytes * (folder == _appBackupFolder ? 2 : 1) + safetyMargin;
    if (available != null && available < required) {
      // Never delete a previous verified copy before the new copy is verified.
      throw const FileSystemException(
        'Недостаточно места для новой резервной копии. '
        'Освободите место или выберите другую папку. Старые копии сохранены.',
      );
    }
  }

  Future<void> _rotate(
    String folder, {
    required String verifiedUri,
    required String verifiedName,
  }) async {
    final list = await _backupsForFolder(folder);
    // SAF timestamps can be unknown (0), inaccurate, or delayed. Always
    // reserve a slot for the newly read-back/verified file by its identity.
    // If the provider has not listed it yet, defer retention entirely.
    bool isVerified(Map<String, dynamic> item) =>
        item['uri'] == verifiedUri || item['name'] == verifiedName;
    final protectedCount = list.where(isVerified).length;
    if (protectedCount == 0) return;
    final oldLimit = protectedCount < 30 ? 30 - protectedCount : 0;
    for (final item in list.where((item) => !isVerified(item)).skip(oldLimit)) {
      await _channel.invokeMethod<bool>('deleteBackupFile', {
        'uri': item['uri'],
      });
    }
  }

  Future<void> _pruneAfterBackup(DateTime now) async {
    final retentionDays = await journalRetentionDays();
    final cutoff = now
        .subtract(Duration(days: retentionDays))
        .millisecondsSinceEpoch;

    Future<void> deleteInBatches({
      required String table,
      required String idColumn,
      required String where,
      required List<Object?> whereArgs,
    }) async {
      while (true) {
        final deleted = await database.trackedTransaction(
          'Backup retention: $table',
          (txn) => txn.rawDelete(
            'DELETE FROM $table WHERE $idColumn IN ('
            'SELECT $idColumn FROM $table WHERE $where '
            'ORDER BY $idColumn LIMIT 100)',
            whereArgs,
          ),
        );
        if (deleted == 0) break;
        // Yield between short transactions so interactive writes are not
        // starved by background retention cleanup.
        await Future<void>.delayed(Duration.zero);
      }
    }

    await deleteInBatches(
      table: 'warehouse_journal_entries',
      idColumn: 'id',
      where: 'created_at < ?',
      whereArgs: [cutoff],
    );
    await deleteInBatches(
      table: 'api_tasks',
      idColumn: 'id',
      where:
          "status IN ('succeeded','failed','cancelled') AND task_type NOT IN ($_inventoryWriteTypes) "
          'AND finished_at IS NOT NULL AND finished_at < ?',
      whereArgs: [cutoff],
    );
    await deleteInBatches(
      table: 'warehouse_log',
      idColumn: 'id',
      where: 'timestamp < ?',
      whereArgs: [cutoff],
    );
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

  static const _inventoryWriteTypes =
      "'inventory_create','inventory_recalculate_calculated_quantity','inventory_position_update'";

  // Keep the durable evidence of inventory writes, never their executable
  // queue state. Pending/running/retry_wait (and unknown future states) become
  // uncertain in the portable copy; the live queue is not modified.
  static const _terminalInventoryStates =
      "'succeeded','failed','cancelled','uncertain'";

  String _inventoryEvidenceFilter(
    String table,
    String schema,
  ) => switch (table) {
    'api_tasks' => 'task_type IN ($_inventoryWriteTypes)',
    'api_task_attempts' || 'api_task_events' || 'journal_api_task_links' =>
      'task_id IN (SELECT id FROM $schema.api_tasks WHERE task_type IN ($_inventoryWriteTypes))',
    _ => '0',
  };

  String _inventoryEvidenceSelect(
    String table,
    List<String> columns,
    String schema,
  ) {
    final projected = columns
        .map((column) {
          final q = _quote(column);
          if (schema == 'source' &&
              table == 'api_tasks' &&
              column == 'status') {
            return "CASE WHEN status IN ($_terminalInventoryStates) THEN status ELSE 'uncertain' END AS $q";
          }
          return q;
        })
        .join(',');
    final filter = schema == 'source'
        ? _inventoryEvidenceFilter(table, schema)
        : '1';
    return 'SELECT $projected FROM $schema.${_quote(table)} WHERE $filter';
  }

  Future<void> _copyInventoryEvidence(Database check, String table) async {
    final columns = await _matchingColumns(check, table);
    await check.execute(
      'INSERT INTO main.${_quote(table)} (${columns.map(_quote).join(',')}) '
      '${_inventoryEvidenceSelect(table, columns, 'source')}',
    );
  }

  Future<Database> _openValidationDatabase(String path) {
    // No schema version or migration callbacks: inspect the file as-is.
    return database.databaseFactoryInstance.openDatabase(
      path,
      options: OpenDatabaseOptions(
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
  }

  Future<int> _validateBackupDatabaseFile(String path) async {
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
      final userVersion = (await check.rawQuery('PRAGMA user_version'))
          .single
          .values
          .single;
      if ((![17, 18, AppDatabase.schemaVersion].contains(schemaVersion)) ||
          migrationCount == 0 ||
          schemaVersion != userVersion) {
        throw FormatException(
          'Неподдерживаемая версия структуры базы данных: ${schemaVersion ?? 'не определена'}',
        );
      }

      if (schemaVersion == 19 && !tableNames.contains('supplier_invoice_steps'))
        throw const FormatException('Нет журнала физических накладных.');
      final unsupported = await check.rawQuery(
        "SELECT name FROM sqlite_master WHERE type IN ('view','trigger') "
        "OR (type='table' AND upper(sql) LIKE 'CREATE VIRTUAL TABLE%')",
      );
      if (unsupported.isNotEmpty) {
        throw const FormatException(
          'Резервная копия содержит неподдерживаемые объекты SQLite',
        );
      }
      final foreignKeyErrors = await check.rawQuery('PRAGMA foreign_key_check');
      if (foreignKeyErrors.isNotEmpty) {
        final first = foreignKeyErrors.first;
        throw FormatException(
          'В резервной копии нарушены связи SQLite: таблица ${first['table']}, '
          'родитель ${first['parent']}, строка ${first['rowid']}',
        );
      }
      return schemaVersion!;
    } finally {
      await check.close();
    }
  }

  // Older backups must never erase known remote document identity or allow a
  // receipt that this installation already sent to be generated again.
  Future<void> _protectKnownInvoiceHistory(String stagingPath) async {
    final live = await database.database;
    final known = await live.query('supplier_invoice_steps');
    if (known.isEmpty) return;
    final staging = await _openValidationDatabase(stagingPath);
    try {
      final copied = await staging.query('supplier_invoice_steps');
      final byUid = {for (final row in copied) row['step_uid']: row};
      for (final row in known) {
        final saved = byUid[row['step_uid']];
        if (saved == null ||
            saved['request_json'] != row['request_json'] ||
            saved['external_code'] != row['external_code'] ||
            (row['state'] == 'abandoned' && saved['state'] != 'abandoned') ||
            (row['state'] == 'succeeded' &&
                (saved['state'] != 'succeeded' ||
                    saved['remote_id'] != row['remote_id'])))
          throw StateError(
            'Резервная копия старее известных приёмок. Восстановление заблокировано во избежание дублей.',
          );
      }
    } finally {
      await staging.close();
    }
  }

  Future<void> _protectKnownInventoryHistory(String stagingPath) async {
    final live = await database.database;
    final sessions = await live.query(
      'inventory_sessions',
      where: "status != 'draft' OR moysklad_id IS NOT NULL OR moysklad_href IS NOT NULL",
    );
    final tasks = await live.query(
      'api_tasks',
      where: 'task_type IN ($_inventoryWriteTypes)',
    );
    if (sessions.isEmpty && tasks.isEmpty) return;
    final staging = await _openValidationDatabase(stagingPath);
    Never blocked() => throw StateError(
      'Резервная копия не содержит полные сведения об отправленных инвентаризациях или их сверке. Восстановление заблокировано.',
    );
    try {
      final byUid = {
        for (final row in await staging.query('inventory_sessions'))
          row['session_uid']: row,
      };
      for (final session in sessions) {
        final saved = byUid[session['session_uid']];
        if (saved == null || !mapEquals(saved, session)) blocked();
        final lines = await live.query(
          'inventory_lines',
          where: 'session_id=?',
          whereArgs: [session['id']],
          orderBy: 'id',
        );
        final savedLines = await staging.query(
          'inventory_lines',
          where: 'session_id=?',
          whereArgs: [saved['id']],
          orderBy: 'id',
        );
        if (lines.length != savedLines.length) blocked();
        for (var i = 0; i < lines.length; i++) {
          if (!mapEquals(lines[i], savedLines[i])) blocked();
        }
      }
      final savedTasks = {
        for (final row in await staging.query('api_tasks'))
          row['task_uid']: row,
      };
      for (final task in tasks) {
        final saved = savedTasks[task['task_uid']];
        final status = task['status'];
        final expected = <String, Object?>{
          ...task,
          'status':
              const {
                'succeeded',
                'failed',
                'cancelled',
                'uncertain',
              }.contains(status)
              ? status
              : 'uncertain',
        };
        if (saved == null || !mapEquals(expected, saved)) blocked();
        // Retry rules depend on the attempt count and definitive HTTP outcomes.
        for (final table in ['api_task_attempts', 'api_task_events']) {
          final rows = await live.query(
            table,
            where: 'task_id=?',
            whereArgs: [task['id']],
            orderBy: 'id',
          );
          final snapshot = await staging.query(
            table,
            where: 'task_id=?',
            whereArgs: [saved['id']],
            orderBy: 'id',
          );
          if (rows.length != snapshot.length) blocked();
          for (var i = 0; i < rows.length; i++) {
            if (!mapEquals(rows[i], snapshot[i])) blocked();
          }
        }
      }
    } finally {
      await staging.close();
    }
  }

  Future<void> _verifyIdenticalFiles(String first, String second) async {
    final a = await File(first).open();
    try {
      final b = await File(second).open();
      try {
        while (true) {
          final left = await a.read(64 * 1024);
          final right = await b.read(64 * 1024);
          if (!listEquals(left, right)) {
            throw const FormatException(
              'Данные резервной копии изменились при сохранении',
            );
          }
          if (left.isEmpty) return;
        }
      } finally {
        await b.close();
      }
    } finally {
      await a.close();
    }
  }

  String _quote(String identifier) => '"${identifier.replaceAll('"', '""')}"';

  // ALTER TABLE migrations append columns in a different order than a
  // fresh installation. The canonical target enforces its own constraints.
  Future<List<String>> _matchingColumns(Database check, String table) async {
    final quoted = _quote(table);
    final source = await check.rawQuery('PRAGMA source.table_info($quoted)');
    final target = await check.rawQuery('PRAGMA main.table_info($quoted)');
    final sourceByName = {for (final row in source) row['name']: row};
    if (source.isEmpty ||
        source.length != target.length ||
        target.any((row) {
          final before = sourceByName[row['name']];
          return before == null ||
              (before['type'] as String).toUpperCase() !=
                  (row['type'] as String).toUpperCase() ||
              before['pk'] != row['pk'];
        })) {
      throw FormatException(
        'Структура таблицы $table не совпадает с текущей схемой',
      );
    }
    return target.map((row) => row['name'] as String).toList();
  }

  // Explicit row inserts preserve IDs but the high-water mark is otherwise
  // lost when the highest ID had previously been deleted.
  Future<void> _preserveSequences(Database check, Set<String> tables) async {
    final sequences = await check.rawQuery(
      'SELECT name,seq FROM source.sqlite_sequence',
    );
    for (final row in sequences) {
      final name = row['name'];
      final seq = row['seq'];
      if (name is! String ||
          !tables.contains(name) ||
          name == 'api_queue_state')
        continue;
      if (_filteredQueueTables.contains(name) &&
          (await check.rawQuery(
                'SELECT COUNT(*) AS count FROM main.${_quote(name)}',
              )).single['count'] ==
              0)
        continue;
      if (seq is! int || seq < 0)
        throw const FormatException('Некорректный счётчик SQLite');
      final current = await check.rawQuery(
        'SELECT seq FROM main.sqlite_sequence WHERE name=?',
        [name],
      );
      if (current.isEmpty) {
        await check.rawInsert(
          'INSERT INTO main.sqlite_sequence(name,seq) VALUES (?,?)',
          [name, seq],
        );
      } else {
        await check.rawUpdate(
          'UPDATE main.sqlite_sequence SET seq=MAX(seq,?) WHERE name=?',
          [seq, name],
        );
      }
    }
  }

  Future<void> _compareAttached(
    Database check, {
    required int? migrateFromVersion,
  }) async {
    final names = (await check.rawQuery(
      "SELECT name FROM source.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata' ORDER BY name",
    )).map((row) => row['name'] as String);
    for (final table in names) {
      final quoted = _quote(table);
      final columns = await _matchingColumns(check, table);
      if (_filteredQueueTables.contains(table)) {
        final sourceRows = _inventoryEvidenceSelect(table, columns, 'source');
        final targetRows = _inventoryEvidenceSelect(table, columns, 'main');
        final missing = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM ($sourceRows EXCEPT $targetRows)',
        );
        final extra = await check.rawQuery(
          'SELECT COUNT(*) AS count FROM ($targetRows EXCEPT $sourceRows)',
        );
        if (missing.single['count'] != 0 || extra.single['count'] != 0) {
          throw FormatException(
            'Данные сверки инвентаризации в резервной копии не совпадают: $table',
          );
        }
        continue;
      }
      // Binary collation + storage type prevent case-insensitive equality
      // concealing changed values.
      final select = columns
          .map((name) {
            final col = _quote(name);
            return 'typeof($col), $col COLLATE BINARY';
          })
          .join(',');
      final targetFilter =
          migrateFromVersion != null && table == 'schema_migrations'
          ? ' WHERE version <= $migrateFromVersion'
          : '';
      final sourceRows = 'SELECT $select FROM source.$quoted';
      final targetRows = 'SELECT $select FROM main.$quoted$targetFilter';
      final sourceCount = await check.rawQuery(
        'SELECT COUNT(*) AS count FROM source.$quoted',
      );
      final targetCount = await check.rawQuery(
        'SELECT COUNT(*) AS count FROM main.$quoted$targetFilter',
      );
      if (sourceCount.single['count'] != targetCount.single['count']) {
        throw FormatException(
          'Количество строк таблицы $table не совпадает с исходной базой',
        );
      }
      final missing = await check.rawQuery(
        'SELECT COUNT(*) AS count FROM ($sourceRows EXCEPT $targetRows)',
      );
      final extra = await check.rawQuery(
        'SELECT COUNT(*) AS count FROM ($targetRows EXCEPT $sourceRows)',
      );
      if (missing.single['count'] != 0 || extra.single['count'] != 0) {
        throw FormatException(
          'Содержимое таблицы $table не совпадает с исходной базой',
        );
      }
    }
    if ((await check.rawQuery('PRAGMA source.foreign_key_check')).isNotEmpty) {
      throw const FormatException(
        'В исходной базе уже есть нарушенные внешние связи',
      );
    }
    if ((await check.rawQuery('PRAGMA main.foreign_key_check')).isNotEmpty) {
      throw const FormatException('В резервной копии нарушены внешние связи');
    }
  }

  Future<void> _deleteDatabaseSidecars(String path) async {
    for (final suffix in ['-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<BackupRestoreResult> restoreSelectedBackup({String? uri}) async {
    if (_restoring) throw StateError('Восстановление уже выполняется');
    _restoring = true;
    try {
      final activeBackup = _backupFuture;
      if (activeBackup != null) await activeBackup;
      return await _restoreSelectedBackupInternal(uri);
    } catch (error) {
      await _recordError('Восстановление базы данных', error);
      rethrow;
    } finally {
      _restoring = false;
    }
  }

  Future<BackupRestoreResult> _restoreSelectedBackupInternal(
    String? selectedUri,
  ) async {
    final uri =
        selectedUri ?? await _channel.invokeMethod<String>('chooseBackupFile');
    if (uri == null) return BackupRestoreResult.cancelled;
    final temp = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}lerua_restore_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    String? stagingPath;
    var maintenanceWarning = false;
    try {
      final copiedBytes = await _channel.invokeMethod<int>(
        'readBackupFileToPath',
        {'uri': uri, 'destinationPath': temp.path},
      );
      if (copiedBytes == null ||
          copiedBytes <= 0 ||
          !await temp.exists() ||
          await temp.length() != copiedBytes) {
        throw const FormatException(
          'Файл резервной копии пуст или скопирован не полностью',
        );
      }

      // Inspect the file before any migration can hide damage. Rebuild only
      // from its data; never import SQL objects or executable API tasks.
      final version = await _validateBackupDatabaseFile(temp.path);
      final targetPath = await database.databaseFilePath;
      stagingPath =
          '$targetPath.restore_staging_${DateTime.now().microsecondsSinceEpoch}.db';
      await _createFilteredBackupSnapshot(
        inputPath: temp.path,
        outputPath: stagingPath,
        migrateFromVersion: version < AppDatabase.schemaVersion
            ? version
            : null,
      );
      var maintenanceStarted = false;
      try {
        await beforeRestore?.call();
        maintenanceStarted = beforeRestore != null;
        await _protectKnownInvoiceHistory(stagingPath);
        await _protectKnownInventoryHistory(stagingPath);
        // SAF folder grants are specific to this installation/device.
        await _preserveLocalBackupSettings(stagingPath);
        await database.replaceWithSnapshot(stagingPath);
      } finally {
        if (maintenanceStarted) {
          try {
            await afterRestore?.call();
          } catch (error) {
            // If replacement committed, the database is already restored;
            // otherwise the original exception must remain the primary error.
            maintenanceWarning = true;
            await EmergencyDiagnosticSink.record('Restore.resume', error);
          }
        }
      }
    } finally {
      // Cleanup must never mask a pre-commit error or turn a committed
      // replacement into a failure. Try each temporary path independently.
      for (final path in [?stagingPath, temp.path]) {
        try {
          await _deleteSnapshotFiles(path);
        } catch (error) {
          maintenanceWarning = true;
          await EmergencyDiagnosticSink.record(
            'Restore.temporaryCleanup',
            error,
          );
        }
      }
    }
    return maintenanceWarning
        ? BackupRestoreResult.restoredWithWarnings
        : BackupRestoreResult.restored;
  }

  Future<void> _preserveLocalBackupSettings(String stagingPath) async {
    final db = await _db;
    const where = "key IN ('backup_folder_uri','backup_last_success_at')";
    final currentSettings = await db.query('app_settings', where: where);
    final staging = await database.databaseFactoryInstance.openDatabase(
      stagingPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      await staging.transaction((txn) async {
        await txn.delete('app_settings', where: where);
        for (final row in currentSettings) {
          await txn.insert('app_settings', row);
        }
      });
      await staging.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await staging.rawQuery('PRAGMA journal_mode=DELETE');
    } finally {
      await staging.close();
    }
  }
}

/// Copies a table from the attached source database while tolerating columns
/// introduced by newer app migrations. Missing destination columns are left
/// to SQLite defaults (for example receipt_use_base_unit DEFAULT 0).
Future<void> copyTableWithCompatibleColumns(
  DatabaseExecutor transaction,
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
