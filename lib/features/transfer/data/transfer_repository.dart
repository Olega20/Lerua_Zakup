import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../warehouse_journal/data/warehouse_journal_repository.dart';
import '../../warehouse_journal/data/business_operation_deletion.dart';

/// Local lifecycle and immutable snapshots for transfer drafts and records.
class TransferRepository {
  TransferRepository({required this.database, this.warehouseJournal});

  final AppDatabase database;
  final WarehouseJournalRepository? warehouseJournal;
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

  Future<Map<String, Object?>?> operation(int operationId) async {
    final rows = await (await _db).query(
      'business_operations',
      where: "id=? AND operation_type='transfer'",
      whereArgs: [operationId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<List<Map<String, Object?>>> lines(int operationId) async {
    return (await _db).query(
      'business_operation_lines',
      where: 'operation_id = ?',
      whereArgs: [operationId],
      orderBy: 'id',
    );
  }

  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> productIds,
  ) async {
    final ids = productIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final db = await _db;
    final result = <Map<String, Object?>>[];
    for (var offset = 0; offset < ids.length; offset += 800) {
      final batch = ids.skip(offset).take(800).toList();
      final placeholders = List.filled(batch.length, '?').join(',');
      result.addAll(
        await db.rawQuery('''
          SELECT psa.product_id,
                 w.name AS warehouse_name,
                 sl.name AS location_name,
                 pws.stock
          FROM product_storage_assignments psa
          JOIN warehouses w ON w.id=psa.warehouse_id
          JOIN storage_locations sl
            ON sl.id=psa.storage_location_id AND sl.is_active=1
          LEFT JOIN product_warehouse_stock pws
            ON pws.product_id=psa.product_id
           AND pws.warehouse_moysklad_id=w.moysklad_id
          WHERE psa.product_id IN ($placeholders)
          ORDER BY psa.product_id,w.name COLLATE NOCASE,
                   sl.sort_order,sl.name COLLATE NOCASE
        ''', batch),
      );
    }
    return result;
  }

  Future<List<Map<String, Object?>>> organizations() async {
    return (await _db).query(
      'organizations',
      where: 'is_present=1 AND is_archived=0',
      orderBy: 'name COLLATE NOCASE',
    );
  }

  Future<List<Map<String, Object?>>> warehouses() async {
    return (await _db).query(
      'warehouses',
      where: 'is_present=1 AND is_archived=0',
      orderBy: 'name COLLATE NOCASE',
    );
  }

  Future<int> createDraft({
    required int destinationWarehouseId,
    required String organizationMoyskladId,
    required String organizationName,
  }) async {
    try {
      final db = await _db;
      final destinationRows = await db.query(
        'warehouses',
        where: 'id=? AND is_present=1 AND is_archived=0',
        whereArgs: [destinationWarehouseId],
        limit: 1,
      );
      if (destinationRows.isEmpty) {
        throw StateError('Склад назначения не найден или недоступен.');
      }
      final destination = destinationRows.first;
      final nowDate = DateTime.now();
      final dateText =
          '${nowDate.year.toString().padLeft(4, '0')}-${nowDate.month.toString().padLeft(2, '0')}-${nowDate.day.toString().padLeft(2, '0')}';
      final now = nowDate.millisecondsSinceEpoch;
      final operationUid = 'transfer-${nowDate.microsecondsSinceEpoch}';

      return await database.runTransaction(db, (txn) async {
        final existingDrafts = await txn.query(
          'business_operations',
          columns: ['id'],
          where: "operation_type='transfer' AND business_status='draft'",
        );
        if (existingDrafts.length >= 3) {
          throw StateError('Можно иметь не более трёх черновиков перемещения.');
        }

        final products = await txn.rawQuery(
          '''
        SELECT p.id,p.moysklad_id,p.name,p.uom_name,
               CASE WHEN w.id IS NULL THEN NULL ELSE pref.warehouse_id END AS preferred_source_warehouse_id,
               w.name AS preferred_source_warehouse_name
        FROM products p
        LEFT JOIN product_transfer_source_preferences pref
          ON pref.product_id=p.id
        LEFT JOIN warehouses w
          ON w.id=pref.warehouse_id AND w.is_present=1 AND w.is_archived=0 AND w.id != $destinationWarehouseId
        WHERE p.is_transfer=1
          AND p.relevance_status='relevant'
          AND p.is_archived=0 AND p.is_present=1
          AND EXISTS (
            SELECT 1 FROM product_storage_assignments target_assignment
            WHERE target_assignment.product_id=p.id
              AND target_assignment.warehouse_id=?
          )
        ORDER BY p.name COLLATE NOCASE
      ''',
          [destinationWarehouseId],
        );
        if (products.isEmpty) {
          throw StateError('Нет актуальных товаров с маркером «Перемещение».');
        }

        final operationId = await txn.insert('business_operations', {
          'operation_uid': operationUid,
          'operation_type': 'transfer',
          'business_status': 'draft',
          'organization_moysklad_id_snapshot': organizationMoyskladId,
          'organization_name_snapshot': organizationName,
          'payload_json': jsonEncode({
            'name': '',
            'destination_warehouse_id': destinationWarehouseId,
            'destination_warehouse_moysklad_id': destination['moysklad_id'],
            'destination_warehouse_name': destination['name'],
          }),
          'calendar_date': dateText,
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
            'warehouse_id': product['preferred_source_warehouse_id'],
            'warehouse_name_snapshot':
                product['preferred_source_warehouse_name'],
            'storage_location_id': null,
            'storage_location_name_snapshot': null,
            'supplier_id': null,
            'supplier_name_snapshot': null,
          });
        }
        return operationId;
      });
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure(
          'Создание черновика перемещения',
          error,
        );
      }
      rethrow;
    }
  }

