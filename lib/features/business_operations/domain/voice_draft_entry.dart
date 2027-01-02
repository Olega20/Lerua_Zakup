import '../../../core/storage/app_database.dart';
import '../../../core/voice_data.dart';

/// A local draft-only update, in the same snapshots used by manual input.
/// No supplier/warehouse edits, new units, journal records or external writes.
class VoiceDraftUpdate {
  const VoiceDraftUpdate({
    required this.lineId,
    required this.productName,
    required this.displayQuantity,
    required this.displayUnit,
    required this.factor,
    required this.customUnit,
  });

  final int lineId;
  final String productName;
  final double displayQuantity;
  final String displayUnit;
  final double factor;
  final Map<String, Object?>? customUnit;

  Map<String, Object?> get snapshots => {
    'quantity': displayQuantity * factor,
    'display_quantity': displayQuantity,
    'display_uom_name_snapshot': displayUnit,
    'custom_unit_id_snapshot': customUnit?['id'],
    'conversion_factor_snapshot': factor,
    'custom_uom_name_snapshot': customUnit?['name'],
    // Preserve a deliberate base-unit selection on draft reopen even if
    // the product has a favorite additional unit.
    'use_base_unit_snapshot': customUnit == null ? 1 : 0,
  };

  Map<String, Object?> get visibleValues => {
    ...snapshots,
    '_resolved_custom_unit': customUnit,
    '_resolved_factor': factor,
    '_use_base_unit': customUnit == null,
  };

  String get label =>
      '$productName: ${displayQuantity == displayQuantity.roundToDouble() ? displayQuantity.toInt() : displayQuantity} $displayUnit';
}

class VoiceDraftRejection implements Exception {
  const VoiceDraftRejection(this.message);
  final String message;
  @override
  String toString() => message;
}

void _requireValid(bool Function() stillValid) {
  if (!stillValid()) {
    throw const VoiceDraftRejection('Голосовой ввод отменён.');
  }
}

