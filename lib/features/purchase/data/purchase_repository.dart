import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../warehouse_journal/data/warehouse_journal_repository.dart';
import '../../warehouse_journal/data/business_operation_deletion.dart';

/// Local lifecycle and immutable snapshots for purchase drafts and records.
class PurchaseRepository {
  PurchaseRepository({required this.database, this.warehouseJournal});

  final AppDatabase database;
  final WarehouseJournalRepository? warehouseJournal;
  Future<Database> get _db => database.database;

  Future<List<Map<String, Object?>>> drafts() async {
    return (await _db).query(
      'business_operations',
      where: "operation_type = 'purchase' AND business_status = 'draft'",
      orderBy: 'updated_at DESC, id DESC',
    );
  }

  Future<List<Map<String, Object?>>> completedPurchases() async {
    return (await _db).query(
      'business_operations',
      where: "operation_type = 'purchase' AND business_status = 'completed'",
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

  Future<int> createDraft({
    required Map<int, Set<int>> selectedLocationsByWarehouse,
  }) => _createDraft(selectedLocationsByWarehouse);

  /// Local draft creation from an explicitly opted-in compound voice command.
  Future<int> createVoiceDraft({
    required Map<int, Set<int>> selectedLocationsByWarehouse,
    required bool Function() stillValid,
  }) => _createDraft(selectedLocationsByWarehouse, stillValid: stillValid);

  Future<int> _createDraft(
    Map<int, Set<int>> selectedLocationsByWarehouse, {
    bool Function()? stillValid,
  }) async {
    void guard() {
      if (stillValid?.call() == false) {
        throw StateError('Голосовой ввод отменён.');
      }
    }

    guard();
    try {
      final db = await _db;
      final nowDate = DateTime.now();
      final calendarDate = DateTime(
        nowDate.year,
        nowDate.month,
        nowDate.day + 0,
      );
      final dateText =
          '${calendarDate.year.toString().padLeft(4, '0')}-${calendarDate.month.toString().padLeft(2, '0')}-${calendarDate.day.toString().padLeft(2, '0')}';
      final now = nowDate.millisecondsSinceEpoch;
      final operationUid = 'purchase-${DateTime.now().microsecondsSinceEpoch}';
      final selectedLocationIds = selectedLocationsByWarehouse.values
          .expand((ids) => ids)
          .toSet()
          .toList();
      if (selectedLocationIds.isEmpty) {
        throw StateError('Выберите хотя бы одно место хранения.');
      }
      return await database.runTransaction(db, (txn) async {
        guard();
        final existingDrafts = await txn.query(
          'business_operations',
          columns: ['id'],
          where: "operation_type = 'purchase' AND business_status = 'draft'",
        );
        if (existingDrafts.length >= 3) {
          throw StateError('Можно иметь не более трёх черновиков закупки.');
        }

        final placeholders = List.filled(
          selectedLocationIds.length,
          '?',
        ).join(',');
        final products = await txn.rawQuery('''
        SELECT p.id,p.moysklad_id,p.name,p.uom_name,
               psa.warehouse_id,w.name AS warehouse_name,
               psa.storage_location_id,sl.name AS storage_location_name,
               s.id AS supplier_id,s.name AS supplier_name
        FROM products p
        JOIN product_storage_assignments psa ON psa.product_id=p.id
        JOIN warehouses w ON w.id=psa.warehouse_id
        JOIN storage_locations sl ON sl.id=psa.storage_location_id
        LEFT JOIN product_supplier_assignments psp ON psp.product_id=p.id
        LEFT JOIN suppliers s ON s.id=psp.supplier_id
        WHERE p.is_purchase=1
          AND p.relevance_status='relevant'
          AND p.is_archived=0 AND p.is_present=1
          AND w.is_present=1 AND w.is_archived=0
          AND sl.is_active=1
          AND psa.storage_location_id IN ($placeholders)
        ORDER BY w.name COLLATE NOCASE,sl.sort_order,sl.name COLLATE NOCASE,p.name COLLATE NOCASE
        ''', selectedLocationIds);
        if (products.isEmpty) {
          throw StateError(
            'В выбранных местах хранения нет актуальных товаров с маркером «Закупка».',
          );
        }

        guard();
        final operationId = await txn.insert('business_operations', {
          'operation_uid': operationUid,
          'operation_type': 'purchase',
          'business_status': 'draft',
          'payload_json': jsonEncode({
            'selected_location_ids': selectedLocationIds,
            'selected_warehouse_ids': selectedLocationsByWarehouse.keys
                .toList(),
          }),
          'calendar_date': dateText,
          'created_at': now,
          'updated_at': now,
        });
        for (final product in products) {
          guard();
          await txn.insert('business_operation_lines', {
            'operation_id': operationId,
            'product_id': product['id'],
            'product_moysklad_id_snapshot': product['moysklad_id'],
            'product_name_snapshot': product['name'],
            'quantity': 0,
            'uom_name_snapshot': product['uom_name'] ?? 'Не указано',
            'warehouse_id': product['warehouse_id'],
            'warehouse_name_snapshot': product['warehouse_name'],
            'storage_location_id': product['storage_location_id'],
            'storage_location_name_snapshot': product['storage_location_name'],
            'supplier_id': product['supplier_id'],
            'supplier_name_snapshot': product['supplier_name'],
          });
        }
        guard();
        return operationId;
      });
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure(
          'Создание черновика закупки',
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
    String? customUnitName,
    bool? useBaseUnit,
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
          where: "id = ? AND operation_type = 'purchase' AND business_status IN ('draft', 'completed')",
          whereArgs: [operationId],
          limit: 1,
        );
        if (operations.isEmpty) {
          throw StateError('Черновик закупки не найден или уже завершён.');
        }
        final values = <String, Object?>{
          'quantity': quantity,
          'display_quantity': displayQuantity ?? quantity,
          'display_uom_name_snapshot': displayUomName,
          'custom_unit_id_snapshot': customUnitId,
          'conversion_factor_snapshot': conversionFactor ?? 1,
        };
        if (customUnitName != null || customUnitId == null) {
          values['custom_uom_name_snapshot'] = customUnitName;
        }
        if (useBaseUnit != null) {
          values['use_base_unit_snapshot'] = useBaseUnit ? 1 : 0;
        }
        final changed = await txn.update(
          'business_operation_lines',
          values,
          where: 'id = ? AND operation_id = ?',
          whereArgs: [lineId, operationId],
        );
        if (changed != 1) throw StateError('Строка закупки не найдена.');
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
          'Изменение количества закупки',
          error,
        );
      }
      rethrow;
    }
  }

  Future<void> completeDraft(int operationId) async {
    final journal = warehouseJournal;
    if (journal != null) {
      await journal.completeOperation(
        operationId: operationId,
        operationType: 'purchase',
        summary: 'Закупка',
      );
      return;
    }
    final db = await _db;
    final changed = await db.update(
      'business_operations',
      {
        'business_status': 'completed',
        'calendar_date': completionDate('purchase', DateTime.now()),
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: "id = ? AND operation_type = 'purchase' AND business_status = 'draft'",
      whereArgs: [operationId],
    );
    if (changed != 1) {
      throw StateError('Черновик закупки не найден или уже завершён.');
    }
  }

  Future<void> deletePurchase(int operationId) async {
    try {
      await deleteBusinessOperation(
        database: database,
        operationId: operationId,
        operationType: 'purchase',
        notFoundMessage: 'Закупка не найдена или её нельзя удалить.',
      );
    } catch (error) {
      if (error is DatabaseException) {
        await warehouseJournal?.recordFailure('Удаление purchase', error);
      }
      rethrow;
    }
  }
}