  Future<void> updateSourceWarehouse({
    required int operationId,
    required int lineId,
    required int productId,
    required int warehouseId,
  }) async {
    try {
      final db = await _db;
      await database.runTransaction(db, (txn) async {
        final warehouses = await txn.query(
          'warehouses',
          where: 'id=? AND is_present=1 AND is_archived=0',
          whereArgs: [warehouseId],
          limit: 1,
        );
        if (warehouses.isEmpty) {
          throw StateError('Склад-источник не найден или недоступен.');
        }
        final operation = await txn.query(
          'business_operations',
          columns: ['id', 'payload_json'],
          where: "id=? AND operation_type='transfer' AND business_status IN ('draft','completed')",
          whereArgs: [operationId],
          limit: 1,
        );
        if (operation.isEmpty) throw StateError('Перемещение не найдено.');
        final payload = jsonDecode(
          operation.first['payload_json'] as String,
        ) as Map<String, dynamic>;
        if (payload['destination_warehouse_id'] == warehouseId) {
          throw StateError(
            'Склад-источник не может совпадать со складом назначения.',
          );
        }
        final changed = await txn.update(
          'business_operation_lines',
          {
            'warehouse_id': warehouseId,
            'warehouse_name_snapshot': warehouses.first['name'],
            'storage_location_id': null,
            'storage_location_name_snapshot': null,
          },
          where: 'id=? AND operation_id=? AND product_id=?',
          whereArgs: [lineId, operationId, productId],
        );
        if (changed != 1) throw StateError('Позиция перемещения не найдена.');
        await txn.insert('product_transfer_source_preferences', {
          'product_id': productId,
          'warehouse_id': warehouseId,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.update(
          'business_operations',
          {'updated_at': DateTime.now().millisecondsSinceEpoch},
          where: 'id=?',
          whereArgs: [operationId],
        );
      });
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure(
          'Изменение склада-источника перемещения',
          error,
        );
      }
      rethrow;
    }
  }

  Future<void> updateQuantity({
    required int operationId,
    required int lineId,
    required double quantity,
    double? displayQuantity,
    String? displayUomName,
    int? customUnitId,
    double? conversionFactor,
  }) async {
    try {
      if (!quantity.isFinite || quantity < 0) {
        throw ArgumentError.value(quantity, 'quantity');
      }
      final db = await _db;
      await database.runTransaction(db, (txn) async {
        final operations = await txn.query(
          'business_operations',
          columns: ['id'],
          where: "id = ? AND operation_type = 'transfer' AND business_status IN ('draft', 'completed')",
          whereArgs: [operationId],
          limit: 1,
        );
        if (operations.isEmpty) {
          throw StateError('Черновик перемещения не найден или уже завершён.');
        }
        final changed = await txn.update(
          'business_operation_lines',
          {
            'quantity': quantity,
            'display_quantity': displayQuantity ?? quantity,
            'display_uom_name_snapshot': displayUomName,
            'custom_unit_id_snapshot': customUnitId,
            'conversion_factor_snapshot': conversionFactor ?? 1,
          },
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
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure(
          'Изменение количества перемещения',
          error,
        );
      }
      rethrow;
    }
  }

  /// Only configured additional units for the current local draft, read once.
  Future<List<Map<String, Object?>>> voiceDraftUnits(int operationId) async =>
      (await _db).rawQuery(
        "SELECT DISTINCT pcu.product_id, cu.id, cu.name, pcu.base_quantity FROM business_operation_lines l JOIN business_operations o ON o.id=l.operation_id JOIN product_custom_units pcu ON pcu.product_id=l.product_id JOIN custom_units cu ON cu.id=pcu.custom_unit_id WHERE o.id=? AND o.operation_type='transfer' AND o.business_status='draft'",
        [operationId],
      );

  /// Voice changes are atomic, and limited to a draft with the exact selected
  /// source/destination and existing unit conversion. No source or status edits.
  Future<void> updateVoiceDraftQuantities({
    required int operationId,
    required int destinationWarehouseId,
    required List<
      ({
        int lineId,
        int sourceWarehouseId,
        double quantity,
        double displayQuantity,
        String displayUomName,
        int? customUnitId,
        double conversionFactor,
      })
    >
    values,
    required bool Function() stillValid,
  }) async {
    final db = await _db;
    await database.runTransaction(db, (txn) async {
      if (!stillValid()) throw StateError('Команда отменена.');
      final operations = await txn.query(
        'business_operations',
        where: "id=? AND operation_type='transfer' AND business_status='draft'",
        whereArgs: [operationId],
        limit: 1,
      );
      if (operations.isEmpty)
        throw StateError('Изменять можно только черновик перемещения.');
      final payload = jsonDecode(
        operations.single['payload_json'] as String,
      ) as Map<String, dynamic>;
      if (payload['destination_warehouse_id'] != destinationWarehouseId)
        throw StateError('Склад назначения изменился.');
      final seen = <int>{};
      for (final value in values) {
        if (!stillValid()) throw StateError('Команда отменена.');
        if (!seen.add(value.lineId) ||
            !value.quantity.isFinite ||
            value.quantity < 0 ||
            !value.displayQuantity.isFinite ||
            value.displayQuantity < 0 ||
            !value.conversionFactor.isFinite ||
            value.conversionFactor <= 0 ||
            value.quantity != value.displayQuantity * value.conversionFactor ||
            value.sourceWarehouseId == destinationWarehouseId)
          throw StateError('Некорректное количество или склад.');
        final rows = await txn.query(
          'business_operation_lines',
          where: 'id=? AND operation_id=? AND warehouse_id=?',
          whereArgs: [value.lineId, operationId, value.sourceWarehouseId],
        );
        if (rows.length != 1)
          throw StateError('Склад-источник или товар изменился.');
        final row = rows.single;
        if (value.customUnitId != null) {
          final units = await txn.rawQuery(
            'SELECT cu.name, pcu.base_quantity FROM product_custom_units pcu JOIN custom_units cu ON cu.id=pcu.custom_unit_id WHERE pcu.product_id=? AND pcu.custom_unit_id=?',
            [row['product_id'], value.customUnitId],
          );
          if (units.length != 1 ||
              units.single['name'] != value.displayUomName ||
              units.single['base_quantity'] != value.conversionFactor)
            throw StateError('Единица товара изменилась.');
        } else if (row['uom_name_snapshot'] != value.displayUomName ||
            value.conversionFactor != 1) {
          throw StateError('Базовая единица товара изменилась.');
        }
        if (!stillValid()) throw StateError('Команда отменена.');
        await txn.update(
          'business_operation_lines',
          {
            'quantity': value.quantity,
            'display_quantity': value.displayQuantity,
            'display_uom_name_snapshot': value.displayUomName,
            'custom_unit_id_snapshot': value.customUnitId,
            'conversion_factor_snapshot': value.conversionFactor,
          },
          where: 'id=? AND operation_id=?',
          whereArgs: [value.lineId, operationId],
        );
      }
      if (!stillValid()) throw StateError('Команда отменена.');
      await txn.update(
        'business_operations',
        {'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id=?',
        whereArgs: [operationId],
      );
      if (!stillValid()) throw StateError('Команда отменена.');
    });
  }

  Future<void> completeDraft(int operationId) async {
    final journal = warehouseJournal;
    if (journal != null) {
      await journal.completeOperation(
        operationId: operationId,
        operationType: 'transfer',
        summary: 'Перемещение',
      );
      return;
    }
    final db = await _db;
    final changed = await db.update(
      'business_operations',
      {
        'business_status': 'completed',
        'calendar_date': completionDate('transfer', DateTime.now()),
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
    try {
      await deleteBusinessOperation(
        database: database,
        operationId: operationId,
        operationType: 'transfer',
        notFoundMessage: 'Перемещение не найдено или его нельзя удалить.',
      );
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure('Удаление transfer', error);
      }
      rethrow;
    }
  }
}