/// Reads linked units and checks the entire phrase before any quantity update.
/// All updates are committed together, with the operation status and exact line
/// identities checked inside the same local transaction. Manual quantity edits
/// remain in the screen's existing save queue.
Future<List<VoiceDraftUpdate>> applyVoiceDraftEntries({
  required AppDatabase database,
  required int operationId,
  required String operationType,
  required String text,
  required List<Map<String, Object?>> rows,
  required int? currentLineId,
  required bool Function() stillValid,
}) async {
  _requireValid(stillValid);
  final db = await database.database;
  return database.runTransaction(db, (txn) async {
    _requireValid(stillValid);
    final operation = await txn.query(
      'business_operations',
      columns: ['id'],
      where: 'id=? AND operation_type=? AND business_status=?',
      whereArgs: [operationId, operationType, 'draft'],
      limit: 1,
    );
    if (operation.isEmpty) {
      throw const VoiceDraftRejection(
        'Голосовой ввод доступен только в незавершённом черновике.',
      );
    }
    final savedRows = await txn.query(
      'business_operation_lines',
      where: 'operation_id=?',
      whereArgs: [operationId],
    );
    final persisted = {for (final row in savedRows) row['id']: row};
    final unitRows = await txn.rawQuery(
      '''
      SELECT DISTINCT pu.product_id,cu.id,cu.name,pu.base_quantity,pu.is_favorite
      FROM business_operation_lines bol
      JOIN product_custom_units pu ON pu.product_id=bol.product_id
      JOIN custom_units cu ON cu.id=pu.custom_unit_id
      WHERE bol.operation_id=?
    ''',
      [operationId],
    );
    _requireValid(stillValid);
    final names = <String>{
      for (final row in rows)
        if (row['uom_name_snapshot'] is String)
          row['uom_name_snapshot'] as String,
      for (final row in unitRows) row['name'] as String,
    };
    final inputs = parseVoiceLines(text, unitNames: names.toList());
    if (inputs == null || inputs.isEmpty) {
      throw const VoiceDraftRejection(
        'Назовите товар, количество и единицу измерения.',
      );
    }
    final updates = <VoiceDraftUpdate>[];
    final seen = <int>{};
    for (final input in inputs) {
      final currentRows = rows
          .where((row) => row['id'] == currentLineId)
          .toList();
      final candidates = input.product.trim().isEmpty
          ? (currentRows.isEmpty
                ? <Map<String, Object?>>[]
                : matchVoiceRows(
                    VoiceLineInput(
                      product:
                          currentRows.single['product_name_snapshot'] as String,
                      quantity: input.quantity,
                      unit: input.unit,
                      warehouse: input.warehouse,
                      location: input.location,
                      supplier: input.supplier,
                    ),
                    currentRows,
                  ))
          : matchVoiceRows(input, rows);
      if (candidates.isEmpty) {
        throw VoiceDraftRejection(
          'Товар «${input.product}» не найден в выбранных местах хранения.',
        );
      }
      if (candidates.length != 1) {
        final options = candidates
            .take(5)
            .map(
              (r) =>
                  '${r['product_name_snapshot']} (${r['warehouse_name_snapshot'] ?? 'склад не указан'}, ${r['storage_location_name_snapshot'] ?? 'место не указано'})',
            )
            .join('; ');
        throw VoiceDraftRejection('Уточните товар или склад: $options');
      }
      final row = candidates.single;
      final lineId = row['id'] as int;
      final name = row['product_name_snapshot'] as String;
      if (!seen.add(lineId)) {
        throw VoiceDraftRejection(
          '«$name» указан дважды. Назовите одно количество.',
        );
      }
      final actual = persisted[lineId];
      if (actual == null ||
          actual['product_id'] != row['product_id'] ||
          actual['warehouse_id'] != row['warehouse_id'] ||
          actual['storage_location_id'] != row['storage_location_id'] ||
          actual['supplier_id'] != row['supplier_id'] ||
          actual['uom_name_snapshot'] != row['uom_name_snapshot']) {
        throw const VoiceDraftRejection(
          'Состав черновика изменился. Откройте его заново.',
        );
      }
      final base = row['uom_name_snapshot']?.toString() ?? '';
      if (base.isEmpty || base == 'Не указано') {
        throw VoiceDraftRejection('Для «$name» не указана базовая единица.');
      }
      final linked = unitRows
          .where(
            (u) =>
                u['product_id'] == row['product_id'] &&
                (u['base_quantity'] as num).isFinite &&
                (u['base_quantity'] as num) > 0,
          )
          .toList();
      Map<String, Object?>? custom;
      if (input.unit != null) {
        final normalized = normalizeVoiceUnit(input.unit!);
        final matches = linked
            .where((u) => normalizeVoiceUnit(u['name'] as String) == normalized)
            .toList();
        final isBase = normalized == normalizeVoiceUnit(base);
        if (matches.length > 1 || (isBase && matches.isNotEmpty)) {
          throw VoiceDraftRejection(
            'Уточните единицу для «$name»: ${input.unit}.',
          );
        }
        if (!isBase) {
          if (matches.isEmpty) {
            throw VoiceDraftRejection(
              'Единица «${input.unit}» не настроена для «$name».',
            );
          }
          custom = matches.single;
        }
      } else {
        final selected = row['_resolved_custom_unit'] as Map<String, Object?>?;
        if (selected != null && row['_use_base_unit'] != true) {
          final matches = linked
              .where((u) => u['id'] == selected['id'])
              .toList();
          if (matches.length != 1 ||
              (matches.single['base_quantity'] as num).toDouble() !=
                  (selected['base_quantity'] as num).toDouble()) {
            throw VoiceDraftRejection(
              'Единица для «$name» изменилась. Укажите её явно.',
            );
          }
          custom = matches.single;
        }
      }
      final factor = (custom?['base_quantity'] as num?)?.toDouble() ?? 1.0;
      if (!input.quantity.isFinite ||
          input.quantity < 0 ||
          !(input.quantity * factor).isFinite) {
        throw VoiceDraftRejection('Проверьте количество «$name».');
      }
      updates.add(
        VoiceDraftUpdate(
          lineId: lineId,
          productName: name,
          displayQuantity: input.quantity,
          displayUnit: custom?['name'] as String? ?? base,
          factor: factor,
          customUnit: custom,
        ),
      );
    }
    for (final update in updates) {
      _requireValid(stillValid);
      final changed = await txn.update(
        'business_operation_lines',
        update.snapshots,
        where: 'id=? AND operation_id=?',
        whereArgs: [update.lineId, operationId],
      );
      if (changed != 1) {
        throw const VoiceDraftRejection('Строка черновика изменилась.');
      }
    }
    _requireValid(stillValid);
    await txn.update(
      'business_operations',
      {'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id=?',
      whereArgs: [operationId],
    );
    _requireValid(stillValid);
    return updates;
  }, component: 'Голосовой ввод в черновик');
}
