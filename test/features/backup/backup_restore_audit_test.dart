import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/backup/data/backup_service.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('lerua_zakup/platform');
  late Directory directory;
  late AppDatabase database;
  late BackupService service;
  late Map<String, Uint8List> copies;
  String? selectedUri;
  Completer<void>? pickerWait;
  Future<void> Function(String)? mutateRead;
  bool writeFailure = false;
  bool freshModifiedUnknown = false;
  String? freshUri;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lerua-backup-audit-');
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: directory.path + '/live.db',
    );
    service = BackupService(database: database);
    copies = {};
    selectedUri = null;
    pickerWait = null;
    mutateRead = null;
    writeFailure = false;
    freshModifiedUnknown = false;
    freshUri = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map?;
          switch (call.method) {
            case 'writeBackupFileFromPath':
              if (writeFailure)
                throw PlatformException(
                  code: 'backup_write_failed',
                  message: 'ENOSPC',
                );
              final uri = 'app-backup:///' + (args!['fileName'] as String);
              copies[uri] = await File(args['sourcePath'] as String)
                  .readAsBytes();
              freshUri = uri;
              return uri;
            case 'verifyBackupFile':
              expect(args!['expectedSchemaVersion'], AppDatabase.schemaVersion);
              return copies[args['uri']]?.length;
            case 'readBackupFileToPath':
              final bytes = copies[args!['uri']]!;
              await File(args['destinationPath'] as String)
                  .writeAsBytes(bytes, flush: true);
              if (mutateRead != null)
                await mutateRead!(args['destinationPath'] as String);
              return bytes.length;
            case 'chooseBackupFile':
              if (pickerWait != null) await pickerWait!.future;
              return selectedUri;
            case 'listBackupFiles':
              return copies.keys
                  .map(
                    (uri) => {
                      'name': Uri.parse(uri).pathSegments.last,
                      'uri': uri,
                      'modified': freshModifiedUnknown && uri == freshUri
                          ? 0
                          : 123,
                    },
                  )
                  .toList();
            case 'deleteBackupFile':
              return copies.remove(args!['uri']) != null;
            default:
              return null;
          }
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await database.close();
    await directory.delete(recursive: true);
  });
  Future<void> seed(Database db) async {
    await db.insert('products', {
      'id': 42,
      'moysklad_id': 'product',
      'name': 'Product',
      'kind': 'product',
      'stock': 3.5,
    });
    await db.insert('warehouses', {
      'id': 7,
      'moysklad_id': 'wh',
      'name': 'Warehouse',
    });
    await db.insert('storage_locations', {
      'id': 8,
      'warehouse_id': 7,
      'name': 'Location',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('product_storage_assignments', {
      'product_id': 42,
      'warehouse_id': 7,
      'storage_location_id': 8,
      'assigned_at': 1,
    });
    await db.insert('organizations', {
      'id': 9,
      'moysklad_id': 'org',
      'name': 'Org',
    });
    await db.insert('payment_methods', {
      'id': 10,
      'name': 'Payment',
      'organization_id': 9,
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('suppliers', {
      'id': 11,
      'moysklad_id': 'supplier',
      'name': 'Supplier',
      'phone_is_custom': 1,
      'preferred_contact_method': 'telegram',
      'payment_method_id': 10,
      'include_request_organization': 0,
    });
    await db.insert('product_supplier_assignments', {
      'product_id': 42,
      'supplier_id': 11,
      'assigned_at': 1,
    });
    await db.insert('custom_units', {
      'id': 12,
      'name': 'Box',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('product_custom_units', {
      'product_id': 42,
      'custom_unit_id': 12,
      'base_quantity': 5.5,
      'is_favorite': 1,
      'updated_at': 2,
    });
    await db.insert('business_operations', {
      'id': 13,
      'operation_uid': 'op-uid',
      'operation_type': 'purchase',
      'business_status': 'completed',
      'supplier_id': 11,
      'calendar_date': '2026-12-26',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('business_operation_supplier_cards', {
      'operation_id': 13,
      'supplier_id': 11,
      'calendar_date': '2026-12-26',
      'request_status': 'confirmed',
    });
    for (final (id, status, taskUid, documentId, received) in [
      (14, 'accepted', 'completed-task', 'ms-id', 3),
      (15, 'uncertain', 'pending-task', null, null),
      (16, 'not_accepted', null, null, null),
    ]) {
      await db.insert('business_operation_lines', {
        'id': id,
        'operation_id': 13,
        'supplier_id': 11,
        'product_id': 42,
        'product_moysklad_id_snapshot': 'product',
        'product_name_snapshot': 'Product',
        'quantity': 7.5,
        'uom_name_snapshot': 'kg',
        'warehouse_id': 7,
        'storage_location_id': 8,
        'receipt_status': status,
        'receipt_task_uid': taskUid,
        'receipt_moysklad_id': documentId,
        'received_at': received,
        'receipt_quantity': 7.5,
        'receipt_amount': 15.25,
        'receipt_use_base_unit': 1,
      });
    }
    await db.insert('inventory_sessions', {
      'id': 17,
      'session_uid': 'inventory-uid',
      'organization_id': 9,
      'organization_moysklad_id_snapshot': 'org',
      'organization_name_snapshot': 'Org',
      'warehouse_id': 7,
      'warehouse_moysklad_id_snapshot': 'wh',
      'warehouse_name_snapshot': 'Warehouse',
      'selected_location_ids_json': '[8]',
      'selected_location_names_json': '["Location"]',
      'status': 'draft',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('inventory_lines', {
      'session_id': 17,
      'product_id': 42,
      'product_moysklad_id_snapshot': 'product',
      'product_kind_snapshot': 'product',
      'product_name_snapshot': 'Product',
      'uom_name_snapshot': 'kg',
      'expected_stock': 3.5,
      'actual_quantity': 2.25,
      'sort_order': 1,
    });
    await db.insert('product_warehouse_stock', {
      'product_id': 42,
      'warehouse_moysklad_id': 'wh',
      'warehouse_name': 'Warehouse',
      'stock': 3.5,
      'updated_at': 2,
    });
    await db.insert('product_transfer_source_preferences', {
      'product_id': 42,
      'warehouse_id': 7,
      'updated_at': 2,
    });
    await db.insert('warehouse_journal_entries', {
      'id': 18,
      'entry_uid': 'journal-uid',
      'entry_type': 'purchase',
      'operation_id': 13,
      'state': 'completed',
      'summary': 'Synthetic journal',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('warehouse_journal_events', {
      'journal_entry_id': 18,
      'event_type': 'created',
      'message': 'Synthetic',
      'created_at': 1,
    });
    await db.insert('sync_runs', {
      'reference_type': 'products',
      'started_at': 1,
      'finished_at': 2,
      'status': 'completed',
      'is_complete': 1,
    });
    await db.insert('api_tasks', {
      'task_uid': 'pending-task',
      'task_type': 'supplyReceipt',
      'logical_queue': 'documents:supply',
      'status': 'pending',
      'fifo_sequence': 1,
      'request_json': '{"method":"POST","path":"synthetic"}',
      'created_at': 1,
      'updated_at': 2,
    });
    await db.insert('app_settings', {
      'key': 'synthetic_setting',
      'value': 'dark',
      'updated_at': 1,
    });
    await db.insert('app_settings', {
      'key': 'backup_folder_uri',
      'value': 'content://old-device/folder',
      'updated_at': 1,
    });
  }

  test('migrated column order permits backup and roundtrip retains business links and receipt safety', () async {
    final db = await database.database;
    await db.execute('ALTER TABLE suppliers DROP COLUMN phone_is_custom');
    await db.execute(
      'ALTER TABLE suppliers ADD COLUMN phone_is_custom INTEGER NOT NULL DEFAULT 0',
    );
    await seed(db);
    await db.insert('products', {
      'id': 100,
      'moysklad_id': 'deleted',
      'name': 'Deleted',
      'kind': 'product',
    });
    await db.delete('products', where: 'id=100');
    final name = await service.createBackup();
    expect(name, endsWith('.db'));
    selectedUri = copies.keys.single;
    SharedPreferences.setMockInitialValues({
      'theme_mode': 'dark',
      'seed_color': 12345,
      'employee_number': '123',
      'default_sms_subscription_id': 99,
      'default_sms_slot_index': 1,
      'default_sms_label': 'SIM 2',
    });
    await db.update('products', {'name': 'Changed'});
    await db.update(
      'app_settings',
      {'value': 'content://new-device/folder'},
      where: 'key=?',
      whereArgs: ['backup_folder_uri'],
    );
    await service.restoreSelectedBackup();
    final restored = await database.database;
    expect((await restored.query('products')).single['name'], 'Product');
    expect(
      (await restored.query('product_storage_assignments'))
          .single['storage_location_id'],
      8,
    );
    expect(
      (await restored.query('product_supplier_assignments'))
          .single['supplier_id'],
      11,
    );
    expect(
      (await restored.query('product_custom_units')).single['base_quantity'],
      5.5,
    );
    expect((await restored.query('suppliers')).single['phone_is_custom'], 1);
    expect(
      (await restored.query('business_operation_supplier_cards'))
          .single['request_status'],
      'confirmed',
    );
    expect(
      (await restored.query(
        'app_settings',
        where: 'key=?',
        whereArgs: ['synthetic_setting'],
      )).single['value'],
      'dark',
    );
    expect(await service.folderUri(), 'content://new-device/folder');
    expect(
      (await restored.query('inventory_sessions')).single['session_uid'],
      'inventory-uid',
    );
    expect(
      (await restored.query('inventory_lines')).single['actual_quantity'],
      2.25,
    );
    expect(
      (await restored.query('product_warehouse_stock')).single['stock'],
      3.5,
    );
    expect(
      (await restored.query('product_transfer_source_preferences'))
          .single['warehouse_id'],
      7,
    );
    expect(
      (await restored.query('warehouse_journal_entries')).single['entry_uid'],
      'journal-uid',
    );
    expect(
      (await restored.query('warehouse_journal_events'))
          .single['journal_entry_id'],
      18,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme_mode'), 'dark');
    expect(prefs.getInt('seed_color'), 12345);
    expect(prefs.getString('employee_number'), '123');
    expect(prefs.getInt('default_sms_subscription_id'), 99);
    expect(prefs.getInt('default_sms_slot_index'), 1);
    expect(prefs.getString('default_sms_label'), 'SIM 2');
    expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect(await restored.query('api_tasks'), isEmpty);
    final nextProduct = await restored.insert('products', {
      'moysklad_id': 'new-product',
      'name': 'New',
      'kind': 'product',
    });
    expect(nextProduct, greaterThan(100));
    await ApiTaskRepository(database: database).recoverAfterProcessRestart();
    final lines = await restored.query(
      'business_operation_lines',
      orderBy: 'id',
    );
    expect(lines[0]['receipt_moysklad_id'], 'ms-id');
    expect(lines[0]['receipt_status'], 'accepted');
    expect(lines[1]['receipt_status'], 'uncertain');
    expect(lines[1]['receipt_task_uid'], 'pending-task');
    expect(lines[1]['receipt_quantity'], 7.5);
    expect(lines[1]['receipt_amount'], 15.25);
    expect(lines[2]['receipt_status'], 'not_accepted');
    expect((await restored.query('api_tasks')).single['status'], 'uncertain');
    expect((await restored.query('api_tasks')).single['request_json'], '{}');
  });

  test(
    'v17 backup upgrades on staging and cannot replay embedded API tasks',
    () async {
      final db = await database.database;
      await seed(db);
      await service.createBackup();
      final uri = copies.keys.single;
      final path = directory.path + '/v17.db';
      await File(path).writeAsBytes(copies[uri]!);
      final old = await databaseFactoryFfi.openDatabase(path);
      for (final index in [
        'business_operations_calendar_idx',
        'business_operation_lines_calendar_idx',
        'business_operation_supplier_cards_supplier_date_idx',
        'sync_runs_reference_status_finished_idx',
      ]) {
        await old.execute('DROP INDEX ' + index);
      }
      await old.execute('DROP TABLE supplier_invoice_steps');
      await old.execute('DELETE FROM schema_migrations');
      await old.insert('schema_migrations', {'version': 17, 'applied_at': 1});
      await old.execute('PRAGMA user_version=17');
      await old.insert('api_tasks', {
        'task_uid': 'unsafe-old-task',
        'task_type': 'supplyReceipt',
        'logical_queue': 'documents:supply',
        'status': 'pending',
        'fifo_sequence': 1,
        'request_json': '{"method":"POST"}',
        'created_at': 1,
        'updated_at': 2,
      });
      await old.close();
      copies[uri] = await File(path).readAsBytes();
      selectedUri = uri;
      await service.restoreSelectedBackup();
      final restored = await database.database;
      expect(
        (await restored.rawQuery('PRAGMA user_version')).single.values.single,
        AppDatabase.schemaVersion,
      );
      expect(
        (await restored.query(
          'schema_migrations',
          orderBy: 'version',
        )).map((row) => row['version']),
        [17, AppDatabase.schemaVersion],
      );
      expect(await restored.query('api_tasks'), isEmpty);
      expect(
        (await restored.query('business_operations')).single['operation_uid'],
        'op-uid',
      );
      expect(
        (await restored.query(
          'business_operation_lines',
          where: 'id=14',
        )).single['receipt_moysklad_id'],
        'ms-id',
      );
      expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test(
    'v18 backup restores to schema 19 with empty physical invoice journal',
    () async {
      final db = await database.database;
      await seed(db);
      await service.createBackup();
      final uri = copies.keys.single;
      final path = directory.path + '/v18.db';
      await File(path).writeAsBytes(copies[uri]!);
      final old = await databaseFactoryFfi.openDatabase(path);
      await old.execute('DROP TABLE supplier_invoice_steps');
      await old.execute('DELETE FROM schema_migrations');
      await old.insert('schema_migrations', {'version': 18, 'applied_at': 1});
      await old.execute('PRAGMA user_version=18');
      await old.close();
      copies[uri] = await File(path).readAsBytes();
      selectedUri = uri;
      await service.restoreSelectedBackup();
      final restored = await database.database;
      expect(
        (await restored.rawQuery('PRAGMA user_version')).single.values.single,
        19,
      );
      expect(await restored.query('supplier_invoice_steps'), isEmpty);
      expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );
  test(
    'older snapshot cannot erase a known physical invoice document',
    () async {
      final db = await database.database;
      await seed(db);
      await service.createBackup();
      selectedUri = copies.keys.single;
      await db.insert('supplier_invoice_steps', {
        'batch_uid': 'physical-invoice-known',
        'step_index': 0,
        'step_uid': 'physical-invoice-known',
        'kind': 'supply',
        'destination': 'A',
        'external_code': 'LZ-SUP-known',
        'request_json': '{}',
        'state': 'succeeded',
        'remote_id': 'remote-id',
        'created_at': 1,
        'updated_at': 2,
      });
      await expectLater(service.restoreSelectedBackup(), throwsStateError);
      expect(
        (await (await database.database).query('supplier_invoice_steps'))
            .single['remote_id'],
        'remote-id',
      );
    },
  );
  test('filtered backup preserves invoice journal but never executes outstanding planned steps', () async {
    final db = await database.database;
    await seed(db);
    final batch = 'physical-invoice-restore';
    for (var i = 0; i < 3; i++) {
      await db.insert('supplier_invoice_steps', {
        'batch_uid': batch,
        'step_index': i,
        'step_uid': i == 0 ? batch : '$batch-$i',
        'kind': i == 0 ? 'supply' : 'move',
        'destination': 'A$i',
        'external_code': 'LZ-$i',
        'request_json': '{}',
        'state': i == 0
            ? 'succeeded'
            : i == 1
            ? 'pending'
            : 'planned',
        'remote_id': i == 0 ? 'receipt-id' : null,
        'created_at': 1,
        'updated_at': 2,
      });
    }
    await service.createBackup();
    selectedUri = copies.keys.single;
    await service.restoreSelectedBackup();
    final restored = await database.database;
    expect(await restored.query('api_tasks'), isEmpty);
    expect((await restored.query('supplier_invoice_steps')).length, 3);
    final queue = ApiTaskRepository(database: database);
    await queue.recoverAfterProcessRestart();
    final steps = await queue.invoiceSteps(batch);
    expect(steps.map((s) => s['state']), [
      'succeeded',
      'uncertain',
      'uncertain',
    ]);
    expect(await queue.claimNext(), isNull);
  });

  test('cancelling picker leaves database and maintenance untouched', () async {
    final db = await database.database;
    var starts = 0;
    var stops = 0;
    service = BackupService(
      database: database,
      beforeRestore: () async {
        starts++;
      },
      afterRestore: () async {
        stops++;
      },
    );
    expect(
      await service.restoreSelectedBackup(),
      BackupRestoreResult.cancelled,
    );
    expect(starts, 0);
    expect(stops, 0);
    expect(identical(await database.database, db), isTrue);
  });

  test(
    'same-size altered provider bytes are rejected and no success recorded',
    () async {
      final db = await database.database;
      await seed(db);
      mutateRead = (path) async {
        final originalLength = await File(path).length();
        final copy = await databaseFactoryFfi.openDatabase(path);
        await copy.update('products', {'name': 'Altered'});
        await copy.close();
        expect(await File(path).length(), originalLength);
      };
      await expectLater(
        service.createBackup(),
        throwsA(isA<FormatException>()),
      );
      expect(copies, isEmpty);
      expect(await service.lastBackupAt(), isNull);
      expect((await db.query('products')).single['name'], 'Product');
    },
  );

  test(
    'a provider returning a snapshot with an injected queue is not verified',
    () async {
      final db = await database.database;
      await seed(db);
      mutateRead = (path) async {
        final originalLength = await File(path).length();
        final copy = await databaseFactoryFfi.openDatabase(path);
        await copy.insert('api_tasks', {
          'task_uid': 'injected-task',
          'task_type': 'supplyReceipt',
          'logical_queue': 'documents:supply',
          'status': 'pending',
          'fifo_sequence': 1,
          'request_json': '{}',
          'created_at': 1,
          'updated_at': 2,
        });
        await copy.close();
        expect(await File(path).length(), originalLength);
      };
      await expectLater(
        service.createBackup(),
        throwsA(isA<FormatException>()),
      );
      expect(copies, isEmpty);
      expect(await service.lastBackupAt(), isNull);
    },
  );

  test('schema missing a business column never replaces original', () async {
    final db = await database.database;
    await seed(db);
    await service.createBackup();
    final uri = copies.keys.single;
    final path = directory.path + '/missing-column.db';
    await File(path).writeAsBytes(copies[uri]!);
    final copy = await databaseFactoryFfi.openDatabase(path);
    await copy.execute('ALTER TABLE products DROP COLUMN purchase_price');
    await copy.close();
    copies[uri] = await File(path).readAsBytes();
    selectedUri = uri;
    await db.update('products', {'name': 'Current'});
    await expectLater(
      service.restoreSelectedBackup(),
      throwsA(isA<FormatException>()),
    );
    expect(identical(await database.database, db), isTrue);
    expect((await db.query('products')).single['name'], 'Current');
  });

  test(
    'Android locale metadata does not block business data backup or restore',
    () async {
      final db = await database.database;
      await seed(db);
      // Android SQLite creates this platform-owned table automatically; a
      // desktop FFI target has no such table. Its locale is not business data.
      await db.execute('CREATE TABLE android_metadata (locale TEXT)');
      await db.insert('android_metadata', {'locale': 'ru_RU'});
      final name = await service.createBackup();
      expect(name, endsWith('.db'));
      final uri = copies.keys.single;
      final path = '${directory.path}/android-metadata.db';
      await File(path).writeAsBytes(copies[uri]!);
      final copy = await databaseFactoryFfi.openDatabase(path);
      // Simulate a backup produced on an Android device, restored on a
      // different SQLite build. The platform table must not be copied.
      await copy.execute('CREATE TABLE android_metadata (locale TEXT)');
      await copy.insert('android_metadata', {'locale': 'en_US'});
      await copy.close();
      copies[uri] = await File(path).readAsBytes();
      selectedUri = uri;
      await db.update('products', {'name': 'Changed after backup'});
      expect(
        await service.restoreSelectedBackup(),
        BackupRestoreResult.restored,
      );
      final restored = await database.database;
      expect((await restored.query('products')).single['name'], 'Product');
      expect(await restored.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );
  test('low storage write failure preserves every previous copy', () async {
    final db = await database.database;
    await seed(db);
    final name = await service.createBackup();
    final goodUri = 'app-backup:///' + name;
    final goodBytes = Uint8List.fromList(copies[goodUri]!);
    copies['app-backup:///lerua_zakup_broken1.db'] = Uint8List.fromList([1]);
    copies['app-backup:///lerua_zakup_broken2.db'] = Uint8List.fromList([2]);
    final before = copies.keys.toSet();
    writeFailure = true;
    await expectLater(service.createBackup(), throwsA(anything));
    expect(copies.keys.toSet(), before);
    expect(copies[goodUri], orderedEquals(goodBytes));
  });

  test(
    'retention cannot delete freshly verified copy with unknown timestamp',
    () async {
      await seed(await database.database);
      for (var index = 0; index < 30; index++) {
        copies['app-backup:///lerua_zakup_old_$index.db'] = Uint8List.fromList([
          index,
        ]);
      }
      freshModifiedUnknown = true;
      final name = await service.createBackup();
      final uri = 'app-backup:///$name';
      expect(copies.length, 30);
      expect(
        copies.containsKey(uri),
        isTrue,
        reason: 'SAF may report the newest verified file as modified=0',
      );
      expect(await service.lastBackupAt(), isNotNull);
    },
  );

  test('restore commit remains visible when service restart fails', () async {
    final original = await database.database;
    await seed(original);
    final name = await service.createBackup();
    selectedUri = 'app-backup:///$name';
    await original.update('products', {'name': 'Changed after backup'});
    service = BackupService(
      database: database,
      beforeRestore: () async {},
      afterRestore: () async => throw StateError('restart failed'),
    );
    final result = await service.restoreSelectedBackup();
    expect(
      (await (await database.database).query('products')).single['name'],
      'Product',
    );
    expect(result, BackupRestoreResult.restoredWithWarnings);
  });

  test(
    'inventory evidence survives filtered backup without executable tasks',
    () async {
      final db = await database.database;
      await seed(db);
      await db.update('inventory_sessions', {
        'status': 'sync_failed',
        'moysklad_id': 'remote-inventory',
      });
      for (final (uid, type, status) in [
        ('inventory-create:inventory-uid', 'inventory_create', 'succeeded'),
        (
          'inventory-recalculate:inventory-uid',
          'inventory_recalculate_calculated_quantity',
          'running',
        ),
        (
          'inventory-position:remote:position',
          'inventory_position_update',
          'pending',
        ),
      ]) {
        await db.insert('api_tasks', {
          'task_uid': uid,
          'task_type': type,
          'logical_queue': 'inventory',
          'status': status,
          'fifo_sequence': 10,
          'request_json': '{"path":"/entity/inventory"}',
          'response_json': '{"id":"remote-inventory"}',
          'created_at': 1,
          'updated_at': 2,
          'finished_at': 1,
        });
      }
      final recalcId = (await db.query(
        'api_tasks',
        where: "task_type='inventory_recalculate_calculated_quantity'",
      )).single['id'];
      final excerpt = List.filled(2200, 'x').join();
      await db.insert('api_task_attempts', {
        'task_id': recalcId,
        'attempt_number': 1,
        'started_at': 1,
        'finished_at': 2,
        'outcome': 'failed',
        'http_status_code': 503,
        'response_excerpt': excerpt,
      });
      await db.insert('api_task_events', {
        'task_id': recalcId,
        'event_type': 'running',
        'message': 'synthetic',
        'created_at': 2,
      });
      await db.insert('journal_api_task_links', {
        'task_id': recalcId,
        'journal_entry_id': 18,
      });
      await service.createBackup();
      selectedUri = copies.keys.single;
      expect(
        await service.restoreSelectedBackup(),
        BackupRestoreResult.restored,
      );
      final restored = await database.database;
      final tasks = await restored.query('api_tasks', orderBy: 'task_uid');
      expect(tasks.map((r) => r['status']).toList(), [
        'succeeded',
        'uncertain',
        'uncertain',
      ]);
      expect(tasks.first['response_json'], '{"id":"remote-inventory"}');
      expect(
        (await restored.query('api_task_attempts')).single['response_excerpt'],
        excerpt,
      );
      expect(
        (await restored.query('api_task_attempts')).single['http_status_code'],
        503,
      );
      expect(
        (await restored.query('api_task_events')).single['task_id'],
        recalcId,
      );
      expect(
        (await restored.query('journal_api_task_links')).single['task_id'],
        recalcId,
      );
      expect(
        (await restored.query('inventory_sessions')).single['moysklad_id'],
        'remote-inventory',
      );
      await ApiTaskRepository(database: database).recoverAfterProcessRestart();
      expect(
        (await restored.query(
          'api_tasks',
          where: "status IN ('pending','running','retry_wait')",
        )),
        isEmpty,
      );
    },
  );

  test('older backup cannot erase a newly unresolved inventory session or direct edit', () async {
    final db = await database.database;
    await seed(db);
    await service.createBackup();
    selectedUri = copies.keys.single;
    await db.update('inventory_sessions', {
      'status': 'sync_failed',
      'moysklad_id': 'remote-inventory',
    });
    await expectLater(
      service.restoreSelectedBackup(),
      throwsA(isA<StateError>()),
    );
    expect(
      (await db.query('inventory_sessions')).single['moysklad_id'],
      'remote-inventory',
    );
    await db.update('inventory_sessions', {
      'status': 'draft',
      'moysklad_id': null,
    });
    await db.insert('api_tasks', {
      'task_uid': 'inventory-position:remote:position',
      'task_type': 'inventory_position_update',
      'logical_queue': 'inventory',
      'status': 'uncertain',
      'fifo_sequence': 10,
      'request_json': '{"path":"/entity/inventory/remote/positions/position"}',
      'created_at': 1,
      'updated_at': 2,
    });
    await expectLater(
      service.restoreSelectedBackup(),
      throwsA(isA<StateError>()),
    );
    expect(
      (await db.query(
        'api_tasks',
        where: "task_type='inventory_position_update'",
      )).single['status'],
      'uncertain',
    );
  });

  test('manual backup cannot start while restore picker is open', () async {
    await database.database;
    pickerWait = Completer<void>();
    final restore = service.restoreSelectedBackup();
    try {
      await expectLater(service.createBackup(), throwsA(isA<StateError>()));
    } finally {
      pickerWait!.complete();
      await restore;
    }
    expect(copies, isEmpty);
  });
}
