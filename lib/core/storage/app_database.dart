import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;

import '../diagnostics/emergency_diagnostic_sink.dart';

/// Единственная SQLite-база приложения. Модули разделены таблицами и репозиториями.
class SqliteActivitySnapshot {
  const SqliteActivitySnapshot({this.activeOperation, this.waitingCount = 0});
  final String? activeOperation;
  final int waitingCount;
  bool get isBusy => activeOperation != null || waitingCount > 0;
}

class AppDatabase {
  static const schemaVersion = 19;
  AppDatabase({this.databaseFactory, this.databasePath});
  final sqflite.DatabaseFactory? databaseFactory;
  final String? databasePath;
  sqflite.DatabaseFactory get _factory =>
      databaseFactory ?? sqflite.databaseFactory;
  sqflite.DatabaseFactory get databaseFactoryInstance => _factory;
  AppDatabase atPath(String path) =>
      AppDatabase(databaseFactory: _factory, databasePath: path);
  Future<sqflite.Database>? _pending;
  Completer<void>? _replacementGate;
  final ValueNotifier<SqliteActivitySnapshot> activity = ValueNotifier(
    const SqliteActivitySnapshot(),
  );
  Future<void> _transactionTail = Future<void>.value();
  int _waitingTransactions = 0;

  void _publishActivity(String? activeOperation) {
    final snapshot = SqliteActivitySnapshot(
      activeOperation: activeOperation,
      waitingCount: _waitingTransactions,
    );
    // Database access can begin from a screen's initState while the Navigator
    // is still building. Notify the global indicator after that build frame.
    scheduleMicrotask(() => activity.value = snapshot);
  }

  Future<sqflite.Database> get database async {
    // Do not open/recover the file in the gap between the two restore
    // renames. Readers wait for the swap to commit or roll back.
    while (_replacementGate != null) {
      await _replacementGate!.future;
    }
    final pending = _pending ??= _openTracked();
    try {
      return await pending;
    } catch (_) {
      // A failed open produced no database handle. Do not retain the failed
      // future: Home can retry later and shutdown has nothing to close.
      if (identical(_pending, pending)) _pending = null;
      rethrow;
    }
  }

  Future<sqflite.Database> _openTracked() async {
    _publishActivity('Подготовка базы данных');
    try {
      return await _open();
    } finally {
      _publishActivity(null);
    }
  }

  /// Runs a database operation with diagnostics that do not write to SQLite.
  /// This is deliberately observational: it never retries or hides lock errors.
  Future<T> trackOperation<T>(
    String component,
    Future<T> Function() action, {
    Duration warningThreshold = const Duration(seconds: 2),
  }) async {
    final stopwatch = Stopwatch()..start();
    var finished = false;
    final timer = Timer(warningThreshold, () {
      if (!finished) {
        unawaited(
          EmergencyDiagnosticSink.record(
            'SQLite still active: $component after ${warningThreshold.inMilliseconds}ms',
            TimeoutException('SQLite operation exceeded diagnostic threshold'),
          ),
        );
      }
    });
    try {
      return await action();
    } catch (error) {
      final details = error.toString().toUpperCase();
      if (details.contains('SQLITE_BUSY') ||
          details.contains('DATABASE IS LOCKED') ||
          details.contains('CODE 5')) {
        unawaited(
          EmergencyDiagnosticSink.record('SQLite busy: $component', error),
        );
      }
      rethrow;
    } finally {
      finished = true;
      timer.cancel();
      stopwatch.stop();
      if (stopwatch.elapsed >= warningThreshold) {
        unawaited(
          EmergencyDiagnosticSink.record(
            'SQLite slow: $component ${stopwatch.elapsedMilliseconds}ms',
            TimeoutException('SQLite operation completed slowly'),
          ),
        );
      }
    }
  }

