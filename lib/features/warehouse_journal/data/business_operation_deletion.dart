import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';

/// Deletes the editable operation while retaining its warehouse-journal record.
/// The operation and its lines are snapshotted before the FK cascade removes
/// them. The journal entry is detached from the operation and receives an
/// explicit deletion event in the same SQLite transaction.
Future<void> deleteBusinessOperation({
  required AppDatabase database,
  required int operationId,
  required String operationType,
  required String notFoundMessage,
}) async {
  await database.runTransaction(
    await database.database,
    (txn) => deleteOperationInTransaction(
      txn,
      operationId,
      operationType: operationType,
      notFoundMessage: notFoundMessage,
    ),
  );
}

Future<void> deleteOperationInTransaction(
  Transaction txn,
  int operationId, {
  String? operationType,
  String notFoundMessage = 'Операция не найдена',
}) async {
  final unresolved = await txn.query(
    'business_operation_lines',
    columns: ['id'],
    where: "operation_id=? AND (receipt_task_uid LIKE 'physical-invoice-%' OR (received_at IS NULL AND (receipt_task_uid IS NOT NULL OR receipt_status='uncertain')))",
    whereArgs: [operationId],
    limit: 1,
  );
  if (unresolved.isNotEmpty)
    throw StateError('Сначала проверьте результат приёмки.');
  final operations = await txn.query(
    'business_operations',
    where: "id = ? AND (? IS NULL OR operation_type = ?) AND business_status IN ('draft', 'completed')",
    whereArgs: [operationId, operationType, operationType],
    limit: 1,
  );
  if (operations.isEmpty) throw StateError(notFoundMessage);

  final operation = operations.single;
  final journalEntries = await txn.query(
    'warehouse_journal_entries',
    where: 'operation_id = ?',
    whereArgs: [operationId],
    orderBy: 'id',
  );

  if (journalEntries.isNotEmpty) {
    final lines = await txn.query(
      'business_operation_lines',
      where: 'operation_id = ?',
      whereArgs: [operationId],
      orderBy: 'id',
    );
    // Supplier request cards are per-operation working rows. Calendar UI
    // aggregates them across purchases, so preserve each row's own status
    // and date in the deleted operation snapshot before the FK cascade.
    final supplierCards = await txn.query(
      'business_operation_supplier_cards',
      where: 'operation_id = ?',
      whereArgs: [operationId],
      orderBy: 'id',
    );
    final now = DateTime.now().millisecondsSinceEpoch;

    // A legacy or manually repaired database can contain more than one
    // journal row for an operation. Detach every row before deleting the
    // operation because the journal FK intentionally uses ON DELETE RESTRICT.
    for (final journal in journalEntries) {
      final journalId = journal['id'] as int;
      Map<String, Object?> previousSnapshot = {};
      final rawSnapshot = journal['snapshot_json'];
      if (rawSnapshot is String && rawSnapshot.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawSnapshot);
          if (decoded is Map<String, dynamic>) {
            previousSnapshot = Map<String, Object?>.from(decoded);
          } else {
            // Preserve valid JSON scalars/arrays too; snapshots are not
            // guaranteed to have been objects in older app versions.
            previousSnapshot = {'legacy_snapshot_value': decoded};
          }
        } on FormatException {
          previousSnapshot = {'legacy_snapshot_raw': rawSnapshot};
        }
      }

      final snapshot = {
        ...previousSnapshot,
        'deleted_operation': operation,
        'deleted_lines': lines,
        'deleted_supplier_cards': supplierCards,
      };
      await txn.update(
        'warehouse_journal_entries',
        {
          'operation_id': null,
          'state': 'deleted',
          'snapshot_json': jsonEncode(snapshot),
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [journalId],
      );
      await txn.insert('warehouse_journal_events', {
        'journal_entry_id': journalId,
        'event_type': 'operation_deleted',
        'from_state': journal['state']?.toString(),
        'to_state': 'deleted',
        'level': 'info',
        'message': 'Операция удалена; снимок операции и её позиций сохранён в Журнале склада.',
        'details_json': jsonEncode({
          'operation_id': operationId,
          'operation_uid': operation['operation_uid'],
          'line_count': lines.length,
        }),
        'created_at': now,
      });
    }
  }

  final changed = await txn.delete(
    'business_operations',
    where: 'id = ?',
    whereArgs: [operationId],
  );
  if (changed != 1) throw StateError(notFoundMessage);
}
