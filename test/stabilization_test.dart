import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_task.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase app;
  late Database db;
  late CalendarRepository calendar;
  late ApiTaskRepository queue;
  final date = DateTime(2026, 1, 7);
  setUp(() async {
    app = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    db = await app.database;
    calendar = CalendarRepository(database: app);
    queue = ApiTaskRepository(database: app);
    await db.insert('suppliers', {
      'id': 1,
      'name': 'Supplier',
      'moysklad_id': 's',
    });
  });
  tearDown(() => app.close());

  Future<int> add(String uid, {String? task}) async {
    final id = await db.insert('business_operations', {
      'operation_uid': uid,
      'operation_type': 'purchase',
      'business_status': 'completed',
      'calendar_date': '2026-01-07',
      'created_at': 1,
      'updated_at': 1,
    });
    return db.insert('business_operation_lines', {
      'operation_id': id,
      'supplier_id': 1,
      'quantity': 2,
      'product_name_snapshot': uid,
      'product_moysklad_id_snapshot': uid,
      'uom_name_snapshot': 'kg',
      'storage_location_name_snapshot': 'Original',
      'receipt_task_uid': task,
    });
  }

  Future<Map<String, Object?>> line() async =>
      (await db.query('business_operation_lines')).single;
  test('ordinary actions preserve separate warehouse cards', () async {
    final a = await add('regular');
    final b = await add('calendar-split-B');
    final rows = await calendar.operationsForDate(date);
    final card =
        rows.firstWhere((r) => r['line_id'] == a)['supplier_card_id'] as int;
    await calendar.updateSupplierCardStatus(card, 'confirmed');
    await calendar.updateSupplierCardDate(card, DateTime(2026, 1, 8));
    final unchanged = (await calendar.operationsForDate(date)).single;
    expect(unchanged['line_id'], b);
    expect(unchanged['request_status'], 'not_sent');
    await calendar.updateSupplierCardDate(card, date);
    await expectLater(
      calendar.deleteSupplierCard(card, visibleLineIds: {b}),
      throwsStateError,
    );
    expect(await calendar.operationsForDate(date), hasLength(2));
    await calendar.deleteSupplierCard(card, visibleLineIds: {a});
    expect((await line())['id'], b);
  });
  test('new request is unsent and export keeps original location', () async {
    await add('first');
    final card =
        (await calendar.operationsForDate(date)).single['supplier_card_id']
            as int;
    await calendar.updateSupplierCardStatus(card, 'confirmed');
    final b = await add('second');
    final row = (await calendar.exportRowsForDate(date))
        .firstWhere((r) => r['line_id'] == b);
    expect(row['request_status'], 'not_sent');
    expect(row['storage_location_name'], 'Original');
  });
  test(
    'orphaned backup receipt needs reconciliation, never a new POST',
    () async {
      await add('backup', task: 'orphan');
      await queue.recoverAfterProcessRestart();
      await queue.recoverAfterProcessRestart();
      final task = (await queue.listTasks()).single;
      expect(task.status, ApiTaskStatus.uncertain);
      expect(await queue.claimNext(), isNull);
      await expectLater(queue.deleteAllTasks(), throwsStateError);
      await queue.resolveUncertain(task.id, confirmedSucceeded: false);
      expect((await line())['receipt_task_uid'], isNull);
      await expectLater(queue.retryFailed(task.id), throwsStateError);
    },
  );
  test('manual confirmation after restart settles the receipt', () async {
    await add('restart', task: 'pending');
    final t = await queue.enqueue(
      uid: 'pending',
      type: 'supplyReceipt',
      logicalQueue: 'documents:supply',
      request: {},
    );
    await queue.claimNext();
    await queue.recoverAfterProcessRestart();
    expect((await line())['receipt_status'], 'uncertain');
    await queue.resolveUncertain(t.id, confirmedSucceeded: true);
    expect((await line())['received_at'], isNotNull);
    expect((await line())['receipt_status'], 'accepted');
  });
  test('receipt result survives task history cleanup', () async {
    await add('success', task: 'task');
    final t = await queue.enqueue(
      uid: 'task',
      type: 'supplyReceipt',
      logicalQueue: 'documents:supply',
      request: {},
    );
    final claim = await queue.claimNext();
    await queue.finishAttempt(
      taskId: t.id,
      attemptNumber: claim!.attemptNumber,
      status: ApiTaskStatus.succeeded,
      response: {'id': 'doc'},
    );
    await queue.deleteAllTasks();
    expect((await line())['receipt_moysklad_id'], 'doc');
    expect((await line())['receipt_status'], 'accepted');
  });
  test('pending cancellation releases reservation', () async {
    await add('cancel', task: 'task');
    await queue.enqueue(
      uid: 'task',
      type: 'supplyReceipt',
      logicalQueue: 'documents:supply',
      request: {},
    );
    await queue.cancelPending();
    expect((await line())['receipt_task_uid'], isNull);
  });
  test('recent failure remains visible after 200 successful tasks', () async {
    final batch = db.batch();
    for (var i = 1; i <= 201; i++) {
      batch.insert('api_tasks', {
        'task_uid': 't$i',
        'task_type': 'test',
        'logical_queue': 'test',
        'status': i == 201 ? 'failed' : 'succeeded',
        'fifo_sequence': i,
        'created_at': 1,
        'updated_at': 1,
      });
    }
    await batch.commit(noResult: true);
    expect((await queue.listTaskSummaries()).first.uid, 't201');
  });
  test('completion date crosses year boundary only for order', () {
    final now = DateTime(2026, 12, 31, 23, 59);
    expect(completionDate('purchase', now), '2026-12-31');
    expect(completionDate('transfer', now), '2026-12-31');
    expect(completionDate('order', now), '2027-01-01');
  });

  test('journal survives deletion of the last calendar card', () async {
    final id = await add('journal');
    final operation = (await line())['operation_id'];
    await db.insert('warehouse_journal_entries', {
      'entry_uid': 'j',
      'entry_type': 'purchase',
      'operation_id': operation,
      'state': 'prepared',
      'summary': 'Test',
      'created_at': 1,
      'updated_at': 1,
    });
    final card = (await calendar.operationsForDate(date)).single;
    await calendar.deleteSupplierCard(
      card['supplier_card_id'] as int,
      visibleLineIds: {id},
    );
    final journal = (await db.query('warehouse_journal_entries')).single;
    expect(journal['operation_id'], isNull);
    expect(journal['snapshot_json'], contains('journal'));
    expect(journal['state'], 'deleted');
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });
  test(
    'partial receipt stays on actual day after moving pending items',
    () async {
      final id = await add('partial');
      final data = Map<String, Object?>.from(await line())..remove('id');
      final next = await db.insert('business_operation_lines', data);
      final card =
          (await calendar.operationsForDate(date)).first['supplier_card_id']
              as int;
      await calendar.receiveLines([id], receivedAt: date);
      final later = DateTime(2026, 1, 8);
      await calendar.updateSupplierCardDate(card, later);
      expect((await calendar.operationsForDate(date)).single['line_id'], id);
      expect((await calendar.operationsForDate(later)).single['line_id'], next);
      await calendar.deleteSupplierCard(card, visibleLineIds: {next});
      expect((await calendar.operationsForDate(date)).single['line_id'], id);
    },
  );
}
