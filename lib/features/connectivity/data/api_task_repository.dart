import 'dart:convert';

import 'package:sqflite/sqflite.dart' as sqflite;

import '../../../core/storage/app_database.dart';
import '../domain/api_task.dart';
import '../../calendar/domain/supplier_invoice_plan.dart';

bool isPhysicalInvoiceTask(Object? type) =>
    type == 'physicalInvoiceSupply' || type == 'physicalInvoiceMove';

/// Durable task storage for one global FIFO dispatcher and multiple logical queues.
/// Credentials and Authorization headers must never be included in request data.
bool isInventoryWriteTask(Object? type) => const {
  'inventory_create',
  'inventory_recalculate_calculated_quantity',
  'inventory_position_update',
}.contains(type);

class ApiTaskRepository {
  // Keep the public named argument stable for existing callers.
  // ignore: prefer_initializing_formals
  ApiTaskRepository({required AppDatabase database}) : _database = database;

  final AppDatabase _database;
  Future<sqflite.Database> get _db => _database.database;

  Future<ApiTask> enqueue({
    required String uid,
    required String type,
    required String logicalQueue,
    required Map<String, Object?> request,
    Iterable<int> journalEntryIds = const [],
    sqflite.Transaction? transaction,
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final safeRequest = jsonEncode(_redactMap(request));
    Future<ApiTask> insert(sqflite.Transaction txn) async {
      final existing = await txn.query(
        'api_tasks',
        where: 'task_uid = ?',
        whereArgs: [uid],
        limit: 1,
      );
      if (existing.isNotEmpty) return _fromRow(existing.first);

      final sequenceRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(fifo_sequence), 0) + 1 AS next_sequence FROM api_tasks',
      );
      final sequence = sequenceRows.first['next_sequence'] as int;
      final id = await txn.insert('api_tasks', {
        'task_uid': uid,
        'task_type': type,
        'logical_queue': logicalQueue,
        'status': 'pending',
        'fifo_sequence': sequence,
        'request_json': safeRequest,
        'attempts_count': 0,
        'created_at': now,
        'updated_at': now,
      });
      await txn.insert('api_task_events', {
        'task_id': id,
        'event_type': 'created',
        'to_state': 'pending',
        'message': 'Задача добавлена в очередь',
        'created_at': now,
      });
      for (final journalId in journalEntryIds.toSet()) {
        await txn.insert('journal_api_task_links', {
          'journal_entry_id': journalId,
          'task_id': id,
          'relation_type': 'related',
        });
      }
      return _fromRow(
        (await txn.query(
          'api_tasks',
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        )).single,
      );
    }

