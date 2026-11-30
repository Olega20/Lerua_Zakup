import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';

/// Local lifecycle and immutable snapshots for transfer drafts and records.
class TransferRepository {
  TransferRepository({required this.database});

  final AppDatabase database;
  Future<Database> get _db => database.database;

  Future<List<Map<String, Object?>>> drafts() async {
    return (await _db).query(
      'business_operations',
      where: "operation_type = 'transfer' AND business_status = 'draft'",
      orderBy: 'updated_at DESC, id DESC',
    );
  }

  Future<List<Map<String, Object?>>> completedTransfers() async {
    return (await _db).query(
      'business_operations',
      where: "operation_type = 'transfer' AND business_status = 'completed'",
      orderBy: 'updated_at DESC, id DESC',
    );
  }

  Future<List<Map<String, Object?>>> lines(int operationId) async {
    return (await _db).query(
      'business_operation_lines',
      where: 'operation_id = ?',
      whereArgs: [operationId],
      orderBy: 'id',
    );
  }

  Future<int> createDraft() async {
    final db = await _db;
    final now = DateTime.now().millisecondsSinceEpoch;
    final operationUid = 'transfer-${DateTime.now().microsecondsSinceEpoch}';
    return db.transaction((txn) async {
      final drafts = await txn.query(
        'business_operations',
        columns: ['id'],
        where: "operation_type = 'transfer' AND business_status = 'draft'",
      );
      if (drafts.length >= 3) {
        throw StateError('Можно иметь не более трёх черновиков перемещения.');
      }

      final products = await txn.query(
        'products',
        where: "is_transfer = 1 AND relevance_status = 'relevant' AND is_archived = 0 AND is_present = 1",
        orderBy: 'name COLLATE NOCASE',
      );
      if (products.isEmpty) {
        throw StateError(
          'Нет актуальных товаров с маркером «Перемещение». Отметьте нужные товары в справочнике.',
        );
      }

      final operationId = await txn.insert('business_operations', {
        'operation_uid': operationUid,
        'operation_type': 'transfer',
        'business_status': 'draft',
        'payload_json': '{}',
        'created_at': now,
        'updated_at': now,
      });
      for (final product in products) {
        await txn.insert('business_operation_lines', {
          'operation_id': operationId,
          'product_id': product['id'],
          'product_moysklad_id_snapshot': product['moysklad_id'],
          'product_name_snapshot': product['name'],
          'quantity': 0,
          'uom_name_snapshot': product['uom_name'] ?? 'Не указано',
        });
      }
      return operationId;
    });
  }

  Future<void> updateQuantity({
    required int operationId,
    required int lineId,
    required double quantity,
  }) async {
    if (!quantity.isFinite || quantity < 0) {
      throw ArgumentError.value(quantity, 'quantity');
    }
    final db = await _db;
    await db.transaction((txn) async {
      final operations = await txn.query(
        'business_operations',
        columns: ['id'],
        where: "id = ? AND operation_type = 'transfer' AND business_status = 'draft'",
        whereArgs: [operationId],
        limit: 1,
      );
      if (operations.isEmpty) {
        throw StateError('Черновик перемещения не найден или уже завершён.');
      }
      final changed = await txn.update(
        'business_operation_lines',
        {'quantity': quantity},
        where: 'id = ? AND operation_id = ?',
        whereArgs: [lineId, operationId],
      );
      if (changed != 1) throw StateError('Строка перемещения не найдена.');
      await txn.update(
        'business_operations',
        {'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [operationId],
      );
    });
  }

  Future<void> completeDraft(int operationId) async {
    final db = await _db;
    final changed = await db.update(
      'business_operations',
      {
        'business_status': 'completed',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: "id = ? AND operation_type = 'transfer' AND business_status = 'draft'",
      whereArgs: [operationId],
    );
    if (changed != 1) {
      throw StateError('Черновик перемещения не найден или уже завершён.');
    }
  }

  Future<void> deleteTransfer(int operationId) async {
    final db = await _db;
    final changed = await db.delete(
      'business_operations',
      where: "id = ? AND operation_type = 'transfer' AND business_status IN ('draft', 'completed')",
      whereArgs: [operationId],
    );
    if (changed != 1) {
      throw StateError('Перемещение не найдено или его нельзя удалить.');
    }
  }
}