  /// Executes a write transaction and retries only transient SQLite lock
  /// failures. The callback must contain database work only: it may be replayed
  /// after SQLite rejects BEGIN IMMEDIATE before the transaction starts.
  Future<T> runTransaction<T>(
    sqflite.Database db,
    Future<T> Function(sqflite.Transaction txn) action, {
    String component = 'Запись в базу данных',
    int maxRetries = 3,
  }) async {
    _waitingTransactions++;
    _publishActivity(activity.value.activeOperation);
    final previous = _transactionTail;
    final turn = Completer<void>();
    _transactionTail = turn.future;
    await previous;
    _waitingTransactions--;
    _publishActivity(component);
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          return await db.transaction(action);
        } catch (error) {
          final details = error.toString().toUpperCase();
          final isBusy =
              details.contains('SQLITE_BUSY') ||
              details.contains('DATABASE IS LOCKED') ||
              details.contains('CODE 5');
          if (!isBusy || attempt >= maxRetries) rethrow;
          unawaited(
            EmergencyDiagnosticSink.record(
              'SQLite transaction retry: ' +
                  component +
                  ' (' +
                  (attempt + 1).toString() +
                  '/' +
                  maxRetries.toString() +
                  ')',
              error,
            ),
          );
          await Future<void>.delayed(
            Duration(milliseconds: 150 * (1 << attempt)),
          );
        }
      }
    } finally {
      _publishActivity(null);
      turn.complete();
    }
  }

  Future<T> trackedTransaction<T>(
    String component,
    Future<T> Function(sqflite.Transaction txn) action, {
    Duration warningThreshold = const Duration(seconds: 2),
  }) => trackOperation(
    component,
    () async => runTransaction(await database, action, component: component),
    warningThreshold: warningThreshold,
  );

  Future<String> get databaseFilePath async =>
      databasePath ??
      p.join(await _factory.getDatabasesPath(), 'lerua_zakup.db');

  Future<sqflite.Database> _open({
    bool recoverInterruptedReplacement = true,
  }) async {
    final path = await databaseFilePath;
    if (recoverInterruptedReplacement) {
      await _recoverInterruptedReplacement(path);
    }
    final db = await _factory.openDatabase(
      path,
      options: sqflite.OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: (db) async {
          // Wait briefly for maintenance or another connection to finish its
          // short write transaction instead of surfacing SQLITE_BUSY to UI.
          await db.execute('PRAGMA busy_timeout = 3000');
          await db.execute('PRAGMA foreign_keys = ON');
          await db.execute('PRAGMA journal_mode = WAL');
        },
        onCreate: (db, version) async {
          for (final sql in _schema) {
            await db.execute(sql);
          }
          await db.insert('schema_migrations', {
            'version': version,
            'applied_at': DateTime.now().millisecondsSinceEpoch,
          });
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            for (final column in [
              'component TEXT',
              'error_code TEXT',
              'recommended_action TEXT',
              'technical_details TEXT',
              'correlation_id TEXT',
              'operation_id TEXT',
              'task_id TEXT',
              'attempt_number INTEGER',
            ]) {
              await db.execute('ALTER TABLE warehouse_log ADD COLUMN $column');
            }
            await db.insert('schema_migrations', {
              'version': 2,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 3) {
            await db.execute(
              '''CREATE TABLE product_storage_assignments(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, storage_location_id INTEGER NOT NULL REFERENCES storage_locations(id) ON DELETE RESTRICT, assigned_at INTEGER NOT NULL, UNIQUE(product_id, warehouse_id))''',
            );
            await db.execute(
              'CREATE INDEX product_storage_assignments_product_idx ON product_storage_assignments(product_id)',
            );
            await db.insert('schema_migrations', {
              'version': 3,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 4) {
            await db.execute(
              '''CREATE TABLE product_warehouse_stock(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, warehouse_moysklad_id TEXT NOT NULL, warehouse_name TEXT NOT NULL, stock REAL NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, UNIQUE(product_id, warehouse_moysklad_id))''',
            );
            await db.execute(
              'CREATE INDEX product_warehouse_stock_product_idx ON product_warehouse_stock(product_id)',
            );
            await db.insert('schema_migrations', {
              'version': 4,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 5) {
            await db.execute(
              '''CREATE TABLE product_supplier_assignments(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL UNIQUE REFERENCES products(id) ON DELETE CASCADE, supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT, assigned_at INTEGER NOT NULL)''',
            );
            await db.execute(
              'CREATE INDEX product_supplier_assignments_supplier_idx ON product_supplier_assignments(supplier_id)',
            );
            await db.insert('schema_migrations', {
              'version': 5,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 6) {
            await db.execute(
              '''CREATE TABLE inventory_sessions(id INTEGER PRIMARY KEY AUTOINCREMENT, session_uid TEXT NOT NULL UNIQUE, organization_id INTEGER NOT NULL REFERENCES organizations(id) ON DELETE RESTRICT, organization_moysklad_id_snapshot TEXT NOT NULL, organization_name_snapshot TEXT NOT NULL, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, warehouse_moysklad_id_snapshot TEXT NOT NULL, warehouse_name_snapshot TEXT NOT NULL, selected_location_ids_json TEXT NOT NULL DEFAULT '[]', status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','syncing','sync_failed','completed')), moysklad_id TEXT, moysklad_href TEXT, sync_error TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, completed_at INTEGER)''',
            );
            await db.execute(
              '''CREATE TABLE inventory_lines(id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER NOT NULL REFERENCES inventory_sessions(id) ON DELETE CASCADE, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT, product_moysklad_id_snapshot TEXT NOT NULL, product_kind_snapshot TEXT NOT NULL, product_name_snapshot TEXT NOT NULL, uom_name_snapshot TEXT NOT NULL, expected_stock REAL, actual_quantity REAL, include_in_inventory INTEGER NOT NULL DEFAULT 1, sort_order INTEGER NOT NULL, counted_at INTEGER, UNIQUE(session_id,product_id))''',
            );
            await db.execute(
              'CREATE INDEX inventory_lines_session_order_idx ON inventory_lines(session_id,sort_order)',
            );
            await db.insert('schema_migrations', {
              'version': 6,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 7) {
            await db.execute(
              "ALTER TABLE inventory_sessions ADD COLUMN selected_location_names_json TEXT NOT NULL DEFAULT '[]'",
            );
            await db.insert('schema_migrations', {
              'version': 7,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 8) {
            for (final column in [
              'is_purchase INTEGER NOT NULL DEFAULT 0',
              'is_order INTEGER NOT NULL DEFAULT 0',
              'is_transfer INTEGER NOT NULL DEFAULT 0',
            ]) {
              await db.execute('ALTER TABLE products ADD COLUMN $column');
            }
            await db.insert('schema_migrations', {
              'version': 8,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 9) {
            final operationTables = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('business_operations','business_operation_lines')",
            );
            final tableNames = operationTables
                .map((row) => row['name'] as String)
                .toSet();
            if (tableNames.contains('business_operation_lines')) {
              for (final column in [
                'warehouse_id INTEGER REFERENCES warehouses(id) ON DELETE SET NULL',
                'warehouse_name_snapshot TEXT',
                'storage_location_id INTEGER REFERENCES storage_locations(id) ON DELETE SET NULL',
                'storage_location_name_snapshot TEXT',
                'supplier_id INTEGER REFERENCES suppliers(id) ON DELETE SET NULL',
                'supplier_name_snapshot TEXT',
              ]) {
                await db.execute(
                  'ALTER TABLE business_operation_lines ADD COLUMN $column',
                );
              }
            }
            if (tableNames.contains('business_operations')) {
              await db.execute(
                'ALTER TABLE business_operations ADD COLUMN calendar_date TEXT',
              );
            }
            await db.insert('schema_migrations', {
              'version': 9,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 10) {
            await db.execute(
              "ALTER TABLE suppliers ADD COLUMN preferred_contact_method TEXT NOT NULL DEFAULT 'share'",
            );
            await db.execute(
              '''CREATE TABLE business_operation_supplier_cards(id INTEGER PRIMARY KEY AUTOINCREMENT, operation_id INTEGER NOT NULL REFERENCES business_operations(id) ON DELETE CASCADE, supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT, calendar_date TEXT NOT NULL, request_status TEXT NOT NULL DEFAULT 'not_sent' CHECK(request_status IN ('not_sent','not_confirmed','confirmed')), UNIQUE(operation_id,supplier_id))''',
            );
            await db.execute(
              'CREATE INDEX business_operation_supplier_cards_date_idx ON business_operation_supplier_cards(calendar_date,supplier_id)',
            );
            await db.insert('schema_migrations', {
              'version': 10,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 11) {
            await db.execute(
              'ALTER TABLE suppliers ADD COLUMN phone_is_custom INTEGER NOT NULL DEFAULT 0',
            );
            await db.insert('schema_migrations', {
              'version': 11,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 12) {
            final lineTable = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name='business_operation_lines'",
            );
            if (lineTable.isNotEmpty) {
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN received_at INTEGER',
              );
            }
            await db.insert('schema_migrations', {
              'version': 12,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 14) {
            final existingTables = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('suppliers','business_operation_lines')",
            );
            final tableNames = existingTables
                .map((row) => row['name'] as String)
                .toSet();
            if (tableNames.contains('suppliers')) {
              await db.execute(
                'ALTER TABLE suppliers ADD COLUMN include_request_organization INTEGER NOT NULL DEFAULT 1',
              );
              await db.execute(
                'ALTER TABLE suppliers ADD COLUMN include_request_warehouse INTEGER NOT NULL DEFAULT 1',
              );
            }
            if (tableNames.contains('business_operation_lines')) {
              await db.execute(
                "ALTER TABLE business_operation_lines ADD COLUMN receipt_status TEXT NOT NULL DEFAULT 'not_accepted'",
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN receipt_moysklad_id TEXT',
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN receipt_task_uid TEXT',
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN receipt_quantity REAL',
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN receipt_amount REAL',
              );
            }
            await db.insert('schema_migrations', {
              'version': 14,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 13) {
            await db.execute(
              '''CREATE TABLE custom_units(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL COLLATE NOCASE UNIQUE, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
            );
            await db.execute(
              '''CREATE TABLE product_custom_units(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, custom_unit_id INTEGER NOT NULL REFERENCES custom_units(id) ON DELETE RESTRICT, base_quantity REAL NOT NULL CHECK(base_quantity > 0), is_favorite INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, UNIQUE(product_id,custom_unit_id))''',
            );
            await db.execute(
              'CREATE INDEX product_custom_units_product_idx ON product_custom_units(product_id,is_favorite)',
            );
            final lineTable = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name='business_operation_lines'",
            );
            if (lineTable.isNotEmpty) {
              for (final column in [
                'display_quantity REAL',
                'display_uom_name_snapshot TEXT',
                'custom_unit_id_snapshot INTEGER',
                'conversion_factor_snapshot REAL',
              ]) {
                await db.execute(
                  'ALTER TABLE business_operation_lines ADD COLUMN $column',
                );
              }
            }
            await db.insert('schema_migrations', {
              'version': 13,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 15) {
            await db.execute(
              'ALTER TABLE products ADD COLUMN purchase_price REAL',
            );
            await db.insert('schema_migrations', {
              'version': 15,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 16) {
            await db.execute(
              '''CREATE TABLE product_transfer_source_preferences(product_id INTEGER PRIMARY KEY REFERENCES products(id) ON DELETE CASCADE, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, updated_at INTEGER NOT NULL)''',
            );
            await db.insert('schema_migrations', {
              'version': 16,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 17) {
            final lineTable = await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name='business_operation_lines'",
            );
            if (lineTable.isNotEmpty) {
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN custom_uom_name_snapshot TEXT',
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN use_base_unit_snapshot INTEGER NOT NULL DEFAULT 0',
              );
              await db.execute(
                'ALTER TABLE business_operation_lines ADD COLUMN receipt_use_base_unit INTEGER NOT NULL DEFAULT 0',
              );
            }
            await db.insert('schema_migrations', {
              'version': 17,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 18) {
            await db.execute(
              'CREATE INDEX business_operations_calendar_idx ON business_operations(business_status,calendar_date,operation_type)',
            );
            await db.execute(
              'CREATE INDEX business_operation_lines_calendar_idx ON business_operation_lines(operation_id,supplier_id,quantity)',
            );
            await db.execute(
              'CREATE INDEX business_operation_supplier_cards_supplier_date_idx ON business_operation_supplier_cards(supplier_id,calendar_date)',
            );
            await db.execute(
              'CREATE INDEX sync_runs_reference_status_finished_idx ON sync_runs(reference_type,status,finished_at DESC)',
            );
            await db.insert('schema_migrations', {
              'version': 18,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
          if (oldVersion < 19) {
            await db.execute(
              '''CREATE TABLE supplier_invoice_steps(batch_uid TEXT NOT NULL,step_index INTEGER NOT NULL CHECK(step_index>=0),step_uid TEXT NOT NULL UNIQUE,kind TEXT NOT NULL CHECK(kind IN ('supply','move')),destination TEXT NOT NULL,external_code TEXT NOT NULL UNIQUE,request_json TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN ('planned','pending','running','succeeded','failed','uncertain','cancelled','abandoned')),remote_id TEXT,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,PRIMARY KEY(batch_uid,step_index))''',
            );
            await db.insert('schema_migrations', {
              'version': 19,
              'applied_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
        },
      ),
    );
    if (databasePath == null) await _importLegacyLog(db);
    return db;
  }

  Future<void> _importLegacyLog(sqflite.Database target) async {
    const marker = 'legacy_warehouse_log_imported';
    if ((await target.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [marker],
    )).isNotEmpty) {
      return;
    }
    final oldPath = p.join(
      await _factory.getDatabasesPath(),
      'warehouse_log.db',
    );
    if (await _factory.databaseExists(oldPath)) {
      final old = await _factory.openDatabase(oldPath);
      try {
        final exists = await old.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='warehouse_log'",
        );
        if (exists.isNotEmpty) {
          final rows = await old.query('warehouse_log');
          await runTransaction(target, (txn) async {
            for (final row in rows) {
              await txn.insert('warehouse_log', {
                'timestamp': row['timestamp'],
                'level': row['level'],
                'event_type': row['event_type'],
                'description': row['description'],
                'http_status_code': row['http_status_code'],
                'api_error_code': row['api_error_code'],
              });
            }
          });
        }
      } finally {
        await old.close();
      }
    }
    await target.insert('app_settings', {
      'key': marker,
      'value': '1',
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// Atomically swaps the live database for a prepared compact snapshot.
  /// The original file is retained until the replacement successfully opens.
  /// Recovers a database replacement interrupted by process death.
  /// A marker is written before the original file is moved and removed only
  /// after the replacement has opened successfully.
  Future<void> _recoverInterruptedReplacement(String currentPath) async {
    final marker = File('$currentPath.replacement_in_progress');
    if (!await marker.exists()) {
      // Older app versions did not write a marker. If a process died after
      // renaming the original away, the missing live file is still recoverable
      // from the newest pre-compaction copy.
      if (await File(currentPath).exists()) return;
      final directory = Directory(p.dirname(currentPath));
      final prefix = '${p.basename(currentPath)}.before_compaction_';
      final candidates = await directory
          .list()
          .where(
            (entity) =>
                entity is File && p.basename(entity.path).startsWith(prefix),
          )
          .cast<File>()
          .toList();
      candidates.sort((a, b) => a.path.compareTo(b.path));
      if (candidates.isEmpty) return;
      await candidates.last.rename(currentPath);
      return;
    }

    final backupName = (await marker.readAsString()).trim();
    final directory = p.dirname(currentPath);
    final expectedPrefix = '${p.basename(currentPath)}.before_compaction_';
    final restoreBackupName = '${p.basename(currentPath)}.pre_restore';
    if (p.basename(backupName) != backupName ||
        (backupName != restoreBackupName &&
            !backupName.startsWith(expectedPrefix))) {
      throw StateError('Некорректный маркер восстановления базы данных');
    }

    final backupPath = p.join(directory, backupName);
    final backup = File(backupPath);
    if (!await backup.exists()) {
      // The process may have stopped immediately after publishing the marker
      // but before moving the original file. In that case the live database
      // is still untouched and must remain usable.
      if (await File(currentPath).exists()) {
        await marker.delete();
        return;
      }
      throw StateError(
        'Обнаружено незавершённое восстановление базы данных, '
        'но исходная копия не найдена: $backupName',
      );
    }

    await _deleteDatabaseSidecars(currentPath);
    final current = File(currentPath);
    if (await current.exists()) await current.delete();
    await backup.rename(currentPath);
    await _deleteDatabaseSidecars(backupPath);
    await marker.delete();
  }

  Future<void> replaceWithSnapshot(String snapshotPath) async {
    if (_replacementGate != null)
      throw StateError('Восстановление уже выполняется');
    final gate = Completer<void>();
    _replacementGate = gate;
    try {
      await _transactionTail;
      await _replaceWithSnapshot(snapshotPath);
    } finally {
      _replacementGate = null;
      gate.complete();
    }
  }

  Future<void> _replaceWithSnapshot(String snapshotPath) async {
    final currentPath = await databaseFilePath;
    final snapshot = File(snapshotPath);
    if (!await snapshot.exists()) {
      throw StateError('Файл компактной базы данных не найден');
    }
    final original = File(currentPath);
    if (!await original.exists()) {
      throw StateError('Исходная база данных не найдена');
    }
    final backupPath =
        '$currentPath.before_compaction_${DateTime.now().microsecondsSinceEpoch}';
    final backup = File(backupPath);
    final marker = File('$currentPath.replacement_in_progress');
    final current = _pending;
    if (current != null) {
      final db = await current;
      final checkpoint = await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      final busy = checkpoint.isEmpty
          ? 0
          : (checkpoint.first.values.first as num?)?.toInt() ?? 0;
      if (busy != 0) {
        throw StateError('База данных занята и не может быть оптимизирована');
      }
      await db.close();
    }
    _pending = null;
    await _deleteDatabaseSidecars(currentPath);
    final markerTemp = File('${marker.path}.tmp');
    await markerTemp.writeAsString(p.basename(backupPath), flush: true);
    await markerTemp.rename(marker.path);
    var originalMoved = false;
    sqflite.Database? replacementDatabase;
    try {
      await original.rename(backupPath);
      originalMoved = true;
      await snapshot.rename(currentPath);
      _pending = _openTrackedReplacement();
      replacementDatabase = await _pending;
      // This is the commit point. Failure to clean an old recovery file
      // afterwards is not a failed restore and must not roll back live data.
      await marker.delete();
    } catch (_) {
      if (originalMoved) {
        await replacementDatabase?.close();
        _pending = null;
        await _deleteDatabaseSidecars(currentPath);
        if (await original.exists()) await original.delete();
        // If recovery itself fails, leave marker and backup in place for
        // next startup. Never discard the only copy of the original.
        await backup.rename(currentPath);
      }
      if (await marker.exists()) await marker.delete();
      rethrow;
    }
    try {
      await _deleteDatabaseSidecars(backupPath);
      if (await backup.exists()) await backup.delete();
    } catch (error) {
      unawaited(EmergencyDiagnosticSink.record('Restore.cleanup', error));
    }
  }

  Future<sqflite.Database> _openTrackedReplacement() async {
    _publishActivity('Восстановление базы данных');
    try {
      return await _open(recoverInterruptedReplacement: false);
    } finally {
      _publishActivity(null);
    }
  }

  Future<void> _deleteDatabaseSidecars(String path) async {
    for (final suffix in ['-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> close() async {
    final value = _pending;
    _pending = null;
    if (value != null) await (await value).close();
  }

  static const _schema = <String>[
    'CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)',
    'CREATE TABLE app_settings(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL)',
    '''CREATE TABLE sync_runs(id INTEGER PRIMARY KEY AUTOINCREMENT, reference_type TEXT NOT NULL, started_at INTEGER NOT NULL, finished_at INTEGER, status TEXT NOT NULL, is_complete INTEGER NOT NULL DEFAULT 0, safe_error_code TEXT, safe_error_message TEXT)''',
    '''CREATE TABLE products(id INTEGER PRIMARY KEY AUTOINCREMENT, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('product','service')), stock REAL NOT NULL DEFAULT 0, uom_name TEXT NOT NULL DEFAULT 'Не указано', relevance_status TEXT NOT NULL DEFAULT 'unassigned' CHECK(relevance_status IN ('unassigned','relevant','irrelevant')), is_archived INTEGER NOT NULL DEFAULT 0, is_present INTEGER NOT NULL DEFAULT 1, last_synced_at INTEGER, raw_sync_json TEXT, is_purchase INTEGER NOT NULL DEFAULT 0, is_order INTEGER NOT NULL DEFAULT 0, is_transfer INTEGER NOT NULL DEFAULT 0, purchase_price REAL)''',
    'CREATE INDEX products_status_name_idx ON products(relevance_status, name COLLATE NOCASE)',
    '''CREATE TABLE warehouses(id INTEGER PRIMARY KEY AUTOINCREMENT, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, is_archived INTEGER NOT NULL DEFAULT 0, is_present INTEGER NOT NULL DEFAULT 1, last_synced_at INTEGER, raw_sync_json TEXT)''',
    '''CREATE TABLE storage_locations(id INTEGER PRIMARY KEY AUTOINCREMENT, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, name TEXT NOT NULL, sort_order INTEGER NOT NULL DEFAULT 0, is_active INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, UNIQUE(warehouse_id,name))''',
    'CREATE INDEX storage_locations_order_idx ON storage_locations(warehouse_id,sort_order)',
    '''CREATE TABLE product_storage_assignments(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, storage_location_id INTEGER NOT NULL REFERENCES storage_locations(id) ON DELETE RESTRICT, assigned_at INTEGER NOT NULL, UNIQUE(product_id, warehouse_id))''',
    'CREATE INDEX product_storage_assignments_product_idx ON product_storage_assignments(product_id)',
    '''CREATE TABLE product_warehouse_stock(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, warehouse_moysklad_id TEXT NOT NULL, warehouse_name TEXT NOT NULL, stock REAL NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, UNIQUE(product_id, warehouse_moysklad_id))''',
    'CREATE INDEX product_warehouse_stock_product_idx ON product_warehouse_stock(product_id)',
    '''CREATE TABLE organizations(id INTEGER PRIMARY KEY AUTOINCREMENT, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, is_archived INTEGER NOT NULL DEFAULT 0, is_present INTEGER NOT NULL DEFAULT 1, last_synced_at INTEGER, raw_sync_json TEXT)''',
    '''CREATE TABLE payment_methods(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL COLLATE NOCASE UNIQUE, organization_id INTEGER UNIQUE REFERENCES organizations(id) ON DELETE RESTRICT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE suppliers(id INTEGER PRIMARY KEY AUTOINCREMENT, moysklad_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL, phone TEXT, phone_is_custom INTEGER NOT NULL DEFAULT 0, preferred_contact_method TEXT NOT NULL DEFAULT 'share' CHECK(preferred_contact_method IN ('telegram','sms','share')), include_request_organization INTEGER NOT NULL DEFAULT 1, include_request_warehouse INTEGER NOT NULL DEFAULT 1, relevance_status TEXT NOT NULL DEFAULT 'other' CHECK(relevance_status IN ('current','other')), payment_method_id INTEGER REFERENCES payment_methods(id) ON DELETE RESTRICT, last_synced_at INTEGER, raw_sync_json TEXT)''',
    '''CREATE TABLE product_supplier_assignments(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL UNIQUE REFERENCES products(id) ON DELETE CASCADE, supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT, assigned_at INTEGER NOT NULL)''',
    'CREATE INDEX product_supplier_assignments_supplier_idx ON product_supplier_assignments(supplier_id)',
    'CREATE INDEX suppliers_name_idx ON suppliers(name COLLATE NOCASE)',
    '''CREATE TABLE inventory_sessions(id INTEGER PRIMARY KEY AUTOINCREMENT, session_uid TEXT NOT NULL UNIQUE, organization_id INTEGER NOT NULL REFERENCES organizations(id) ON DELETE RESTRICT, organization_moysklad_id_snapshot TEXT NOT NULL, organization_name_snapshot TEXT NOT NULL, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, warehouse_moysklad_id_snapshot TEXT NOT NULL, warehouse_name_snapshot TEXT NOT NULL, selected_location_ids_json TEXT NOT NULL DEFAULT '[]', selected_location_names_json TEXT NOT NULL DEFAULT '[]', status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','syncing','sync_failed','completed')), moysklad_id TEXT, moysklad_href TEXT, sync_error TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, completed_at INTEGER)''',
    '''CREATE TABLE inventory_lines(id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER NOT NULL REFERENCES inventory_sessions(id) ON DELETE CASCADE, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT, product_moysklad_id_snapshot TEXT NOT NULL, product_kind_snapshot TEXT NOT NULL, product_name_snapshot TEXT NOT NULL, uom_name_snapshot TEXT NOT NULL, expected_stock REAL, actual_quantity REAL, include_in_inventory INTEGER NOT NULL DEFAULT 1, sort_order INTEGER NOT NULL, counted_at INTEGER, UNIQUE(session_id,product_id))''',
    'CREATE INDEX inventory_lines_session_order_idx ON inventory_lines(session_id,sort_order)',
    '''CREATE TABLE business_operations(id INTEGER PRIMARY KEY AUTOINCREMENT, operation_uid TEXT NOT NULL UNIQUE, operation_type TEXT NOT NULL, business_status TEXT NOT NULL, supplier_id INTEGER REFERENCES suppliers(id) ON DELETE RESTRICT, organization_moysklad_id_snapshot TEXT, organization_name_snapshot TEXT, payment_method_id_snapshot INTEGER, payment_method_name_snapshot TEXT, payload_json TEXT NOT NULL DEFAULT '{}', calendar_date TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE business_operation_lines(id INTEGER PRIMARY KEY AUTOINCREMENT, operation_id INTEGER NOT NULL REFERENCES business_operations(id) ON DELETE CASCADE, product_id INTEGER REFERENCES products(id) ON DELETE RESTRICT, product_moysklad_id_snapshot TEXT NOT NULL, product_name_snapshot TEXT NOT NULL, quantity REAL NOT NULL, uom_name_snapshot TEXT NOT NULL, warehouse_id INTEGER REFERENCES warehouses(id) ON DELETE SET NULL, warehouse_name_snapshot TEXT, storage_location_id INTEGER REFERENCES storage_locations(id) ON DELETE SET NULL, storage_location_name_snapshot TEXT, supplier_id INTEGER REFERENCES suppliers(id) ON DELETE SET NULL, supplier_name_snapshot TEXT, received_at INTEGER, receipt_status TEXT NOT NULL DEFAULT 'not_accepted', receipt_moysklad_id TEXT, receipt_task_uid TEXT, receipt_quantity REAL, receipt_amount REAL, receipt_use_base_unit INTEGER NOT NULL DEFAULT 0, display_quantity REAL, display_uom_name_snapshot TEXT, custom_unit_id_snapshot INTEGER, conversion_factor_snapshot REAL, custom_uom_name_snapshot TEXT, use_base_unit_snapshot INTEGER NOT NULL DEFAULT 0)''',
    '''CREATE TABLE custom_units(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL COLLATE NOCASE UNIQUE, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE product_custom_units(id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, custom_unit_id INTEGER NOT NULL REFERENCES custom_units(id) ON DELETE RESTRICT, base_quantity REAL NOT NULL CHECK(base_quantity > 0), is_favorite INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, UNIQUE(product_id,custom_unit_id))''',
    'CREATE INDEX product_custom_units_product_idx ON product_custom_units(product_id,is_favorite)',
    '''CREATE TABLE product_transfer_source_preferences(product_id INTEGER PRIMARY KEY REFERENCES products(id) ON DELETE CASCADE, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE RESTRICT, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE business_operation_supplier_cards(id INTEGER PRIMARY KEY AUTOINCREMENT, operation_id INTEGER NOT NULL REFERENCES business_operations(id) ON DELETE CASCADE, supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE RESTRICT, calendar_date TEXT NOT NULL, request_status TEXT NOT NULL DEFAULT 'not_sent' CHECK(request_status IN ('not_sent','not_confirmed','confirmed')), UNIQUE(operation_id,supplier_id))''',
    'CREATE INDEX business_operation_supplier_cards_date_idx ON business_operation_supplier_cards(calendar_date,supplier_id)',
    'CREATE INDEX business_operations_calendar_idx ON business_operations(business_status,calendar_date,operation_type)',
    'CREATE INDEX business_operation_lines_calendar_idx ON business_operation_lines(operation_id,supplier_id,quantity)',
    'CREATE INDEX business_operation_supplier_cards_supplier_date_idx ON business_operation_supplier_cards(supplier_id,calendar_date)',
    'CREATE INDEX sync_runs_reference_status_finished_idx ON sync_runs(reference_type,status,finished_at DESC)',
    '''CREATE TABLE warehouse_journal_entries(id INTEGER PRIMARY KEY AUTOINCREMENT, entry_uid TEXT NOT NULL UNIQUE, entry_type TEXT NOT NULL, operation_id INTEGER REFERENCES business_operations(id) ON DELETE RESTRICT, state TEXT NOT NULL, summary TEXT NOT NULL, snapshot_json TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE warehouse_journal_events(id INTEGER PRIMARY KEY AUTOINCREMENT, journal_entry_id INTEGER NOT NULL REFERENCES warehouse_journal_entries(id) ON DELETE CASCADE, event_type TEXT NOT NULL, from_state TEXT, to_state TEXT, level TEXT NOT NULL DEFAULT 'info', message TEXT NOT NULL, details_json TEXT, created_at INTEGER NOT NULL)''',
    '''CREATE TABLE api_tasks(id INTEGER PRIMARY KEY AUTOINCREMENT, task_uid TEXT NOT NULL UNIQUE, task_type TEXT NOT NULL, logical_queue TEXT NOT NULL, status TEXT NOT NULL, fifo_sequence INTEGER NOT NULL, request_json TEXT, response_json TEXT, attempts_count INTEGER NOT NULL DEFAULT 0, next_attempt_at INTEGER, started_at INTEGER, finished_at INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    'CREATE INDEX api_tasks_dispatch_idx ON api_tasks(status,fifo_sequence)',
    '''CREATE TABLE supplier_invoice_steps(batch_uid TEXT NOT NULL,step_index INTEGER NOT NULL CHECK(step_index>=0),step_uid TEXT NOT NULL UNIQUE,kind TEXT NOT NULL CHECK(kind IN ('supply','move')),destination TEXT NOT NULL,external_code TEXT NOT NULL UNIQUE,request_json TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN ('planned','pending','running','succeeded','failed','uncertain','cancelled','abandoned')),remote_id TEXT,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,PRIMARY KEY(batch_uid,step_index))''',
    '''CREATE TABLE api_task_attempts(id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL REFERENCES api_tasks(id) ON DELETE CASCADE, attempt_number INTEGER NOT NULL, started_at INTEGER NOT NULL, finished_at INTEGER, http_status_code INTEGER, outcome TEXT NOT NULL, safe_error_code TEXT, safe_error_message TEXT, response_excerpt TEXT, UNIQUE(task_id,attempt_number))''',
    '''CREATE TABLE api_task_events(id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL REFERENCES api_tasks(id) ON DELETE CASCADE, event_type TEXT NOT NULL, from_state TEXT, to_state TEXT, message TEXT NOT NULL, created_at INTEGER NOT NULL)''',
    '''CREATE TABLE api_queue_state(logical_queue TEXT PRIMARY KEY, is_paused INTEGER NOT NULL DEFAULT 0, pause_reason TEXT, requires_resume_confirmation INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE journal_api_task_links(journal_entry_id INTEGER NOT NULL REFERENCES warehouse_journal_entries(id) ON DELETE CASCADE, task_id INTEGER NOT NULL REFERENCES api_tasks(id) ON DELETE CASCADE, relation_type TEXT NOT NULL DEFAULT 'related', PRIMARY KEY(journal_entry_id,task_id))''',
    '''CREATE TABLE warehouse_log(id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp INTEGER NOT NULL, level TEXT NOT NULL, event_type TEXT NOT NULL, description TEXT NOT NULL, http_status_code INTEGER, api_error_code TEXT, component TEXT, error_code TEXT, recommended_action TEXT, technical_details TEXT, correlation_id TEXT, operation_id TEXT, task_id TEXT, attempt_number INTEGER)''',
    'CREATE INDEX warehouse_log_timestamp_idx ON warehouse_log(timestamp DESC,id DESC)',
  ];
}