    if (transaction != null) return insert(transaction);
    return _database.runTransaction(await _db, insert);
  }

  /// Claims the oldest due task atomically and records its attempt before I/O.
  Future<ApiTaskClaim?> claimNext({
    DateTime Function()? clock,
    int maximumAttempts = 3,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    return _database.runTransaction(db, (txn) async {
      final rows = await txn.rawQuery(
        '''
        SELECT t.* FROM api_tasks t
        WHERE t.status IN ('pending', 'retry_wait')
          AND (t.attempts_count < ? OR t.task_type IN ('physicalInvoiceSupply','physicalInvoiceMove'))
          AND (t.task_type NOT IN ('physicalInvoiceSupply','physicalInvoiceMove') OR EXISTS(SELECT 1 FROM supplier_invoice_steps i WHERE i.step_uid=t.task_uid AND i.state='pending' AND NOT EXISTS(SELECT 1 FROM supplier_invoice_steps prior WHERE prior.batch_uid=i.batch_uid AND prior.step_index<i.step_index AND prior.state NOT IN ('succeeded','abandoned'))))
          AND (t.next_attempt_at IS NULL OR t.next_attempt_at <= ?)
          AND NOT EXISTS (
            SELECT 1 FROM api_queue_state q
            WHERE q.logical_queue IN (t.logical_queue, '__all__') AND (q.is_paused = 1 OR q.requires_resume_confirmation = 1)
          )
        ORDER BY t.fifo_sequence ASC LIMIT 1
      ''',
        [maximumAttempts, now],
      );
      if (rows.isEmpty) return null;

      final row = rows.first;
      final id = row['id'] as int;
      final oldStatus = row['status'] as String;
      final attempt = (row['attempts_count'] as int) + 1;
      final changed = await txn.update(
        'api_tasks',
        {
          'status': 'running',
          'attempts_count': attempt,
          'started_at': now,
          'updated_at': now,
          'next_attempt_at': null,
        },
        where: 'id = ? AND status = ?',
        whereArgs: [id, oldStatus],
      );
      if (changed != 1) return null;

      await txn.insert('api_task_attempts', {
        'task_id': id,
        'attempt_number': attempt,
        'started_at': now,
        'outcome': 'running',
      });
      await txn.insert('api_task_events', {
        'task_id': id,
        'event_type': 'attempt_started',
        'from_state': oldStatus,
        'to_state': 'running',
        'message': 'Начата попытка $attempt',
        'created_at': now,
      });
      if (isPhysicalInvoiceTask(row['task_type'])) {
        await txn.update(
          'supplier_invoice_steps',
          {'state': 'running', 'updated_at': now},
          where: 'step_uid=?',
          whereArgs: [row['task_uid']],
        );
      }
      final claimed = (await txn.query(
        'api_tasks',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      )).single;
      return ApiTaskClaim(task: _fromRow(claimed), attemptNumber: attempt);
    });
  }

  Future<void> finishAttempt({
    required int taskId,
    required int attemptNumber,
    required ApiTaskStatus status,
    Map<String, Object?>? response,
    int? httpStatusCode,
    String? safeErrorCode,
    String? safeErrorMessage,
    DateTime? nextAttemptAt,
    DateTime Function()? clock,
    Future<bool> Function()? stillAuthorized,
  }) async {
    if (status == ApiTaskStatus.running || status == ApiTaskStatus.pending) {
      throw ArgumentError.value(
        status,
        'status',
        'Waiting or final result required',
      );
    }
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    // Successful payloads are delivered to waiting callers in memory by the
    // dispatcher. Persisting them here duplicated large MoySklad responses in
    // both api_tasks and api_task_attempts and could exhaust device storage.
    final effectiveStatus =
        status == ApiTaskStatus.retryWait && attemptNumber >= 3
        ? ApiTaskStatus.failed
        : status;
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'api_tasks',
        where: 'id = ?',
        whereArgs: [taskId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('API task does not exist');
      if (rows.single['status'] != 'running' ||
          rows.single['attempts_count'] != attemptNumber) {
        throw StateError('API task attempt is no longer active');
      }
      if (stillAuthorized != null && !await stillAuthorized())
        throw StateError('Token changed before invoice result commit');
      final stored = ApiTask.storeStatus(effectiveStatus);
      // Inventory recovery must retain the exact acknowledged create ID even
      // if the process dies before the independent document readback. Never
      // retain the full successful response or any other successful payload.
      final responseId = response?['id'];
      final safeResponseJson =
          effectiveStatus == ApiTaskStatus.succeeded &&
              rows.single['task_type'] == 'inventory_create' &&
              responseId is String &&
              responseId.length <= 128 &&
              RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(responseId)
          ? jsonEncode({'id': responseId})
          : _safeResponseJson(status, response);
      await _applyReceipt(
        txn,
        rows.single,
        stored,
        now,
        documentId: response?['id']?.toString(),
      );
      await txn.update(
        'api_task_attempts',
        {
          'finished_at': now,
          'http_status_code': httpStatusCode,
          'outcome': stored,
          'safe_error_code': _safeCode(safeErrorCode),
          'safe_error_message': safeErrorMessage == null
              ? null
              : _safeText(safeErrorMessage),
          'response_excerpt': safeResponseJson,
        },
        where: 'task_id = ? AND attempt_number = ?',
        whereArgs: [taskId, attemptNumber],
      );
      await txn.update(
        'api_tasks',
        {
          'status': stored,
          // Only the sanitized inventory create ID survives success. Error
          // bodies are kept as valid, redacted JSON capped at 2 KB.
          'response_json': safeResponseJson,
          'next_attempt_at': effectiveStatus == ApiTaskStatus.retryWait
              ? nextAttemptAt?.millisecondsSinceEpoch
              : null,
          'finished_at': effectiveStatus == ApiTaskStatus.retryWait
              ? null
              : now,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [taskId],
      );
      await txn.insert('api_task_events', {
        'task_id': taskId,
        'event_type': 'attempt_finished',
        'from_state': 'running',
        'to_state': stored,
        'message': _eventMessage(effectiveStatus, attemptNumber),
        'created_at': now,
      });
      if (effectiveStatus != ApiTaskStatus.succeeded) {
        await txn.insert('warehouse_log', {
          'timestamp': now,
          'level': effectiveStatus == ApiTaskStatus.retryWait
              ? 'warning'
              : 'error',
          'event_type': effectiveStatus == ApiTaskStatus.uncertain
              ? 'apiTaskUncertain'
              : 'apiTaskFailed',
          'description': _safeText(
            safeErrorMessage ?? _eventMessage(effectiveStatus, attemptNumber),
          ),
          'http_status_code': httpStatusCode,
          'api_error_code': _safeCode(safeErrorCode),
          'component': 'Менеджер API',
          'error_code': _safeCode(safeErrorCode) ?? 'API_TASK_FAILED',
          'recommended_action': effectiveStatus == ApiTaskStatus.uncertain
              ? 'Проверьте результат операции в МойСклад вручную; не повторяйте автоматически.'
              : effectiveStatus == ApiTaskStatus.retryWait
              ? 'Задача будет повторена автоматически после паузы.'
              : 'Проверьте настройки доступа и детали задачи; при необходимости повторите вручную.',
          'technical_details':
              'Тип задачи: ${_safeText(rows.single['task_type'] as String)}; UID: ${_safeText(rows.single['task_uid'] as String)}',
          'task_id': rows.single['task_uid'],
          'attempt_number': attemptNumber,
        });
        await _trimWarehouseLog(txn);
      }
      if (stillAuthorized != null && !await stillAuthorized())
        throw StateError('Token changed during invoice result commit');
    });
  }

  // Calendar state and task outcome must commit together, even with no UI waiter.
  Future<void> _applyReceipt(
    sqflite.Transaction txn,
    Map<String, Object?> task,
    String state,
    int now, {
    String? documentId,
  }) async {
    if (isPhysicalInvoiceTask(task['task_type'])) {
      await _applyInvoiceStep(
        txn,
        task['task_uid'].toString(),
        state,
        now,
        documentId: documentId,
      );
      return;
    }
    if (task['task_type'] != 'supplyReceipt') return;
    final accepted = state == 'succeeded';
    final release = state == 'failed' || state == 'cancelled';
    await txn.update(
      'business_operation_lines',
      {
        'receipt_status': accepted
            ? 'accepted'
            : release
            ? 'not_accepted'
            : 'uncertain',
        if (accepted) ...{
          'received_at': now,
          'receipt_moysklad_id': documentId,
        },
        if (release) 'receipt_task_uid': null,
      },
      where: 'receipt_task_uid=? AND received_at IS NULL',
      whereArgs: [task['task_uid']],
    );
  }

  // Backups deliberately omit executable requests. Recreate only a non-runnable
  // reconciliation record for each unresolved receipt, including legacy backups.
  Future<void> _recoverReceipts(sqflite.Transaction txn, int now) async {
    final pending = await txn.rawQuery("""
 SELECT DISTINCT l.receipt_task_uid AS uid,t.status AS state
 FROM business_operation_lines l LEFT JOIN api_tasks t ON t.task_uid=l.receipt_task_uid
 WHERE l.received_at IS NULL AND l.receipt_task_uid IS NOT NULL AND l.receipt_task_uid NOT LIKE 'physical-invoice-%'
 """);
    for (final row in pending) {
      final uid = row['uid'];
      final state = row['state'];
      if (state == 'pending' || state == 'retry_wait' || state == 'running')
        continue;
      if (state == null) {
        await txn.rawInsert(
          """
 INSERT INTO api_tasks(task_uid,task_type,logical_queue,status,fifo_sequence,request_json,created_at,updated_at)
 SELECT ?,'supplyReceipt','documents:supply','uncertain',COALESCE(MAX(fifo_sequence),0)+1,'{}',?,? FROM api_tasks
 """,
          [uid, now, now],
        );
      }
      await _applyReceipt(
        txn,
        {'task_type': 'supplyReceipt', 'task_uid': uid},
        state?.toString() ?? 'uncertain',
        now,
      );
    }
  }

  Future<void> enqueueSupplierInvoicePlan({
    required sqflite.Transaction txn,
    required String batchUid,
    required List<SupplierInvoiceStep> steps,
    required List<SupplierInvoiceEntry> entries,
    required int now,
  }) async {
    if (steps.isEmpty || steps.first.uid != batchUid)
      throw ArgumentError('Invalid physical invoice plan');
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      await txn.insert('supplier_invoice_steps', {
        'batch_uid': batchUid,
        'step_index': i,
        'step_uid': step.uid,
        'kind': step.kind,
        'destination': step.destination,
        'external_code': step.externalCode,
        'request_json': jsonEncode({
          'method': 'POST',
          'path': step.path,
          'body': step.body,
          if (i == 0)
            'invoice_lines': [
              for (final e in entries)
                {
                  'line_id': e.lineId,
                  'product_id': e.productId,
                  'product_name': e.productName,
                  'destination_id': e.destinationId,
                  'destination_name': e.destinationName,
                  'quantity': e.quantity,
                  'unit': e.unit,
                  'amount_cents': e.amountCents,
                  'use_base_unit': e.useBaseUnit,
                },
            ],
        }),
        'state': i == 0 ? 'pending' : 'planned',
        'created_at': now,
        'updated_at': now,
      });
    }
    await _queueInvoiceStep(
      txn,
      (await txn.query(
        'supplier_invoice_steps',
        where: 'step_uid=?',
        whereArgs: [batchUid],
      )).single,
      now,
    );
  }

  Future<void> _queueInvoiceStep(
    sqflite.Transaction txn,
    Map<String, Object?> step,
    int now,
  ) async {
    final uid = step['step_uid'] as String;
    await enqueue(
      uid: uid,
      type: step['kind'] == 'supply'
          ? 'physicalInvoiceSupply'
          : 'physicalInvoiceMove',
      logicalQueue: 'documents:physicalInvoice',
      request: Map<String, Object?>.from(
        jsonDecode(step['request_json'] as String) as Map,
      ),
      transaction: txn,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    await txn.update(
      'supplier_invoice_steps',
      {'state': 'pending', 'updated_at': now},
      where: 'step_uid=?',
      whereArgs: [uid],
    );
  }

  Future<void> _applyInvoiceStep(
    sqflite.Transaction txn,
    String uid,
    String state,
    int now, {
    String? documentId,
  }) async {
    final rows = await txn.query(
      'supplier_invoice_steps',
      where: 'step_uid=?',
      whereArgs: [uid],
    );
    if (rows.isEmpty) throw StateError('Invoice step missing');
    final step = rows.single;
    final batch = step['batch_uid'] as String;
    if (step['state'] == 'succeeded' || step['state'] == 'abandoned') return;
    if (state == 'succeeded' && (documentId == null || documentId.isEmpty))
      state = 'uncertain';
    await txn.update(
      'supplier_invoice_steps',
      {
        'state': state,
        'updated_at': now,
        if (state == 'succeeded') 'remote_id': documentId,
      },
      where: 'step_uid=?',
      whereArgs: [uid],
    );
    if (state == 'succeeded') {
      if (step['kind'] == 'supply')
        await txn.update(
          'business_operation_lines',
          {'receipt_moysklad_id': documentId},
          where: 'receipt_task_uid=? AND received_at IS NULL',
          whereArgs: [batch],
        );
      final remaining = await txn.query(
        'supplier_invoice_steps',
        where: "batch_uid=? AND state NOT IN ('succeeded','abandoned')",
        whereArgs: [batch],
        orderBy: 'step_index',
      );
      if (remaining.isEmpty) {
        await txn.update(
          'business_operation_lines',
          {'receipt_status': 'accepted', 'received_at': now},
          where: 'receipt_task_uid=? AND received_at IS NULL',
          whereArgs: [batch],
        );
      } else if (remaining.first['state'] == 'planned') {
        await _queueInvoiceStep(txn, remaining.first, now);
        await txn.update(
          'business_operation_lines',
          {'receipt_status': 'not_accepted'},
          where: 'receipt_task_uid=? AND received_at IS NULL',
          whereArgs: [batch],
        );
      }
    } else if (state == 'uncertain' ||
        state == 'failed' ||
        state == 'cancelled') {
      await txn.update(
        'business_operation_lines',
        {'receipt_status': 'uncertain'},
        where: 'receipt_task_uid=? AND received_at IS NULL',
        whereArgs: [batch],
      );
    }
  }

  Future<void> _recoverInvoiceSteps(sqflite.Transaction txn, int now) async {
    final batches = await txn.rawQuery(
      "SELECT DISTINCT batch_uid FROM supplier_invoice_steps WHERE state NOT IN ('succeeded','abandoned')",
    );
    for (final batch in batches) {
      final step = (await txn.query(
        'supplier_invoice_steps',
        where: "batch_uid=? AND state NOT IN ('succeeded','abandoned')",
        whereArgs: [batch['batch_uid']],
        orderBy: 'step_index',
        limit: 1,
      )).single;
      final task = (await txn.query(
        'api_tasks',
        where: 'task_uid=?',
        whereArgs: [step['step_uid']],
        limit: 1,
      )).firstOrNull;
      // A filtered backup intentionally has no tasks. Nothing may be replayed
      // merely because an old plan described it as not yet sent.
      if (task == null) {
        // Missing executable queue means backup/cleanup. Every subsequent
        // unconfirmed step may also have executed after the snapshot.
        await txn.update(
          'supplier_invoice_steps',
          {'state': 'uncertain', 'updated_at': now},
          where: "batch_uid=? AND state NOT IN ('succeeded','abandoned')",
          whereArgs: [batch['batch_uid']],
        );
        await txn.update(
          'business_operation_lines',
          {'receipt_status': 'uncertain'},
          where: 'receipt_task_uid=? AND received_at IS NULL',
          whereArgs: [batch['batch_uid']],
        );
      } else if (task['status'] == 'uncertain' ||
          step['state'] == 'running' ||
          step['state'] == 'planned' ||
          task['status'] == 'succeeded') {
        await _applyInvoiceStep(
          txn,
          step['step_uid'] as String,
          'uncertain',
          now,
        );
      }
    }
  }

  Future<List<Map<String, Object?>>> invoiceSteps(String batchUid) async =>
      await (await _db).query(
        'supplier_invoice_steps',
        where: 'batch_uid=?',
        whereArgs: [batchUid],
        orderBy: 'step_index',
      );
  Future<Map<String, Object?>?> supplierInvoiceStatus(String batchUid) async {
    final db = await _db;
    final steps = await invoiceSteps(batchUid);
    if (steps.isEmpty) return null;
    final done = steps.where((s) => s['state'] == 'succeeded').length;
    final current = steps
        .where((s) => s['state'] != 'succeeded' && s['state'] != 'abandoned')
        .firstOrNull;
    final state = current?['state'];
    final status = steps.every((s) => s['state'] == 'abandoned')
        ? 'abandoned'
        : current == null
        ? 'accepted'
        : state == 'uncertain'
        ? 'uncertain'
        : state == 'failed' || state == 'cancelled'
        ? (done > 0 ? 'partial' : 'failed')
        : 'pending';
    final errors = await db.rawQuery(
      '''SELECT t.task_uid,a.safe_error_code,a.safe_error_message FROM api_tasks t JOIN api_task_attempts a ON a.task_id=t.id AND a.attempt_number=t.attempts_count WHERE t.task_uid IN (SELECT step_uid FROM supplier_invoice_steps WHERE batch_uid=?)''',
      [batchUid],
    );
    final errorByUid = {for (final row in errors) row['task_uid']: row};
    final canAbandon = await _canAbandonInvoice(db, batchUid, steps);
    final lines = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM business_operation_lines WHERE receipt_task_uid=?',
      [batchUid],
    );
    return {
      'status': status,
      'batch_uid': batchUid,
      'can_abandon': canAbandon,
      'accepted_documents': done,
      'total_documents': steps.length,
      'line_count': lines.single['n'],
      'steps': [
        for (final s in steps)
          {
            'uid': s['step_uid'],
            'kind': s['kind'],
            'destination': s['destination'],
            'state': s['state'],
            'external_code': s['external_code'],
            'remote_id': s['remote_id'],
            'error_code': errorByUid[s['step_uid']]?['safe_error_code'],
            'error_message': errorByUid[s['step_uid']]?['safe_error_message'],
          },
      ],
    };
  }

  Future<bool> _canAbandonInvoice(
    sqflite.DatabaseExecutor db,
    String batchUid,
    List<Map<String, Object?>> steps,
  ) async {
    if (steps.isEmpty ||
        steps.first['step_index'] != 0 ||
        steps.first['kind'] != 'supply' ||
        steps.first['step_uid'] != batchUid ||
        !['failed', 'cancelled'].contains(steps.first['state']) ||
        steps.any((s) => s['remote_id'] != null) ||
        steps.skip(1).any((s) => s['state'] != 'planned'))
      return false;
    final tasks = await db.rawQuery(
      'SELECT * FROM api_tasks WHERE task_uid IN (SELECT step_uid FROM supplier_invoice_steps WHERE batch_uid=?)',
      [batchUid],
    );
    if (tasks.length != 1 ||
        tasks.single['task_uid'] != batchUid ||
        tasks.single['task_type'] != 'physicalInvoiceSupply' ||
        tasks.single['status'] != steps.first['state'])
      return false;
    final task = tasks.single;
    final attempts = await db.query(
      'api_task_attempts',
      where: 'task_id=?',
      whereArgs: [task['id']],
    );
    if (attempts.length != task['attempts_count'] ||
        (task['status'] == 'failed' && attempts.isEmpty) ||
        attempts.any(
          (a) =>
              a['outcome'] != 'failed' ||
              (![400, 401, 403, 404, 422].contains(a['http_status_code']) &&
                  ![
                    'UNSUPPORTED_REQUEST',
                    'TOKEN_CHANGED_BEFORE_IO',
                  ].contains(a['safe_error_code'])),
        ))
      return false;
    final lines = await db.query(
      'business_operation_lines',
      where: 'receipt_task_uid=?',
      whereArgs: [batchUid],
    );
    return lines.isNotEmpty &&
        !lines.any(
          (l) =>
              l['received_at'] != null ||
              l['receipt_moysklad_id'] != null ||
              l['receipt_status'] == 'accepted',
        );
  }

  Future<void> abandonSupplierInvoice(String batchUid) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _database.runTransaction(await _db, (txn) async {
      final steps = await txn.query(
        'supplier_invoice_steps',
        where: 'batch_uid=?',
        whereArgs: [batchUid],
        orderBy: 'step_index',
      );
      if (!await _canAbandonInvoice(txn, batchUid, steps))
        throw StateError(
          'Отказ возможен только после точно не созданной приёмки.',
        );
      await txn.update(
        'supplier_invoice_steps',
        {'state': 'abandoned', 'updated_at': now},
        where: 'batch_uid=?',
        whereArgs: [batchUid],
      );
      await txn.update(
        'business_operation_lines',
        {'receipt_task_uid': null, 'receipt_status': 'not_accepted'},
        where: 'receipt_task_uid=? AND received_at IS NULL AND receipt_moysklad_id IS NULL',
        whereArgs: [batchUid],
      );
      final task = (await txn.query(
        'api_tasks',
        where: 'task_uid=?',
        whereArgs: [batchUid],
      )).single;
      await txn.insert('api_task_events', {
        'task_id': task['id'],
        'event_type': 'invoice_abandoned',
        'to_state': task['status'],
        'message': 'Подтверждённое отсутствие приёмки: накладная отменена, строки разблокированы.',
        'created_at': now,
      });
    });
  }

  Future<void> retrySupplierInvoiceStep(String batchUid) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _database.runTransaction(await _db, (txn) async {
      final current = (await txn.query(
        'supplier_invoice_steps',
        where: "batch_uid=? AND state NOT IN ('succeeded','abandoned')",
        whereArgs: [batchUid],
        orderBy: 'step_index',
        limit: 1,
      )).firstOrNull;
      if (current == null ||
          !['failed', 'cancelled'].contains(current['state']))
        throw StateError(
          'Повтор возможен только для точно не выполненного шага.',
        );
      final task = (await txn.query(
        'api_tasks',
        where: "task_uid=? AND status IN ('failed','cancelled')",
        whereArgs: [current['step_uid']],
      )).firstOrNull;
      if (task == null)
        throw StateError(
          'Нет подтверждённого результата задачи. Сначала сверка.',
        );
      await txn.update(
        'api_tasks',
        {
          'status': 'pending',
          'next_attempt_at': null,
          'finished_at': null,
          'updated_at': now,
        },
        where: 'id=?',
        whereArgs: [task['id']],
      );
      await txn.update(
        'supplier_invoice_steps',
        {'state': 'pending', 'updated_at': now},
        where: 'step_uid=?',
        whereArgs: [current['step_uid']],
      );
      await txn.update(
        'business_operation_lines',
        {'receipt_status': 'not_accepted'},
        where: 'receipt_task_uid=? AND received_at IS NULL',
        whereArgs: [batchUid],
      );
    });
  }

  Future<void> confirmReconciledInvoiceStep(
    String batchUid,
    String uid,
    String documentId, {
    Future<bool> Function()? stillAuthorized,
  }) async {
    if (documentId.isEmpty) throw ArgumentError('Missing remote id');
    final now = DateTime.now().millisecondsSinceEpoch;
    await _database.runTransaction(await _db, (txn) async {
      final current = (await txn.query(
        'supplier_invoice_steps',
        where: "batch_uid=? AND state NOT IN ('succeeded','abandoned')",
        whereArgs: [batchUid],
        orderBy: 'step_index',
        limit: 1,
      )).firstOrNull;
      if (current == null ||
          current['step_uid'] != uid ||
          current['state'] != 'uncertain')
        throw StateError('Шаг изменился во время сверки.');
      if (stillAuthorized != null && !await stillAuthorized())
        throw StateError('Access Token изменён во время сверки.');
      await _applyInvoiceStep(
        txn,
        uid,
        'succeeded',
        now,
        documentId: documentId,
      );
      await txn.update(
        'api_tasks',
        {'status': 'succeeded', 'finished_at': now, 'updated_at': now},
        where: "task_uid=? AND status='uncertain'",
        whereArgs: [uid],
      );
      if (stillAuthorized != null && !await stillAuthorized())
        throw StateError('Access Token изменён во время сверки.');
    });
  }

  Future<void> pauseQueue(
    String queue, {
    required bool paused,
    String? reason,
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await db.insert('api_queue_state', {
      'logical_queue': queue,
      'is_paused': paused ? 1 : 0,
      'pause_reason': paused ? reason : null,
      'updated_at': now,
    }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
  }

  Future<void> pauseAll({
    required bool paused,
    String? reason,
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      final existing = await txn.query(
        'api_queue_state',
        where: "logical_queue = '__all__'",
        limit: 1,
      );
      if (existing.isEmpty) {
        await txn.insert('api_queue_state', {
          'logical_queue': '__all__',
          'is_paused': paused ? 1 : 0,
          'pause_reason': paused ? reason : null,
          'requires_resume_confirmation': 0,
          'updated_at': now,
        });
      } else {
        if (paused && existing.first['pause_reason'] == 'Пауза пользователя') {
          return;
        }
        // Global pause is independent from logical queue pauses and the
        // post-restart confirmation latch.
        await txn.update('api_queue_state', {
          'is_paused': paused ? 1 : 0,
          'pause_reason': paused ? reason : null,
          'updated_at': now,
        }, where: "logical_queue = '__all__'");
      }
    });
  }

  Future<void> resumeGlobalIfReason(
    String reason, {
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'api_queue_state',
        where: "logical_queue = '__all__'",
        limit: 1,
      );
      if (rows.isEmpty || rows.first['pause_reason'] != reason) return;
      await txn.update('api_queue_state', {
        'is_paused': 0,
        'pause_reason': null,
        'updated_at': now,
      }, where: "logical_queue = '__all__'");
    });
  }

  /// Watchdog transition only. A stale request becomes uncertain, never retried.
  Future<int> markStaleRunningUncertain({
    Duration threshold = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)();
    final cutoff = now.subtract(threshold).millisecondsSinceEpoch;
    return _database.trackedTransaction(
      'API dispatcher watchdog: mark stale requests uncertain',
      (txn) async {
        var changedCount = 0;
        final rows = await txn.query(
          'api_tasks',
          where: "status = 'running' AND started_at <= ?",
          whereArgs: [cutoff],
        );
        for (final row in rows) {
          final id = row['id'] as int;
          final changed = await txn.update(
            'api_tasks',
            {
              'status': 'uncertain',
              'finished_at': now.millisecondsSinceEpoch,
              'updated_at': now.millisecondsSinceEpoch,
            },
            where: "id = ? AND status = 'running'",
            whereArgs: [id],
          );
          if (changed != 1) continue;
          changedCount++;
          await _applyReceipt(
            txn,
            row,
            'uncertain',
            now.millisecondsSinceEpoch,
          );
          await txn.update(
            'api_task_attempts',
            {
              'finished_at': now.millisecondsSinceEpoch,
              'outcome': 'uncertain',
              'safe_error_code': 'WATCHDOG_TIMEOUT',
              'safe_error_message': 'Задача выполнялась дольше пяти минут',
            },
            where: 'task_id = ? AND attempt_number = ?',
            whereArgs: [id, row['attempts_count']],
          );
          await txn.insert('api_task_events', {
            'task_id': id,
            'event_type': 'watchdog_uncertain',
            'from_state': 'running',
            'to_state': 'uncertain',
            'message':
                'Превышен порог watchdog; автоматический повтор запрещён',
            'created_at': now.millisecondsSinceEpoch,
          });
          await txn.insert('warehouse_log', {
            'timestamp': now.millisecondsSinceEpoch,
            'level': 'error',
            'event_type': 'apiTaskUncertain',
            'description': 'Задача выполнялась дольше пяти минут; результат запроса неизвестен.',
            'component': 'Менеджер API',
            'error_code': 'WATCHDOG_TIMEOUT',
            'recommended_action': 'Проверьте результат в МойСклад вручную. Не запускайте автоматический повтор.',
            'task_id': row['task_uid'],
            'attempt_number': row['attempts_count'],
          });
          await _trimWarehouseLog(txn);
        }
        return changedCount;
      },
    );
  }

  /// Called once after process startup. In-flight requests are uncertain because
  /// the app cannot know whether the remote service accepted them before exit.
  /// The dispatcher clears persisted pauses after recovery; pending tasks resume automatically.
  Future<int> recoverAfterProcessRestart({DateTime Function()? clock}) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    return _database.trackedTransaction('API dispatcher startup recovery', (
      txn,
    ) async {
      final activeTasks = await txn.query(
        'api_tasks',
        where: "status IN ('pending', 'retry_wait', 'running')",
      );
      final running = activeTasks
          .where((row) => row['status'] == 'running')
          .toList();
      for (final row in running) {
        final id = row['id'] as int;
        await txn.update(
          'api_tasks',
          {'status': 'uncertain', 'finished_at': now, 'updated_at': now},
          where: "id = ? AND status = 'running'",
          whereArgs: [id],
        );
        await txn.update(
          'api_task_attempts',
          {
            'finished_at': now,
            'outcome': 'uncertain',
            'safe_error_code': 'PROCESS_RESTART',
            'safe_error_message':
                'Приложение было закрыто во время выполнения запроса',
          },
          where: 'task_id = ? AND attempt_number = ?',
          whereArgs: [id, row['attempts_count']],
        );
        await txn.insert('api_task_events', {
          'task_id': id,
          'event_type': 'process_restart',
          'from_state': 'running',
          'to_state': 'uncertain',
          'message': 'После перезапуска результат запроса не подтверждён; повтор запрещён',
          'created_at': now,
        });
        await txn.insert('warehouse_log', {
          'timestamp': now,
          'level': 'error',
          'event_type': 'apiTaskUncertain',
          'description':
              'Приложение было закрыто во время запроса; результат неизвестен.',
          'component': 'Менеджер API',
          'error_code': 'PROCESS_RESTART',
          'recommended_action': 'Проверьте результат операции в МойСклад вручную перед любым повтором.',
          'task_id': row['task_uid'],
          'attempt_number': row['attempts_count'],
        });
        await _trimWarehouseLog(txn);
      }
      await _recoverReceipts(txn, now);
      await _recoverInvoiceSteps(txn, now);
      if (activeTasks.isNotEmpty) {
        await txn.insert('api_queue_state', {
          'logical_queue': '__all__',
          'is_paused': 1,
          'pause_reason': 'Требуется подтверждение после перезапуска',
          'requires_resume_confirmation': 1,
          'updated_at': now,
        }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
      }
      return running.length;
    });
  }

  /// Clears all persisted queue pauses when the application starts.
  /// Manual pauses remain effective only for the current app session.
  Future<void> resumeAllQueuesAfterProcessRestart({
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await db.update('api_queue_state', {
      'is_paused': 0,
      'pause_reason': null,
      'requires_resume_confirmation': 0,
      'updated_at': now,
    });
  }

  Future<bool> requiresResumeConfirmation() async {
    final db = await _db;
    final rows = await db.query(
      'api_queue_state',
      columns: ['requires_resume_confirmation'],
      where: "logical_queue = '__all__'",
      limit: 1,
    );
    return rows.isNotEmpty && rows.single['requires_resume_confirmation'] == 1;
  }

  /// Explicit user action. Per-logical-queue manual pauses remain in force.
  Future<void> confirmResumeAfterRestart({DateTime Function()? clock}) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await db.insert('api_queue_state', {
      'logical_queue': '__all__',
      'is_paused': 0,
      'pause_reason': null,
      'requires_resume_confirmation': 0,
      'updated_at': now,
    }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
  }

  Future<bool> isQueuePaused([String queue = '__all__']) async {
    final db = await _db;
    final rows = await db.query(
      'api_queue_state',
      where: 'logical_queue = ?',
      whereArgs: [queue],
      limit: 1,
    );
    return rows.isNotEmpty && rows.first['is_paused'] == 1;
  }

  Future<Map<String, List<Map<String, Object?>>>> taskHistory(
    int taskId,
  ) async {
    final db = await _db;
    final attempts = await db.query(
      'api_task_attempts',
      where: 'task_id = ?',
      whereArgs: [taskId],
      orderBy: 'attempt_number',
    );
    final events = await db.query(
      'api_task_events',
      where: 'task_id = ?',
      whereArgs: [taskId],
      orderBy: 'created_at,id',
    );
    return {'attempts': attempts, 'events': events};
  }

  Future<ApiTask?> getTaskById(int id) async {
    final rows = await (await _db).query(
      'api_tasks',
      where: 'id=?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _fromRow(rows.single);
  }

  Future<ApiTask?> getTaskByUid(String uid) async {
    final db = await _db;
    final rows = await db.query(
      'api_tasks',
      where: 'task_uid = ?',
      whereArgs: [uid],
      limit: 1,
    );
    return rows.isEmpty ? null : _fromRow(rows.single);
  }

  Future<List<ApiTask>> listTasks({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
    int limit = 200,
  }) async {
    final db = await _db;
    final clauses = <String>[];
    final args = <Object?>[];
    if (logicalQueue != null) {
      clauses.add('logical_queue = ?');
      args.add(logicalQueue);
    }
    if (statuses != null && statuses.isNotEmpty) {
      clauses.add('status IN (${List.filled(statuses.length, '?').join(',')})');
      args.addAll(statuses.map(ApiTask.storeStatus));
    }
    final rows = await db.query(
      'api_tasks',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'fifo_sequence ASC',
      limit: limit,
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  Future<List<ApiTask>> listTaskSummaries({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
    int limit = 200,
  }) async {
    final db = await _db;
    final clauses = <String>[];
    final args = <Object?>[];
    if (logicalQueue != null) {
      clauses.add('logical_queue = ?');
      args.add(logicalQueue);
    }
    if (statuses != null && statuses.isNotEmpty) {
      clauses.add('status IN (${List.filled(statuses.length, '?').join(',')})');
      args.addAll(statuses.map(ApiTask.storeStatus));
    }
    // Do not read or decode potentially multi-megabyte response_json values
    // when rendering the manager list. Full payloads are fetched on demand.
    final rows = await db.query(
      'api_tasks',
      columns: [
        'id',
        'task_uid',
        'task_type',
        'logical_queue',
        'status',
        'fifo_sequence',
        'attempts_count',
        'next_attempt_at',
        'started_at',
        'finished_at',
        'created_at',
        'updated_at',
      ],
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CASE WHEN status='uncertain' THEN 0 WHEN status='failed' THEN 1 WHEN status IN ('pending','running','retry_wait') THEN 2 ELSE 3 END, fifo_sequence DESC",
      limit: limit,
    );
    return rows
        .map((row) => _fromRow(row, includeResponse: false))
        .toList(growable: false);
  }

  Future<void> markInventoryPositionUnverified(String uid) async {
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      await txn.update(
        'api_tasks',
        {
          'status': 'uncertain',
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: "task_uid=? AND task_type='inventory_position_update' AND status='succeeded'",
        whereArgs: [uid],
      );
    });
  }

  Future<void> confirmInventoryPositionReadback(
    int taskId,
    double quantity,
    String path,
  ) async {
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      final row = (await txn.query(
        'api_tasks',
        where: "id=? AND task_type='inventory_position_update' AND status='uncertain'",
        whereArgs: [taskId],
      )).firstOrNull;
      if (row == null) throw StateError('Состояние изменения уже изменилось.');
      final req = jsonDecode(row['request_json'] as String);
      if (req is! Map ||
          req['path'] != path ||
          req['body'] is! Map ||
          (req['body'] as Map)['quantity'] != quantity)
        throw StateError('Изменение не совпадает.');
      final now = DateTime.now().millisecondsSinceEpoch;
      await txn.update(
        'api_tasks',
        {'status': 'succeeded', 'updated_at': now, 'finished_at': now},
        where: 'id=?',
        whereArgs: [taskId],
      );
      await txn.insert('api_task_events', {
        'task_id': taskId,
        'event_type': 'verified_readback',
        'from_state': 'uncertain',
        'to_state': 'succeeded',
        'message': 'Фактическое количество подтверждено чтением',
        'created_at': now,
      });
    });
  }

  Future<int> retryFailed(int taskId, {DateTime Function()? clock}) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    return _database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'api_tasks',
        where: 'id = ? AND status = ?',
        whereArgs: [taskId, 'failed'],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError(
          'Повтор разрешён только для задачи со статусом «Ошибка»',
        );
      }
      final old = rows.single;
      if (old['task_type'] == 'supplyReceipt' ||
          isPhysicalInvoiceTask(old['task_type']) ||
          isInventoryWriteTask(old['task_type']))
        throw StateError('Повторная приёмка доступна только через календарь.');
      final uid = '${old['task_uid']}:manual:$now';
      final sequenceRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(fifo_sequence),0)+1 AS n FROM api_tasks',
      );
      final sequence = sequenceRows.first['n'] as int;
      final newId = await txn.insert('api_tasks', {
        'task_uid': uid,
        'task_type': old['task_type'],
        'logical_queue': old['logical_queue'],
        'status': 'pending',
        'fifo_sequence': sequence,
        'request_json': old['request_json'],
        'attempts_count': 0,
        'created_at': now,
        'updated_at': now,
      });
      final links = await txn.query(
        'journal_api_task_links',
        where: 'task_id = ?',
        whereArgs: [taskId],
      );
      for (final link in links) {
        await txn.insert('journal_api_task_links', {
          'journal_entry_id': link['journal_entry_id'],
          'task_id': newId,
          'relation_type': link['relation_type'],
        });
      }
      await txn.insert('api_task_events', {
        'task_id': taskId,
        'event_type': 'manual_retry_created',
        'to_state': 'failed',
        'message': 'Создана отдельная задача ручного повтора $uid',
        'created_at': now,
      });
      await txn.insert('api_task_events', {
        'task_id': newId,
        'event_type': 'created',
        'to_state': 'pending',
        'message': 'Задача создана вручную после проверки предыдущей ошибки',
        'created_at': now,
      });
      return newId;
    });
  }

  Future<void> resolveUncertain(
    int taskId, {
    required bool confirmedSucceeded,
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    await _database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'api_tasks',
        where: 'id = ? AND status = ?',
        whereArgs: [taskId, 'uncertain'],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('Задача не находится в неопределённом состоянии');
      }
      if (isPhysicalInvoiceTask(rows.single['task_type']) ||
          isInventoryWriteTask(rows.single['task_type']))
        throw StateError(
          'Для накладной используйте точную сверку по внешнему коду.',
        );
      final next = confirmedSucceeded ? 'succeeded' : 'failed';
      await _applyReceipt(txn, rows.single, next, now);
      await txn.update(
        'api_tasks',
        {'status': next, 'finished_at': now, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [taskId],
      );
      await txn.insert('api_task_events', {
        'task_id': taskId,
        'event_type': 'manual_resolution',
        'from_state': 'uncertain',
        'to_state': next,
        'message': confirmedSucceeded
            ? 'Пользователь подтвердил выполнение во внешней системе'
            : 'Пользователь подтвердил отсутствие выполнения; автоматический повтор не запускался',
        'created_at': now,
      });
    });
  }

  Future<int> cancelPending({
    String? logicalQueue,
    DateTime Function()? clock,
  }) async {
    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final db = await _db;
    return _database.runTransaction(db, (txn) async {
      final where = logicalQueue == null
          ? "status IN ('pending','retry_wait')"
          : "status IN ('pending','retry_wait') AND logical_queue = ?";
      final rows = await txn.query(
        'api_tasks',
        columns: ['id', 'task_uid', 'task_type'],
        where: where,
        whereArgs: logicalQueue == null ? null : [logicalQueue],
      );
      for (final row in rows) {
        await _applyReceipt(txn, row, 'cancelled', now);
        await txn.update(
          'api_tasks',
          {'status': 'cancelled', 'finished_at': now, 'updated_at': now},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        await txn.insert('api_task_events', {
          'task_id': row['id'],
          'event_type': 'cancelled',
          'to_state': 'cancelled',
          'message': 'Ожидающая задача отменена пользователем',
          'created_at': now,
        });
      }
      return rows.length;
    });
  }

  Future<int> deleteAllTasks() async {
    final db = await _db;
    return _database.runTransaction(db, (txn) async {
      final live = await txn.rawQuery(
        "SELECT 1 FROM api_tasks WHERE task_type='supplyReceipt' AND status IN ('pending','running','retry_wait','uncertain') LIMIT 1",
      );
      if (live.isNotEmpty)
        throw StateError(
          'Сначала завершите приёмки или подтвердите их результат в менеджере API.',
        );
      if ((await txn.rawQuery(
        "SELECT 1 FROM supplier_invoice_steps WHERE state NOT IN ('succeeded','abandoned') LIMIT 1",
      )).isNotEmpty)
        throw StateError('Нельзя удалить очередь незавершённой накладной.');
      if ((await txn.rawQuery(
            "SELECT 1 FROM inventory_sessions WHERE status IN ('syncing','sync_failed') LIMIT 1",
          )).isNotEmpty ||
          (await txn.rawQuery(
            "SELECT 1 FROM api_tasks WHERE task_type='inventory_position_update' AND status IN ('pending','running','retry_wait','uncertain') LIMIT 1",
          )).isNotEmpty) {
        throw StateError('Сначала завершите сверку инвентаризации.');
      }
      final countRows = await txn.rawQuery(
        'SELECT COUNT(*) AS count FROM api_tasks',
      );
      final count = countRows.single['count'] as int;
      await txn.delete('api_tasks');
      return count;
    });
  }

  ApiTask _fromRow(Map<String, Object?> row, {bool includeResponse = true}) {
    final requestJson = row['request_json'] as String?;
    final request = requestJson == null
        ? <String, Object?>{}
        : jsonDecode(requestJson) as Map;
    final responseJson = includeResponse
        ? row['response_json'] as String?
        : null;
    final response = responseJson == null
        ? null
        : jsonDecode(responseJson) as Map;
    return ApiTask(
      id: row['id'] as int,
      uid: row['task_uid'] as String,
      type: row['task_type'] as String,
      logicalQueue: row['logical_queue'] as String,
      status: ApiTask.parseStatus(row['status'] as String),
      fifoSequence: row['fifo_sequence'] as int,
      request: Map<String, Object?>.from(request),
      response: response == null ? null : Map<String, Object?>.from(response),
      attemptsCount: row['attempts_count'] as int,
      nextAttemptAt: _date(row['next_attempt_at']),
      startedAt: _date(row['started_at']),
      finishedAt: _date(row['finished_at']),
      createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
    );
  }

  DateTime? _date(Object? value) =>
      value == null ? null : DateTime.fromMillisecondsSinceEpoch(value as int);

  Map<String, Object?> _redactMap(Map<String, Object?> source) {
    const secretKeys = {
      'authorization',
      'access_token',
      'accesstoken',
      'token',
      'password',
      'secret',
    };
    final result = <String, Object?>{};
    for (final entry in source.entries) {
      final key = entry.key.toLowerCase().replaceAll(RegExp(r'[-\s]'), '_');
      if (secretKeys.contains(key) ||
          key.replaceAll('_', '').contains('token') ||
          key.contains('password') ||
          key.contains('secret')) {
        continue;
      }
      final value = entry.value;
      if (value is Map) {
        result[entry.key] = _redactMap(Map<String, Object?>.from(value));
      } else if (value is List) {
        result[entry.key] = value.map(_redactValue).toList();
      } else {
        result[entry.key] = _redactValue(value);
      }
    }
    return result;
  }

  Future<void> _trimWarehouseLog(sqflite.Transaction txn) async {
    await txn.rawDelete(
      '''DELETE FROM warehouse_log WHERE id NOT IN
      (SELECT id FROM warehouse_log ORDER BY timestamp DESC, id DESC LIMIT 500)''',
    );
  }

  Object? _redactValue(Object? value) {
    if (value is Map) return _redactMap(Map<String, Object?>.from(value));
    if (value is List) return value.map(_redactValue).toList();
    if (value is String) return _safeText(value);
    return value;
  }

  String? _safeCode(String? value) =>
      value != null && RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(value)
      ? value
      : null;

  String? _safeResponseJson(
    ApiTaskStatus status,
    Map<String, Object?>? response,
  ) {
    if (status == ApiTaskStatus.succeeded || response == null) return null;
    final encoded = jsonEncode(_redactMap(response));
    if (encoded.length <= 2000) return encoded;
    return jsonEncode({
      'truncated': true,
      'excerpt': encoded.substring(0, 1500),
    });
  }

  String _safeText(String value) {
    final safe = value
        .replaceAllMapped(
          RegExp(r'(bearer\s+)[A-Za-z0-9._~+/=-]+', caseSensitive: false),
          (match) => '${match[1]}[СКРЫТО]',
        )
        .replaceAllMapped(
          RegExp(
            r'((?:(?:access|api)[-_ ]?)?token\s*[:=]\s*)[^\s,;]+',
            caseSensitive: false,
          ),
          (match) => '${match[1]}[СКРЫТО]',
        )
        .replaceAllMapped(
          RegExp(
            r'((?:password|secret)\s*[:=]\s*)[^\s,;]+',
            caseSensitive: false,
          ),
          (match) => '${match[1]}[СКРЫТО]',
        );
    return safe.length > 2000 ? safe.substring(0, 2000) : safe;
  }

  String _eventMessage(ApiTaskStatus status, int attempt) => switch (status) {
    ApiTaskStatus.retryWait =>
      'Временная ошибка; задача ожидает повторной попытки после попытки $attempt',
    ApiTaskStatus.succeeded => 'Задача успешно выполнена',
    ApiTaskStatus.failed => 'Задача завершилась ошибкой',
    ApiTaskStatus.uncertain =>
      'Результат не подтверждён; автоматический повтор запрещён',
    ApiTaskStatus.cancelled => 'Задача отменена',
    ApiTaskStatus.pending => 'Задача ожидает отправки',
    ApiTaskStatus.running => 'Задача выполняется',
  };
}
