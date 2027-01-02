import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../warehouse_journal/data/warehouse_journal_repository.dart';
import '../../warehouse_journal/data/business_operation_deletion.dart';

// Keep quantity and unit paired, including drafts saved with a placeholder.
const _customName = '''
  COALESCE(
    NULLIF(NULLIF(NULLIF(TRIM(l.custom_uom_name_snapshot), ''), 'Ед.'), 'Ед'),
    NULLIF(NULLIF(NULLIF(TRIM(cu.name), ''), 'Ед.'), 'Ед'),
    CASE WHEN l.display_uom_name_snapshot != l.uom_name_snapshot
      AND TRIM(l.display_uom_name_snapshot) NOT IN ('', 'Ед.', 'Ед')
      THEN l.display_uom_name_snapshot END
  )
''';

const _calendarAmounts =
    '''
  CASE
    WHEN l.custom_unit_id_snapshot IS NOT NULL AND $_customName IS NULL
      THEN l.quantity
    WHEN l.use_base_unit_snapshot=1 OR
         (l.custom_unit_id_snapshot IS NOT NULL AND
          l.display_uom_name_snapshot=l.uom_name_snapshot)
      THEN l.quantity / CASE WHEN l.conversion_factor_snapshot > 0
        THEN l.conversion_factor_snapshot ELSE 1 END
    ELSE COALESCE(l.display_quantity,
      l.quantity / CASE WHEN l.conversion_factor_snapshot > 0
        THEN l.conversion_factor_snapshot ELSE 1 END)
  END AS calendar_quantity,
  COALESCE($_customName, l.uom_name_snapshot) AS calendar_uom_name_snapshot
''';

/// Stable identity shared by source-operation clones in one paper invoice.
String? physicalInvoiceGroupId(String? operationUid) => operationUid == null
    ? null
    : RegExp(r'^calendar-split-invoice-(\d+)-\d+$')
          .firstMatch(operationUid)
          ?.group(1);

const _unprotectedLine =
    "received_at IS NULL AND receipt_status='not_accepted' AND receipt_task_uid IS NULL AND receipt_moysklad_id IS NULL";

bool _protectedRequestLine(Map<String, Object?> line) =>
    line['received_at'] != null ||
    line['receipt_status'] != 'not_accepted' ||
    line['receipt_task_uid'] != null ||
    line['receipt_moysklad_id'] != null;

bool _sameQuantity(double a, double b) =>
    (a - b).abs() <= 1e-10 * (a.abs() > b.abs() ? a.abs() : b.abs());

bool _isSqliteBusy(Object error) {
  final message = error.toString().toUpperCase();
  return message.contains('SQLITE_BUSY') ||
      message.contains('DATABASE IS LOCKED') ||
      message.contains('CODE 5');
}

class CalendarRepository {
  CalendarRepository({required this.database, this.warehouseJournal});

  final AppDatabase database;
  final WarehouseJournalRepository? warehouseJournal;

  Future<T> _guard<T>(String component, Future<T> Function() action) async {
    try {
      return await action();
    } catch (error) {
      if (error is DatabaseException && !_isSqliteBusy(error)) {
        // A diagnostic write must never make an already locked database even
        // busier or replace the original exception.
        try {
          await warehouseJournal?.recordFailure(component, error);
        } catch (_) {
          // Preserve the operation's original failure.
        }
      }
      rethrow;
    }
  }

  Future<void> _ensureSupplierCards(Database db, String dateKey) async {
    // Most calendar opens are reads. Avoid starting a write transaction at all
    // when cards for this date have already been materialized.
    final missingCards = await db.rawQuery(
      '''
      SELECT 1
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      LEFT JOIN business_operation_supplier_cards c
        ON c.operation_id=o.id AND c.supplier_id=l.supplier_id
      WHERE o.business_status='completed'
        AND l.supplier_id IS NOT NULL
        AND l.quantity > 0
        AND (o.calendar_date=? OR
             (o.calendar_date IS NULL AND DATE('now','localtime')=?))
        AND c.id IS NULL
      LIMIT 1
      ''',
      [dateKey, dateKey],
    );
    if (missingCards.isEmpty) return;

    const sql = '''
      INSERT OR IGNORE INTO business_operation_supplier_cards
        (operation_id,supplier_id,calendar_date,request_status)
      SELECT DISTINCT o.id,l.supplier_id,COALESCE(o.calendar_date,DATE('now','localtime')),
        'not_sent'
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      WHERE o.business_status='completed'
        AND l.supplier_id IS NOT NULL
        AND l.quantity > 0
        AND (o.calendar_date=? OR
             (o.calendar_date IS NULL AND DATE('now','localtime')=?))
      ''';
    // Keep the insert atomic. Multiple calendar loads may ask for the same
    // date concurrently, so a conflict is expected and harmless.
    await database.runTransaction(
      db,
      (txn) => txn.execute(sql, [dateKey, dateKey]),
      component: 'Calendar: materialize supplier cards',
    );
  }

  /// Local dashboard reads actual stored dates without materializing cards or
  /// rolling overdue requests forward. The calendar retains that behavior.
  Future<List<Map<String, Object?>>> homeDashboardRows(DateTime date) async {
    final db = await database.database;
    return db.rawQuery(
      '''
      WITH rows AS (
        SELECT l.id AS line_id,o.id AS operation_id,o.operation_uid,o.operation_type,
          l.supplier_id,l.received_at,l.receipt_status,l.quantity,
          p.purchase_price AS purchase_price_snapshot,
          COALESCE(NULLIF(TRIM(pm.name),''),CASE WHEN o.supplier_id=l.supplier_id THEN NULLIF(TRIM(o.payment_method_name_snapshot),'') END) AS payment_method_name,
          CASE WHEN l.received_at IS NOT NULL THEN date(l.received_at/1000,'unixepoch','localtime')
            ELSE COALESCE(c.calendar_date,o.calendar_date,?) END AS effective_date
        FROM business_operations o JOIN business_operation_lines l ON l.operation_id=o.id
        LEFT JOIN business_operation_supplier_cards c ON c.operation_id=o.id AND c.supplier_id=l.supplier_id
        LEFT JOIN products p ON p.id=l.product_id
        LEFT JOIN suppliers s ON s.id=l.supplier_id
        LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
        WHERE o.business_status='completed' AND o.operation_type IN ('purchase','order') AND l.quantity>0
      ), next_date AS (SELECT MIN(effective_date) AS day FROM rows WHERE effective_date>? AND received_at IS NULL)
      SELECT * FROM rows WHERE effective_date=? OR effective_date=(SELECT day FROM next_date)
    ''',
      [_dateKey(DateTime.now()), _dateKey(date), _dateKey(date)],
    );
  }

  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) {
    return _guard('Загрузка календаря', () async {
      final db = await database.database;
      final dateKey = _dateKey(date);
      final todayKey = _dateKey(DateTime.now());
      // Roll overdue work forward only when opening today's calendar.
      // Browsing historical dates must remain read-only.
      if (dateKey == todayKey) {
        const overdue = """calendar_date < ? AND EXISTS (
 SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id
 AND l.supplier_id=business_operation_supplier_cards.supplier_id AND l.quantity>0 AND l.received_at IS NULL)""";
        if ((await db.query(
          'business_operation_supplier_cards',
          columns: ['id'],
          where: overdue,
          whereArgs: [todayKey],
          limit: 1,
        )).isNotEmpty) {
          await database.runTransaction(db, (txn) async {
            final candidates = await txn.rawQuery(
              '''SELECT c.*,o.operation_uid FROM business_operation_supplier_cards c
              JOIN business_operations o ON o.id=c.operation_id WHERE c.calendar_date<? AND EXISTS (
              SELECT 1 FROM business_operation_lines l WHERE l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id AND l.quantity>0 AND l.received_at IS NULL)''',
              [todayKey],
            );
            final visited = <int>{};
            for (final candidate in candidates) {
              if (visited.contains(candidate['id'])) continue;
              final physical =
                  physicalInvoiceGroupId(
                    candidate['operation_uid']?.toString(),
                  ) !=
                  null;
              final group = physical
                  ? await _cardsForGroup(txn, candidate)
                  : [candidate];
              visited.addAll(group.map((c) => c['id'] as int));
              var blocked = false;
              for (final card in group) {
                final locked = await txn.query(
                  'business_operation_lines',
                  columns: ['id'],
                  where:
                      "operation_id=? AND supplier_id=? AND ${physical ? '' : 'received_at IS NULL AND '}(receipt_task_uid IS NOT NULL OR receipt_moysklad_id IS NOT NULL OR receipt_status!='not_accepted'${physical ? ' OR received_at IS NOT NULL' : ''})",
                  whereArgs: [card['operation_id'], card['supplier_id']],
                  limit: 1,
                );
                if (locked.isNotEmpty) {
                  blocked = true;
                  break;
                }
              }
              if (blocked) continue;
              for (final card in group) {
                await txn.update(
                  'business_operation_supplier_cards',
                  {'calendar_date': todayKey},
                  where: 'id=? AND calendar_date<?',
                  whereArgs: [card['id'], todayKey],
                );
              }
            }
          }, component: 'Calendar: move pending cards');
        }
      }
      await _ensureSupplierCards(db, dateKey);
      return await db.rawQuery(
        '''
      SELECT o.id AS operation_id,o.operation_uid,o.operation_type,o.calendar_date,l.received_at,
             c.id AS supplier_card_id,c.calendar_date AS supplier_calendar_date,
             c.request_status,
             l.id AS line_id,l.quantity,l.storage_location_name_snapshot,
             l.storage_location_id,l.display_quantity,l.display_uom_name_snapshot,l.custom_unit_id_snapshot,l.use_base_unit_snapshot,
             o.payment_method_id_snapshot,o.payment_method_name_snapshot,
 l.receipt_status,l.receipt_moysklad_id,l.receipt_quantity,l.receipt_amount,l.receipt_use_base_unit,l.uom_name_snapshot,l.custom_uom_name_snapshot,l.product_id,l.product_moysklad_id_snapshot,
             l.product_name_snapshot,p.name AS product_name,l.conversion_factor_snapshot,l.receipt_task_uid,
             p.kind AS product_kind_snapshot,p.purchase_price AS purchase_price_snapshot,
             w.moysklad_id AS warehouse_moysklad_id_snapshot,
             $_calendarAmounts,
             l.supplier_id,l.supplier_name_snapshot,s.name AS supplier_name,
             l.warehouse_id,l.warehouse_name_snapshot,
             s.phone AS supplier_phone,s.preferred_contact_method,
             s.moysklad_id AS supplier_moysklad_id,
             s.include_request_organization,s.include_request_warehouse,
             o.organization_moysklad_id_snapshot,pm.name AS payment_method_name,
             org.moysklad_id AS organization_moysklad_id,org.name AS organization_name,
             o.payload_json AS operation_payload_json
      FROM business_operation_supplier_cards c
      JOIN business_operations o ON o.id=c.operation_id
      JOIN business_operation_lines l
        ON l.operation_id=o.id AND l.supplier_id=c.supplier_id AND l.quantity > 0
      LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
      LEFT JOIN products p ON p.id=l.product_id
      LEFT JOIN warehouses w ON w.id=l.warehouse_id
      LEFT JOIN suppliers s ON s.id=c.supplier_id
      LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
      LEFT JOIN organizations org ON org.id=pm.organization_id
      WHERE o.business_status='completed' AND
 CASE WHEN l.received_at IS NULL THEN c.calendar_date
 ELSE date(l.received_at/1000,'unixepoch','localtime') END=?

      UNION ALL

      SELECT o.id AS operation_id,o.operation_uid,o.operation_type,o.calendar_date,l.received_at,
             NULL AS supplier_card_id,o.calendar_date AS supplier_calendar_date,
             NULL AS request_status,
             l.id AS line_id,l.quantity,l.storage_location_name_snapshot,
             l.storage_location_id,l.display_quantity,l.display_uom_name_snapshot,l.custom_unit_id_snapshot,l.use_base_unit_snapshot,
             o.payment_method_id_snapshot,o.payment_method_name_snapshot,
 l.receipt_status,l.receipt_moysklad_id,l.receipt_quantity,l.receipt_amount,l.receipt_use_base_unit,l.uom_name_snapshot,l.custom_uom_name_snapshot,l.product_id,l.product_moysklad_id_snapshot,
             l.product_name_snapshot,p.name AS product_name,l.conversion_factor_snapshot,l.receipt_task_uid,
             p.kind AS product_kind_snapshot,p.purchase_price AS purchase_price_snapshot,
             w.moysklad_id AS warehouse_moysklad_id_snapshot,
             $_calendarAmounts,
             NULL AS supplier_id,NULL AS supplier_name_snapshot,NULL AS supplier_name,
             l.warehouse_id,l.warehouse_name_snapshot,
             NULL AS supplier_phone,NULL AS preferred_contact_method,
             NULL AS supplier_moysklad_id,
             NULL AS include_request_organization,NULL AS include_request_warehouse,
             o.organization_moysklad_id_snapshot,NULL AS payment_method_name,
             NULL AS organization_moysklad_id,
             o.organization_name_snapshot AS organization_name,
             o.payload_json AS operation_payload_json
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
      LEFT JOIN products p ON p.id=l.product_id
      LEFT JOIN warehouses w ON w.id=l.warehouse_id
      WHERE o.business_status='completed'
        AND o.operation_type='transfer'
        AND o.calendar_date=?
        AND l.quantity > 0

      UNION ALL

      SELECT o.id AS operation_id,o.operation_uid,o.operation_type,o.calendar_date,l.received_at,
             NULL AS supplier_card_id,o.calendar_date AS supplier_calendar_date,
             NULL AS request_status,
             l.id AS line_id,l.quantity,l.storage_location_name_snapshot,
             l.storage_location_id,l.display_quantity,l.display_uom_name_snapshot,l.custom_unit_id_snapshot,l.use_base_unit_snapshot,
             o.payment_method_id_snapshot,o.payment_method_name_snapshot,
 l.receipt_status,l.receipt_moysklad_id,l.receipt_quantity,l.receipt_amount,l.receipt_use_base_unit,l.uom_name_snapshot,l.custom_uom_name_snapshot,l.product_id,l.product_moysklad_id_snapshot,
             l.product_name_snapshot,p.name AS product_name,l.conversion_factor_snapshot,l.receipt_task_uid,
             p.kind AS product_kind_snapshot,p.purchase_price AS purchase_price_snapshot,
             w.moysklad_id AS warehouse_moysklad_id_snapshot,
             $_calendarAmounts,
             NULL AS supplier_id,l.supplier_name_snapshot,NULL AS supplier_name,
             l.warehouse_id,l.warehouse_name_snapshot,
             NULL AS supplier_phone,NULL AS preferred_contact_method,
             NULL AS supplier_moysklad_id,
             NULL AS include_request_organization,NULL AS include_request_warehouse,
             o.organization_moysklad_id_snapshot,NULL AS payment_method_name,
             NULL AS organization_moysklad_id,
             o.organization_name_snapshot AS organization_name,
             o.payload_json AS operation_payload_json
      FROM business_operations o
      JOIN business_operation_lines l ON l.operation_id=o.id
      LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
      LEFT JOIN products p ON p.id=l.product_id
      LEFT JOIN warehouses w ON w.id=l.warehouse_id
      WHERE o.business_status='completed'
        AND o.operation_type IN ('purchase','order')
        AND l.supplier_id IS NULL
        AND o.calendar_date=?
        AND l.quantity > 0

      ORDER BY operation_type,supplier_name_snapshot,
               warehouse_name_snapshot,product_name_snapshot
      ''',
        [dateKey, dateKey, dateKey],
      );
    });
  }

  Future<List<Map<String, Object?>>> linesForSupplierCard(int cardId) {
    return _guard('Загрузка строк календарной операции', () async {
      final db = await database.database;
      final selectedUid = (await db.rawQuery(
        '''SELECT o.operation_uid FROM business_operation_supplier_cards c
        JOIN business_operations o ON o.id=c.operation_id WHERE c.id=?''',
        [cardId],
      )).firstOrNull?['operation_uid']?.toString();
      final physicalGroup = physicalInvoiceGroupId(selectedUid);
      return await db.rawQuery(
        '''
      SELECT l.*,o.operation_type,c.calendar_date,c.request_status,
             p.purchase_price AS purchase_price_snapshot,
             $_calendarAmounts,
             s.phone AS supplier_phone,s.preferred_contact_method,
             s.moysklad_id AS supplier_moysklad_id,
             s.include_request_organization,s.include_request_warehouse,
             o.organization_moysklad_id_snapshot,pm.name AS payment_method_name,
             org.moysklad_id AS organization_moysklad_id,org.name AS organization_name,
             s.name AS supplier_name
      FROM business_operation_supplier_cards selected
      JOIN business_operations selected_operation
        ON selected_operation.id=selected.operation_id
      JOIN business_operation_supplier_cards c
        ON c.supplier_id=selected.supplier_id
       AND c.calendar_date=selected.calendar_date
      JOIN business_operations c_operation ON c_operation.id=c.operation_id
      JOIN business_operation_lines l
        ON l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id AND l.quantity > 0
      JOIN business_operations o ON o.id=l.operation_id
      LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
      LEFT JOIN products p ON p.id=l.product_id
      LEFT JOIN suppliers s ON s.id=selected.supplier_id
      LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
      LEFT JOIN organizations org ON org.id=pm.organization_id
      WHERE selected.id=? AND l.received_at IS NULL
        AND (
          c.id=selected.id
          OR (
            selected_operation.operation_uid NOT LIKE 'calendar-split-%'
            AND c_operation.operation_uid NOT LIKE 'calendar-split-%'
          )
          OR (
            selected_operation.operation_uid LIKE 'calendar-split-invoice-%'
            AND c_operation.operation_uid LIKE ?
          )

        )
      ORDER BY l.warehouse_name_snapshot COLLATE NOCASE,l.product_name_snapshot COLLATE NOCASE
    ''',
        [
          cardId,
          physicalGroup == null
              ? ''
              : 'calendar-split-invoice-$physicalGroup-%',
        ],
      );
    });
  }

  Future<List<Map<String, Object?>>> exportRowsForDate(
    DateTime date, {
    String? operationType,
  }) async {
    if (operationType != null &&
        !{'purchase', 'order'}.contains(operationType)) {
      throw ArgumentError.value(operationType, 'operationType');
    }
    final rows = (await operationsForDate(date))
        .where(
          (row) =>
              operationType == null || row['operation_type'] == operationType,
        )
        .toList();
    final db = await database.database;
    final fallback = <String, String>{};
    if (rows.any((r) => r['storage_location_name_snapshot'] == null)) {
      final locations = await db.rawQuery(
        '''SELECT psa.product_id,psa.warehouse_id,sl.name FROM product_storage_assignments psa JOIN storage_locations sl ON sl.id=psa.storage_location_id WHERE sl.is_active=1 ORDER BY psa.id''',
      );
      for (final loc in locations) {
        fallback.putIfAbsent(
          "${loc['product_id']}:${loc['warehouse_id']}",
          () => loc['name'] as String,
        );
      }
    }
    return [
      for (final row in rows)
        {
          ...row,
          'storage_location_name':
              row['storage_location_name_snapshot'] ??
              fallback["${row['product_id']}:${row['warehouse_id']}"] ??
              '',
        },
    ];
  }

  Future<int> createQuickRequest({
    required DateTime date,
    required String operationType,
    required int warehouseId,
    required List<Map<String, Object?>> items,
  }) {
    return _guard('Создание заявки из календаря', () async {
      if (!{'purchase', 'order'}.contains(operationType)) {
        throw ArgumentError.value(operationType, 'operationType');
      }
      if (items.isEmpty) throw ArgumentError('Добавьте хотя бы один товар.');

      final quantities = <int, double>{};
      for (final item in items) {
        final productId = item['product_id'] as int?;
        final quantity = (item['quantity'] as num?)?.toDouble();
        if (productId == null ||
            quantity == null ||
            !quantity.isFinite ||
            quantity <= 0) {
          throw ArgumentError('Проверьте товары и их количество.');
        }
        if (quantities.containsKey(productId)) {
          throw ArgumentError('Один и тот же товар добавлен несколько раз.');
        }
        quantities[productId] = quantity;
      }

      final db = await database.database;
      return database.runTransaction(db, (txn) async {
        final warehouses = await txn.query(
          'warehouses',
          columns: ['id', 'moysklad_id', 'name'],
          where: 'id=? AND is_present=1 AND is_archived=0',
          whereArgs: [warehouseId],
          limit: 1,
        );
        if (warehouses.isEmpty) {
          throw StateError('Склад не найден или архивирован.');
        }
        final warehouse = warehouses.single;
        final now = DateTime.now().millisecondsSinceEpoch;
        final operationId = await txn.insert('business_operations', {
          'operation_uid':
              'calendar-quick-' +
              DateTime.now().microsecondsSinceEpoch.toString(),
          'operation_type': operationType,
          'business_status': 'completed',
          'payload_json': jsonEncode({'source': 'calendar_quick_add'}),
          'calendar_date': _dateKey(date),
          'created_at': now,
          'updated_at': now,
        });

        final supplierIds = <int>{};
        final operationFlag = operationType == 'purchase'
            ? 'is_purchase'
            : 'is_order';
        for (final entry in quantities.entries) {
          final products = await txn.rawQuery(
            '''
            SELECT p.id,p.moysklad_id,p.name,p.uom_name,
                   psa.storage_location_id,sl.name AS storage_location_name,
                   s.id AS supplier_id,s.name AS supplier_name
            FROM products p
            LEFT JOIN product_supplier_assignments psp ON psp.product_id=p.id
            LEFT JOIN suppliers s ON s.id=psp.supplier_id
            LEFT JOIN product_storage_assignments psa
              ON psa.product_id=p.id AND psa.warehouse_id=?
            LEFT JOIN storage_locations sl
              ON sl.id=psa.storage_location_id AND sl.is_active=1
            WHERE p.id=? AND p.$operationFlag=1
              AND p.is_archived=0 AND p.is_present=1
              AND (
                (psa.id IS NOT NULL AND sl.id IS NOT NULL)
                OR (
                  NOT EXISTS (
                    SELECT 1 FROM product_storage_assignments any_assignment
                    WHERE any_assignment.product_id=p.id
                  )
                  AND EXISTS (
                    SELECT 1 FROM product_warehouse_stock pws
                    WHERE pws.product_id=p.id AND pws.warehouse_moysklad_id=?
                  )
                )
              )
            LIMIT 1
          ''',
            [warehouseId, entry.key, warehouse['moysklad_id']],
          );
          if (products.isEmpty) {
            throw StateError(
              'Товар с ID ' +
                  entry.key.toString() +
                  ' недоступен для выбранного склада или типа заявки.',
            );
          }
          final product = products.single;
          final supplierId = product['supplier_id'] as int?;
          final supplierName = product['supplier_name'] as String?;
          await txn.insert('business_operation_lines', {
            'operation_id': operationId,
            'product_id': product['id'],
            'product_moysklad_id_snapshot': product['moysklad_id'],
            'product_name_snapshot': product['name'],
            'quantity': entry.value,
            'display_quantity': entry.value,
            'uom_name_snapshot': product['uom_name'] ?? 'Не указано',
            'display_uom_name_snapshot': product['uom_name'] ?? 'Не указано',
            'conversion_factor_snapshot': 1,
            'warehouse_id': warehouseId,
            'warehouse_name_snapshot': warehouse['name'],
            'storage_location_id': product['storage_location_id'],
            'storage_location_name_snapshot': product['storage_location_name'],
            'supplier_id': supplierId,
            'supplier_name_snapshot': supplierName,
          });
          if (supplierId != null) {
            supplierIds.add(supplierId);
          }
        }

        for (final supplierId in supplierIds) {
          await txn.insert('business_operation_supplier_cards', {
            'operation_id': operationId,
            'supplier_id': supplierId,
            'calendar_date': _dateKey(date),
            'request_status': 'not_sent',
          });
        }
        return operationId;
      });
    });
  }

  /// Detach selected quantities into a distinct, persistent paper-invoice
  /// group. Original source-operation metadata remains on separate clones.
  /// All IDs in [groupLineIds] must still constitute the visible group.
  Future<int> splitSupplierInvoice({
    required int supplierId,
    required DateTime date,
    required List<int> groupLineIds,
    required Map<int, double> selectedDisplayQuantities,
    Map<int, double>? expectedDisplayQuantities,
    List<Map<String, Object?>>? expectedLines,
  }) {
    return _guard('Разделение накладной', () async {
      final ids = groupLineIds.toSet();
      final expectedRows = <int, Map<String, Object?>>{
        for (final row in expectedLines ?? const <Map<String, Object?>>[])
          if ((row['line_id'] ?? row['id']) is int)
            (row['line_id'] ?? row['id']) as int: row,
      };
      if (ids.isEmpty ||
          (expectedLines != null &&
              (expectedLines.length != ids.length ||
                  expectedRows.length != ids.length ||
                  !expectedRows.keys.toSet().containsAll(ids))) ||
          ids.length != groupLineIds.length ||
          selectedDisplayQuantities.isEmpty ||
          !ids.containsAll(selectedDisplayQuantities.keys) ||
          (expectedDisplayQuantities != null &&
              (expectedDisplayQuantities.length != ids.length ||
                  !ids.containsAll(expectedDisplayQuantities.keys)))) {
        throw StateError('Состав заявки изменился. Обновите календарь.');
      }
      final dateKey = _dateKey(date);
      final db = await database.database;
      return database.runTransaction(db, (txn) async {
        final seed = (await txn.rawQuery(
          '''
          SELECT c.*,o.operation_uid
          FROM business_operation_lines l JOIN business_operations o ON o.id=l.operation_id
          JOIN business_operation_supplier_cards c ON c.operation_id=l.operation_id AND c.supplier_id=l.supplier_id
          WHERE l.id=? AND c.supplier_id=? AND c.calendar_date=?
          AND o.business_status='completed' AND o.operation_type IN ('order','purchase')
          ''',
          [groupLineIds.first, supplierId, dateKey],
        )).firstOrNull;
        if (seed == null) throw StateError('Заявка не найдена.');
        final cards = await _cardsForGroup(txn, seed);
        final rows = <Map<String, Object?>>[];
        final operations = <int, Map<String, Object?>>{};
        final sourceCards = <int, Map<String, Object?>>{};
        for (final card in cards) {
          final operationId = card['operation_id'] as int;
          final operation = (await txn.query(
            'business_operations',
            where: 'id=?',
            whereArgs: [operationId],
          )).single;
          if (operation['business_status'] != 'completed' ||
              !{'order', 'purchase'}.contains(operation['operation_type'])) {
            throw StateError(
              'Заявка не является завершённым заказом или закупкой.',
            );
          }
          operations[operationId] = operation;
          sourceCards[operationId] = card;
          final sourceRows = await txn.rawQuery(
            '''
              SELECT l.*,$_calendarAmounts,w.moysklad_id AS warehouse_moysklad_id_snapshot
              FROM business_operation_lines l
              LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
              LEFT JOIN warehouses w ON w.id=l.warehouse_id
              WHERE l.operation_id=? AND l.supplier_id=? AND l.quantity>0
              ''',
            [operationId, supplierId],
          );
          // Historical siblings or unresolved receipt chains may not be split.
          if (sourceRows.any(_protectedRequestLine))
            throw StateError('Сначала проверьте результат приёмки.');
          rows.addAll(sourceRows);
        }
        final currentIds = rows.map((row) => row['id'] as int).toSet();
        if (currentIds.length != ids.length || !currentIds.containsAll(ids)) {
          throw StateError('Состав заявки изменился. Обновите календарь.');
        }
        final selected = <int, Map<String, Object?>>{};
        var hasRemainder = false;
        final organizations = <String?>{};
        final fallbackOrganization = (await txn.rawQuery(
          '''
          SELECT org.moysklad_id FROM suppliers s
          LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
          LEFT JOIN organizations org ON org.id=pm.organization_id WHERE s.id=?
          ''',
          [supplierId],
        )).firstOrNull?['moysklad_id']?.toString();
        for (final row in rows) {
          final id = row['id'] as int;
          if (expectedLines != null) {
            final op = operations[row['operation_id']]!;
            final card = sourceCards[row['operation_id']]!;
            final fresh = <String, Object?>{
              ...row,
              'operation_uid': op['operation_uid'],
              'operation_type': op['operation_type'],
              'operation_payload_json': op['payload_json'],
              'supplier_card_id': card['id'],
              'supplier_calendar_date': card['calendar_date'],
              'request_status': card['request_status'],
              'organization_moysklad_id_snapshot':
                  op['organization_moysklad_id_snapshot'],
              'organization_moysklad_id': fallbackOrganization,
            };
            final expected = expectedRows[id]!;
            for (final field in [
              'operation_id',
              'operation_uid',
              'operation_type',
              'operation_payload_json',
              'supplier_card_id',
              'supplier_calendar_date',
              'request_status',
              'product_id',
              'product_moysklad_id_snapshot',
              'product_name_snapshot',
              'supplier_id',
              'warehouse_id',
              'warehouse_name_snapshot',
              'warehouse_moysklad_id_snapshot',
              'storage_location_name_snapshot',
              'quantity',
              'calendar_quantity',
              'calendar_uom_name_snapshot',
              'conversion_factor_snapshot',
              'uom_name_snapshot',
              'custom_uom_name_snapshot',
              'organization_moysklad_id_snapshot',
              'organization_moysklad_id',
              'receipt_task_uid',
              'receipt_moysklad_id',
              'received_at',
              'receipt_status',
              'receipt_amount',
              'receipt_quantity',
              'receipt_use_base_unit',
            ]) {
              if (expected.containsKey(field) &&
                  expected[field] != fresh[field]) {
                throw StateError(
                  'Состав заявки изменился. Обновите календарь.',
                );
              }
            }
          }
          final totalDisplay = (row['calendar_quantity'] as num?)?.toDouble();
          final totalBase = (row['quantity'] as num?)?.toDouble();
          if (totalDisplay == null ||
              !totalDisplay.isFinite ||
              totalDisplay <= 0 ||
              totalBase == null ||
              !totalBase.isFinite ||
              totalBase <= 0) {
            throw StateError('Некорректное количество в заявке.');
          }
          if (expectedDisplayQuantities != null) {
            final expected = expectedDisplayQuantities[id]!;
            if (!expected.isFinite || !_sameQuantity(expected, totalDisplay))
              throw StateError('Количество изменилось. Обновите календарь.');
          }
          final quantity = selectedDisplayQuantities[id];
          if (quantity == null) {
            hasRemainder = true;
            continue;
          }
          if (!quantity.isFinite ||
              quantity <= 0 ||
              quantity > totalDisplay &&
                  !_sameQuantity(quantity, totalDisplay)) {
            throw ArgumentError('Некорректное количество для разделения.');
          }
          final complete = _sameQuantity(quantity, totalDisplay);
          if (!complete) hasRemainder = true;
          final ratio = complete ? 1.0 : quantity / totalDisplay;
          final org =
              operations[row['operation_id']]!['organization_moysklad_id_snapshot']
                  ?.toString()
                  .trim();
          organizations.add(
            org == null || org.isEmpty ? fallbackOrganization : org,
          );
          final moved = Map<String, Object?>.of(row)
            ..remove('calendar_quantity')
            ..remove('calendar_uom_name_snapshot')
            ..remove('warehouse_moysklad_id_snapshot');
          final remaining = <String, Object?>{};
          if (!complete) {
            final baseUnit = row['uom_name_snapshot']
                ?.toString()
                .trim()
                .toLowerCase();
            final displayUnit = row['calendar_uom_name_snapshot']
                ?.toString()
                .trim()
                .toLowerCase();
            if (displayUnit != baseUnit) {
              final factor = (row['conversion_factor_snapshot'] as num?)
                  ?.toDouble();
              if (factor == null ||
                  !factor.isFinite ||
                  factor <= 0 ||
                  !_sameQuantity(totalDisplay * factor, totalBase)) {
                throw StateError(
                  'Не удалось однозначно пересчитать количество в основные единицы.',
                );
              }
            } else if (!_sameQuantity(totalDisplay, totalBase)) {
              throw StateError(
                'Не удалось однозначно пересчитать количество в основные единицы.',
              );
            }
            final discrete = {
              'шт',
              'шт.',
              'штука',
              'штук',
              'штуки',
              'pcs',
              'pc',
              'piece',
              'pieces',
              'each',
              'ед.',
              'ед',
            }.contains(baseUnit);
            final integral = _sameQuantity(
              totalBase,
              totalBase.roundToDouble(),
            );
            final movedBase = totalBase * ratio;
            if (discrete &&
                integral &&
                !_sameQuantity(movedBase, movedBase.roundToDouble())) {
              throw StateError('Количество в штуках должно быть целым.');
            }
            // Preserve totals by subtracting the partition from originals,
            // including actual receipt drafts and cent precision.
            for (final field in [
              'quantity',
              'display_quantity',
              'receipt_quantity',
              'receipt_amount',
            ]) {
              final original = row[field];
              if (original == null) continue;
              final value = (original as num).toDouble();
              if (!value.isFinite || value < 0)
                throw StateError('Некорректный объём или сумма.');
              double part;
              double rest;
              if (field == 'receipt_amount') {
                final cents = (value * 100).round();
                if (!_sameQuantity(cents / 100, value))
                  throw StateError(
                    'Сумма должна быть указана с точностью до копейки.',
                  );
                final partCents = (cents * ratio).round();
                part = partCents / 100;
                rest = (cents - partCents) / 100;
              } else {
                part = value * ratio;
                if (discrete &&
                    (field == 'quantity' || field == 'receipt_quantity') &&
                    _sameQuantity(value, value.roundToDouble())) {
                  if (!_sameQuantity(part, part.roundToDouble()))
                    throw StateError('Количество в штуках должно быть целым.');
                  part = part.roundToDouble();
                }
                rest = value - part;
              }
              if (field == 'quantity' && !(part > 0 && rest > 0))
                throw StateError('Количество слишком мало для разделения.');
              moved[field] = part;
              remaining[field] = rest;
            }
          }
          selected[id] = {
            'full': complete,
            'moved': moved,
            'remaining': remaining,
          };
        }
        if (!hasRemainder)
          throw StateError(
            'Оставьте хотя бы одну позицию или часть количества в исходной заявке.',
          );
        if (organizations.length != 1)
          throw StateError(
            'Позиции разных организаций нельзя объединять в одну накладную.',
          );
        final groupId = await _newPhysicalGroupId(txn);
        Future<int> cloneFor(
          String group,
          int sourceId,
          Map<int, int> destinations,
        ) async {
          final previous = destinations[sourceId];
          if (previous != null) return previous;
          final template = Map<String, Object?>.of(operations[sourceId]!)
            ..remove('id');
          final destination = await txn.insert('business_operations', {
            ...template,
            'operation_uid': 'calendar-split-invoice-$group-$sourceId',
            'supplier_id': supplierId,
            'calendar_date': dateKey,
          });
          destinations[sourceId] = destination;
          await txn.insert('business_operation_supplier_cards', {
            'operation_id': destination,
            'supplier_id': supplierId,
            'calendar_date': dateKey,
            'request_status': sourceCards[sourceId]!['request_status'],
          });
          return destination;
        }

        final destinations = <int, int>{};
        for (final entry in selected.entries) {
          final row = entry.value['moved'] as Map<String, Object?>;
          final sourceId = row['operation_id'] as int;
          final destination = await cloneFor(groupId, sourceId, destinations);
          final lineId = entry.key;
          final full = entry.value['full'] as bool;
          final changed = await txn.update(
            'business_operation_lines',
            full
                ? {'operation_id': destination}
                : entry.value['remaining'] as Map<String, Object?>,
            where:
                'id=? AND operation_id=? AND supplier_id=? AND $_unprotectedLine',
            whereArgs: [lineId, sourceId, supplierId],
          );
          if (changed != 1)
            throw StateError('Состав заявки изменился. Обновите календарь.');
          if (!full) {
            row.remove('id');
            await txn.insert('business_operation_lines', {
              ...row,
              'operation_id': destination,
            });
          }
        }
        // An ordinary request after a first split must not absorb new same-day
        // supplier orders. Keep the existing group ID on an already isolated
        // invoice, otherwise isolate every residual row in a second group.
        if (physicalInvoiceGroupId(seed['operation_uid']?.toString()) == null) {
          final remainderGroup = await _newPhysicalGroupId(txn);
          final remainderDestinations = <int, int>{};
          for (final sourceRow in rows) {
            final id = sourceRow['id'] as int;
            if (selected[id]?['full'] == true) continue;
            final sourceId = sourceRow['operation_id'] as int;
            final destination = await cloneFor(
              remainderGroup,
              sourceId,
              remainderDestinations,
            );
            final changed = await txn.update(
              'business_operation_lines',
              {'operation_id': destination},
              where:
                  'id=? AND operation_id=? AND supplier_id=? AND $_unprotectedLine',
              whereArgs: [id, sourceId, supplierId],
            );
            if (changed != 1)
              throw StateError('Состав заявки изменился. Обновите календарь.');
          }
        }
        // Source operations and journal metadata remain intact. Remove only
        // emptied supplier cards, never accepted history.
        for (final sourceId in operations.keys) {
          await txn.delete(
            'business_operation_supplier_cards',
            where: '''operation_id=? AND supplier_id=? AND NOT EXISTS (
              SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id
              AND l.supplier_id=business_operation_supplier_cards.supplier_id AND (l.quantity>0 OR l.received_at IS NOT NULL))''',
            whereArgs: [sourceId, supplierId],
          );
        }
        return destinations.values.first;
      });
    });
  }

  Future<String> _newPhysicalGroupId(Transaction txn, {int? initial}) async {
    var groupId = initial ?? DateTime.now().microsecondsSinceEpoch;
    while ((await txn.query(
      'business_operations',
      columns: ['id'],
      where: 'operation_uid LIKE ?',
      whereArgs: ['calendar-split-invoice-$groupId-%'],
      limit: 1,
    )).isNotEmpty) {
      groupId++;
    }
    return groupId.toString();
  }

  Future<List<Map<String, Object?>>> _cardsForGroup(
    Transaction txn,
    Map<String, Object?> card,
  ) {
    final uid = card['operation_uid']?.toString();
    final group = physicalInvoiceGroupId(uid);
    if (group != null) {
      return txn.rawQuery(
        '''SELECT c.* FROM business_operation_supplier_cards c
        JOIN business_operations o ON o.id=c.operation_id
        WHERE c.supplier_id=? AND c.calendar_date=? AND o.operation_uid LIKE ?''',
        [
          card['supplier_id'],
          card['calendar_date'],
          'calendar-split-invoice-$group-%',
        ],
      );
    }
    if (uid?.startsWith('calendar-split-') == true) return Future.value([card]);
    return txn.query(
      'business_operation_supplier_cards',
      where: _ordinaryGroup,
      whereArgs: [card['supplier_id'], card['calendar_date']],
    );
  }

  Future<void> _ensureNoPendingReceipt(
    Transaction txn,
    List<Map<String, Object?>> cards, {
    bool includeReceived = false,
  }) async {
    for (final card in cards) {
      final protected = await txn.query(
        'business_operation_lines',
        columns: ['id'],
        where:
            "operation_id=? AND supplier_id=? AND ${includeReceived ? '' : 'received_at IS NULL AND '}(receipt_task_uid IS NOT NULL OR receipt_moysklad_id IS NOT NULL OR receipt_status!='not_accepted'${includeReceived ? ' OR received_at IS NOT NULL' : ''})",
        whereArgs: [card['operation_id'], card['supplier_id']],
        limit: 1,
      );
      if (protected.isNotEmpty)
        throw StateError('Сначала проверьте результат приёмки.');
    }
  }

  Future<int> splitSupplierRequestsByWarehouse({
    required int supplierId,
    required DateTime date,
  }) {
    return _guard('Разделение заявки по складам', () async {
      final db = await database.database;
      return database.runTransaction(db, (txn) async {
        final dateKey = _dateKey(date);
        final cards = await txn.query(
          'business_operation_supplier_cards',
          where: _ordinaryGroup,
          whereArgs: [supplierId, dateKey],
        );
        if (cards.isEmpty) throw StateError('Заявка не найдена.');
        await _ensureNoPendingReceipt(txn, cards);

        final operationIds = cards
            .map((card) => card['operation_id'] as int)
            .toSet()
            .toList();
        final placeholders = List.filled(operationIds.length, '?').join(',');
        final sourceOperations = await txn.query(
          'business_operations',
          where: 'id IN ($placeholders)',
          whereArgs: operationIds,
        );
        if (sourceOperations.length != operationIds.length) {
          throw StateError('Не все исходные операции найдены.');
        }
        final operationsById = {
          for (final operation in sourceOperations)
            operation['id'] as int: operation,
        };

        // Split strictly by warehouse, never by a product's storage location.
        // Source operations with identical metadata can share one warehouse
        // result; operations with different types, organizations, source
        // documents or request statuses remain separate to preserve semantics.
        final groups = <String, Map<String, Object?>>{};
        final allLines = <Map<String, Object?>>[];
        final warehouseIds = <int>{};
        for (final card in cards) {
          final operationId = card['operation_id'] as int;
          final sourceOperation = operationsById[operationId];
          if (sourceOperation == null) {
            throw StateError('Исходная операция не найдена.');
          }
          final lines = await txn.query(
            'business_operation_lines',
            where: 'operation_id=? AND supplier_id=? AND quantity > 0 AND received_at IS NULL',
            whereArgs: [operationId, supplierId],
          );
          final operationSignature = Map<String, Object?>.from(sourceOperation)
            ..remove('id')
            ..remove('operation_uid')
            ..remove('created_at')
            ..remove('updated_at')
            ..remove('calendar_date');
          for (final line in lines) {
            final warehouseId = line['warehouse_id'] as int?;
            if (warehouseId == null) {
              throw StateError(
                'Нельзя разделить заявку: у одного или нескольких товаров не указан склад.',
              );
            }
            warehouseIds.add(warehouseId);
            final groupedLine = Map<String, Object?>.from(line)
              ..['_source_operation_id'] = operationId;
            allLines.add(groupedLine);
            final groupKey = jsonEncode([
              warehouseId,
              operationSignature,
              card['request_status'] ?? 'not_sent',
            ]);
            final group = groups.putIfAbsent(
              groupKey,
              () => {
                'source_operation': sourceOperation,
                'source_card': card,
                'warehouse_id': warehouseId,
                'lines': <Map<String, Object?>>[],
              },
            );
            (group['lines'] as List<Map<String, Object?>>).add(groupedLine);
          }
        }

        if (allLines.isEmpty) {
          throw StateError('В заявке нет товаров для разделения.');
        }
        if (warehouseIds.length < 2) {
          throw StateError('В заявке указан только один склад.');
        }

        final now = DateTime.now().millisecondsSinceEpoch;
        final movedLineIds = <int>{};
        var groupIndex = 0;
        for (final group in groups.values) {
          final sourceOperation =
              group['source_operation'] as Map<String, Object?>;
          final sourceCard = group['source_card'] as Map<String, Object?>;
          final warehouseId = group['warehouse_id'] as int;
          final groupLines = group['lines'] as List<Map<String, Object?>>;
          final operationTemplate = Map<String, Object?>.from(sourceOperation)
            ..remove('id')
            ..remove('operation_uid');
          final newOperationId = await txn.insert('business_operations', {
            ...operationTemplate,
            'operation_uid':
                'calendar-split-$supplierId-$dateKey-$warehouseId-$now-$groupIndex',
            'created_at': operationTemplate['created_at'] ?? now,
            'updated_at': now,
            'calendar_date': dateKey,
          });
          await txn.insert('business_operation_supplier_cards', {
            'operation_id': newOperationId,
            'supplier_id': supplierId,
            'calendar_date': dateKey,
            'request_status': sourceCard['request_status'] ?? 'not_sent',
          });

          for (final line in groupLines) {
            final lineId = line['id'] as int;
            final sourceOperationId = line['_source_operation_id'] as int;
            final moved = await txn.update(
              'business_operation_lines',
              {'operation_id': newOperationId},
              where: 'id=? AND operation_id=? AND supplier_id=?',
              whereArgs: [lineId, sourceOperationId, supplierId],
            );
            if (moved != 1) {
              throw StateError(
                'Не все товары удалось перенести. Изменения отменены.',
              );
            }
            movedLineIds.add(lineId);
          }
          groupIndex++;
        }

        if (movedLineIds.length != allLines.length) {
          throw StateError(
            'Не все товары заявки удалось перенести. Изменения отменены.',
          );
        }

        final oldCardIds = cards.map((card) => card['id'] as int).toList();
        final oldCardPlaceholders = List.filled(
          oldCardIds.length,
          '?',
        ).join(',');
        await txn.delete(
          'business_operation_supplier_cards',
          where:
              """id IN ($oldCardPlaceholders) AND NOT EXISTS (SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id AND l.supplier_id=business_operation_supplier_cards.supplier_id AND l.received_at IS NOT NULL)""",
          whereArgs: oldCardIds,
        );
        for (final oldOperationId in operationIds) {
          final remainingLines = await txn.query(
            'business_operation_lines',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [oldOperationId],
            limit: 1,
          );
          final remainingCards = await txn.query(
            'business_operation_supplier_cards',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [oldOperationId],
            limit: 1,
          );
          if (remainingLines.isEmpty && remainingCards.isEmpty) {
            await deleteOperationInTransaction(txn, oldOperationId);
          }
        }
        return groups.length;
      });
    });
  }

  static const _ordinaryGroup = """
 supplier_id=? AND calendar_date=? AND operation_id IN
 (SELECT id FROM business_operations WHERE operation_uid NOT LIKE 'calendar-split-%') AND EXISTS (SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id AND l.supplier_id=business_operation_supplier_cards.supplier_id AND l.received_at IS NULL AND l.quantity>0)
 """;

  Future<void> deleteSupplierCard(int cardId, {Set<int>? visibleLineIds}) {
    return _guard('Удаление записи поставщика из календаря', () async {
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final selected = await txn.rawQuery(
          '''
          SELECT c.id,c.operation_id,c.supplier_id,c.calendar_date,o.operation_uid
          FROM business_operation_supplier_cards c
          JOIN business_operations o ON o.id=c.operation_id
          WHERE c.id=? LIMIT 1
          ''',
          [cardId],
        );
        if (selected.isEmpty) return;
        final card = selected.first;
        final supplierId = card['supplier_id'] as int;
        final cards = await _cardsForGroup(txn, card);
        await _ensureNoPendingReceipt(
          txn,
          cards,
          includeReceived:
              physicalInvoiceGroupId(card['operation_uid']?.toString()) != null,
        );
        final operationIds = cards
            .map((row) => row['operation_id'] as int)
            .toSet();
        final deleted = <int>{};
        final removedOperations = <int>{};
        for (final operationId in operationIds) {
          const scope =
              'operation_id=? AND supplier_id=? AND received_at IS NULL AND quantity>0';
          final args = [operationId, supplierId];
          final lines = await txn.query(
            'business_operation_lines',
            where: scope,
            whereArgs: args,
          );
          for (final line in lines) {
            if (line['receipt_task_uid'] != null ||
                line['receipt_status'] == 'uncertain')
              throw StateError('Сначала проверьте результат приёмки.');
            deleted.add(line['id'] as int);
          }
          // Preserve the full operation snapshot before the final FK cascade.
          if (lines.isNotEmpty &&
              (await txn.rawQuery(
                    'SELECT COUNT(*) AS n FROM business_operation_lines WHERE operation_id=?',
                    [operationId],
                  )).single['n'] ==
                  lines.length) {
            await deleteOperationInTransaction(txn, operationId);
            removedOperations.add(operationId);
            continue;
          }
          await txn.delete(
            'business_operation_lines',
            where: scope,
            whereArgs: args,
          );
        }
        if (visibleLineIds != null &&
            (deleted.length != visibleLineIds.length ||
                !deleted.containsAll(visibleLineIds)))
          throw StateError('Состав заявки изменился. Обновите календарь.');
        final cardIds = cards.map((row) => row['id'] as int).toList();
        final placeholders = List.filled(cardIds.length, '?').join(',');
        await txn.delete(
          'business_operation_supplier_cards',
          where:
              """id IN ($placeholders) AND NOT EXISTS (SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id AND l.supplier_id=business_operation_supplier_cards.supplier_id AND l.received_at IS NOT NULL)""",
          whereArgs: cardIds,
        );
        for (final operationId in operationIds.difference(removedOperations)) {
          final remainingLines = await txn.query(
            'business_operation_lines',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [operationId],
            limit: 1,
          );
          final remainingCards = await txn.query(
            'business_operation_supplier_cards',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [operationId],
            limit: 1,
          );
          if (remainingLines.isEmpty && remainingCards.isEmpty) {
            await deleteOperationInTransaction(txn, operationId);
          }
        }
      });
    });
  }

  Future<void> mergeSupplierCards(List<int> cardIds) {
    return _guard('Объединение записей поставщика', () async {
      final uniqueIds = cardIds.toSet().toList();
      if (uniqueIds.length < 2)
        throw ArgumentError('Выберите минимум две записи.');
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final placeholders = List.filled(uniqueIds.length, '?').join(',');
        final cards = await txn.rawQuery('''
          SELECT c.id,c.operation_id,c.supplier_id,c.calendar_date,
                 o.operation_type,o.operation_uid,o.organization_moysklad_id_snapshot,
                 o.payment_method_id_snapshot
          FROM business_operation_supplier_cards c
          JOIN business_operations o ON o.id=c.operation_id
          WHERE c.id IN ($placeholders)
          ''', uniqueIds);
        if (cards.length != uniqueIds.length) {
          throw StateError('Одна или несколько записей больше не существуют.');
        }
        if (cards.any(
          (card) =>
              physicalInvoiceGroupId(card['operation_uid']?.toString()) != null,
        ))
          throw StateError(
            'Физические накладные нельзя объединять автоматически.',
          );
        for (final card in cards) {
          final locked = await txn.query(
            'business_operation_lines',
            where: "operation_id=? AND supplier_id=? AND (receipt_task_uid IS NOT NULL OR receipt_moysklad_id IS NOT NULL OR received_at IS NOT NULL OR receipt_status!='not_accepted')",
            whereArgs: [card['operation_id'], card['supplier_id']],
            limit: 1,
          );
          if (locked.isNotEmpty)
            throw StateError('Сначала проверьте результат приёмки.');
        }
        final supplierIds = cards.map((row) => row['supplier_id']).toSet();
        final dates = cards.map((row) => row['calendar_date']).toSet();
        final types = cards.map((row) => row['operation_type']).toSet();
        final organizations = cards
            .map((row) => row['organization_moysklad_id_snapshot'])
            .toSet();
        final paymentMethods = cards
            .map((row) => row['payment_method_id_snapshot'])
            .toSet();
        if (supplierIds.length != 1)
          throw StateError('Объединять можно только записи одного поставщика.');
        if (dates.length != 1)
          throw StateError('Для объединения выберите записи одной даты.');
        if (types.length != 1 ||
            organizations.length != 1 ||
            paymentMethods.length != 1) {
          throw StateError(
            'Нельзя объединить записи с разными типами операций или параметрами документа.',
          );
        }
        final target = cards.first;
        final targetOperationId = target['operation_id'] as int;
        final supplierId = target['supplier_id'] as int;
        for (final card in cards.skip(1)) {
          final sourceOperationId = card['operation_id'] as int;
          if (sourceOperationId == targetOperationId) {
            await txn.delete(
              'business_operation_supplier_cards',
              where: 'id=?',
              whereArgs: [card['id']],
            );
            continue;
          }
          await txn.rawUpdate(
            'UPDATE business_operation_lines SET operation_id=? WHERE operation_id=? AND supplier_id=?',
            [targetOperationId, sourceOperationId, supplierId],
          );
          await txn.delete(
            'business_operation_supplier_cards',
            where: 'id=?',
            whereArgs: [card['id']],
          );
          final remainingLines = await txn.query(
            'business_operation_lines',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [sourceOperationId],
            limit: 1,
          );
          final remainingCards = await txn.query(
            'business_operation_supplier_cards',
            columns: ['id'],
            where: 'operation_id=?',
            whereArgs: [sourceOperationId],
            limit: 1,
          );
          if (remainingLines.isEmpty && remainingCards.isEmpty) {
            await deleteOperationInTransaction(txn, sourceOperationId);
          }
        }
        await txn.update(
          'business_operation_supplier_cards',
          {'request_status': 'not_sent'},
          where: 'id=?',
          whereArgs: [target['id']],
        );
      });
    });
  }

  Future<void> updateSupplierCardDate(int cardId, DateTime date) {
    return _guard('Изменение даты календарной операции', () async {
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final selected = await txn.rawQuery(
          '''
        SELECT c.id,c.operation_id,c.supplier_id,c.calendar_date,o.operation_uid
        FROM business_operation_supplier_cards c
        JOIN business_operations o ON o.id=c.operation_id
        WHERE c.id=?
        LIMIT 1
        ''',
          [cardId],
        );
        if (selected.isEmpty) return;
        final card = selected.first;
        final dateKey = _dateKey(date);
        final cards = await _cardsForGroup(txn, card);
        await _ensureNoPendingReceipt(
          txn,
          cards,
          includeReceived:
              physicalInvoiceGroupId(card['operation_uid']?.toString()) != null,
        );
        for (final groupCard in cards) {
          await txn.update(
            'business_operation_supplier_cards',
            {'calendar_date': dateKey},
            where: 'id=?',
            whereArgs: [groupCard['id']],
          );
        }
      });
    });
  }

  Future<void> updateSupplierCardStatus(int cardId, String status) {
    return _guard('Изменение статуса заявки', () async {
      if (!{'not_sent', 'not_confirmed', 'confirmed'}.contains(status)) {
        throw ArgumentError.value(status);
      }
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final selected = await txn.rawQuery(
          '''
        SELECT c.id,c.operation_id,c.supplier_id,c.calendar_date,o.operation_uid
        FROM business_operation_supplier_cards c
        JOIN business_operations o ON o.id=c.operation_id
        WHERE c.id=?
        LIMIT 1
        ''',
          [cardId],
        );
        if (selected.isEmpty) return;
        final card = selected.first;
        final cards = await _cardsForGroup(txn, card);
        await _ensureNoPendingReceipt(
          txn,
          cards,
          includeReceived:
              physicalInvoiceGroupId(card['operation_uid']?.toString()) != null,
        );
        for (final groupCard in cards) {
          await txn.update(
            'business_operation_supplier_cards',
            {'request_status': status},
            where: 'id=?',
            whereArgs: [groupCard['id']],
          );
        }
      });
    });
  }

  Future<void> reassignLineSupplier(int lineId, int supplierId) =>
      changeRequestLines({lineId}, supplierId: supplierId);

  /// Edit only the requested quantity, using the calendar's displayed unit.
  /// Never reinterpret receipt facts, change its identity, or resend a request.
  Future<void> changeRequestLineQuantity({
    required Map<String, Object?> expectedLine,
    required double displayQuantity,
    required DateTime expectedDate,
    bool acknowledgeSent = false,
  }) {
    return _guard('Изменение количества заявки', () async {
      if (!displayQuantity.isFinite || displayQuantity <= 0) {
        throw ArgumentError('Укажите положительное количество.');
      }
      final expected = Map<String, Object?>.of(expectedLine);
      final lineId = expected['line_id'];
      if (lineId is! int) throw StateError('Строка заявки не найдена.');
      final dateKey = _dateKey(expectedDate);
      // All of these fields belong to the immutable operationsForDate row.
      // A caller cannot omit identity or unit fields to bypass stale checking.
      const fields = [
        'line_id',
        'operation_id',
        'operation_uid',
        'operation_type',
        'calendar_date',
        'supplier_card_id',
        'supplier_calendar_date',
        'request_status',
        'supplier_id',
        'supplier_name_snapshot',
        'supplier_moysklad_id',
        'warehouse_id',
        'warehouse_name_snapshot',
        'warehouse_moysklad_id_snapshot',
        'storage_location_id',
        'storage_location_name_snapshot',
        'product_id',
        'product_moysklad_id_snapshot',
        'product_name_snapshot',
        'product_kind_snapshot',
        'organization_moysklad_id_snapshot',
        'organization_moysklad_id',
        'organization_name',
        'payment_method_id_snapshot',
        'payment_method_name_snapshot',
        'payment_method_name',
        'operation_payload_json',
        'quantity',
        'display_quantity',
        'display_uom_name_snapshot',
        'custom_unit_id_snapshot',
        'use_base_unit_snapshot',
        'calendar_quantity',
        'calendar_uom_name_snapshot',
        'uom_name_snapshot',
        'custom_uom_name_snapshot',
        'conversion_factor_snapshot',
        'received_at',
        'receipt_status',
        'receipt_quantity',
        'receipt_amount',
        'receipt_moysklad_id',
        'receipt_task_uid',
        'receipt_use_base_unit',
      ];
      if (fields.any((field) => !expected.containsKey(field))) {
        throw StateError('Данные заявки устарели. Обновите календарь.');
      }
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final fresh = (await txn.rawQuery(
          '''
          SELECT l.*,l.id AS line_id,o.operation_uid,o.operation_type,o.calendar_date,
            c.id AS supplier_card_id,COALESCE(c.calendar_date,o.calendar_date) AS supplier_calendar_date,
            c.request_status,o.organization_moysklad_id_snapshot,o.payment_method_id_snapshot,o.payment_method_name_snapshot,
            o.payload_json AS operation_payload_json,s.moysklad_id AS supplier_moysklad_id,
            w.moysklad_id AS warehouse_moysklad_id_snapshot,p.kind AS product_kind_snapshot,
            pm.name AS payment_method_name,org.moysklad_id AS organization_moysklad_id,
            CASE WHEN l.supplier_id IS NULL THEN o.organization_name_snapshot ELSE org.name END AS organization_name,
            $_customName AS resolved_custom_unit, $_calendarAmounts
          FROM business_operation_lines l JOIN business_operations o ON o.id=l.operation_id
          LEFT JOIN business_operation_supplier_cards c ON c.operation_id=l.operation_id AND c.supplier_id=l.supplier_id
          LEFT JOIN custom_units cu ON cu.id=l.custom_unit_id_snapshot
          LEFT JOIN products p ON p.id=l.product_id LEFT JOIN warehouses w ON w.id=l.warehouse_id
          LEFT JOIN suppliers s ON s.id=l.supplier_id LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
          LEFT JOIN organizations org ON org.id=pm.organization_id
          WHERE l.id=? AND l.quantity>0 AND o.business_status='completed' AND o.operation_type IN ('order','purchase')
          ''',
          [lineId],
        )).firstOrNull;
        if (fresh == null ||
            fresh['supplier_calendar_date'] != dateKey ||
            (fresh['supplier_id'] != null &&
                fresh['supplier_card_id'] == null) ||
            fields.any((field) => expected[field] != fresh[field])) {
          throw StateError(
            'Состав или дата заявки изменились. Обновите календарь.',
          );
        }
        bool receiptLocked(Map<String, Object?> row) =>
            _protectedRequestLine(row) ||
            row['receipt_quantity'] != null ||
            row['receipt_amount'] != null;
        if (receiptLocked(fresh)) {
          throw StateError(
            'Количество нельзя изменить: уже есть данные приёмки.',
          );
        }
        final physicalGroup = physicalInvoiceGroupId(
          fresh['operation_uid']?.toString(),
        );
        if (physicalGroup != null) {
          final siblings = await txn.rawQuery(
            '''SELECT l.* FROM business_operation_lines l
            JOIN business_operations o ON o.id=l.operation_id
            WHERE o.operation_uid LIKE ?''',
            ['calendar-split-invoice-$physicalGroup-%'],
          );
          if (siblings.any(receiptLocked)) {
            throw StateError(
              'Количество нельзя изменить: в этой накладной есть данные приёмки.',
            );
          }
        }
        final status = fresh['request_status'];
        if (status != null && status != 'not_sent' && !acknowledgeSent) {
          throw StateError(
            'Заявка отправлена поставщику. Подтвердите изменение количества.',
          );
        }
        final currentBase = (fresh['quantity'] as num?)?.toDouble();
        final currentCalendar = (fresh['calendar_quantity'] as num?)
            ?.toDouble();
        final storedDisplay = (fresh['display_quantity'] as num?)?.toDouble();
        String? unit(Object? value) => value?.toString().trim().toLowerCase();
        final baseUnit = unit(fresh['uom_name_snapshot']);
        final calendarUnit = unit(fresh['calendar_uom_name_snapshot']);
        final storedUnit = unit(fresh['display_uom_name_snapshot']);
        final storedFactor = (fresh['conversion_factor_snapshot'] as num?)
            ?.toDouble();
        if (currentBase == null ||
            currentCalendar == null ||
            !currentBase.isFinite ||
            !currentCalendar.isFinite ||
            currentBase <= 0 ||
            currentCalendar <= 0 ||
            baseUnit == null ||
            baseUnit.isEmpty ||
            baseUnit == 'не указано' ||
            calendarUnit == null ||
            calendarUnit.isEmpty ||
            !{0, 1}.contains(fresh['use_base_unit_snapshot']) ||
            (fresh['custom_unit_id_snapshot'] != null &&
                fresh['resolved_custom_unit'] == null) ||
            (storedDisplay != null &&
                (!storedDisplay.isFinite || storedDisplay <= 0))) {
          throw StateError(
            'Не удалось однозначно пересчитать количество в основные единицы.',
          );
        }
        final custom = calendarUnit != baseUnit;
        final baseMode =
            fresh['use_base_unit_snapshot'] == 1 ||
            (fresh['custom_unit_id_snapshot'] != null &&
                storedUnit == baseUnit);
        final double factor;
        if (custom) {
          if (storedFactor == null ||
              !storedFactor.isFinite ||
              storedFactor <= 0 ||
              !_sameQuantity(currentCalendar * storedFactor, currentBase) ||
              (storedUnit != null &&
                  storedUnit != (baseMode ? baseUnit : calendarUnit)) ||
              (storedDisplay != null &&
                  !_sameQuantity(
                    storedDisplay,
                    baseMode ? currentBase : currentCalendar,
                  ))) {
            throw StateError(
              'Не удалось однозначно пересчитать количество в основные единицы.',
            );
          }
          factor = storedFactor;
        } else {
          // A dangling custom unit or inconsistent explicit factor is not
          // safe to infer even when the displayed label happens to be base.
          if (fresh['custom_unit_id_snapshot'] != null &&
                  (storedFactor == null || !_sameQuantity(storedFactor, 1)) ||
              (storedFactor != null &&
                  (!storedFactor.isFinite ||
                      !_sameQuantity(storedFactor, 1))) ||
              !_sameQuantity(currentBase, currentCalendar) ||
              (storedUnit != null &&
                  storedUnit.isNotEmpty &&
                  storedUnit != baseUnit) ||
              (storedDisplay != null &&
                  !_sameQuantity(storedDisplay, currentBase))) {
            throw StateError(
              'Не удалось однозначно пересчитать количество в основные единицы.',
            );
          }
          factor = 1;
        }
        var newBase = displayQuantity * factor;
        if (!newBase.isFinite || newBase <= 0) {
          throw ArgumentError('Некорректное количество в основных единицах.');
        }
        const discrete = {
          'шт',
          'шт.',
          'штука',
          'штук',
          'штуки',
          'pcs',
          'pc',
          'piece',
          'pieces',
          'each',
          'ед.',
          'ед',
        };
        if (discrete.contains(baseUnit)) {
          final whole = newBase.roundToDouble();
          if (whole <= 0 || (newBase - whole).abs() > 1e-8) {
            throw ArgumentError('Количество в штуках должно быть целым.');
          }
          newBase = whole;
        }
        // Preserve null legacy fields and the storage base/custom mode. The
        // calendar derives display quantity from the same unit snapshots.
        final normalizedDisplay = newBase / factor;
        if (!normalizedDisplay.isFinite || normalizedDisplay <= 0) {
          throw ArgumentError('Некорректное количество в выбранных единицах.');
        }
        final newStoredDisplay = storedDisplay == null
            ? null
            : (baseMode ? newBase : normalizedDisplay);
        final changed = await txn.update(
          'business_operation_lines',
          {'quantity': newBase, 'display_quantity': newStoredDisplay},
          where:
              'id=? AND $_unprotectedLine AND receipt_quantity IS NULL AND receipt_amount IS NULL',
          whereArgs: [lineId],
        );
        if (changed != 1)
          throw StateError('Состояние заявки изменилось. Обновите календарь.');
      }, component: 'Calendar: change requested quantity');
    });
  }

  Future<void> changeRequestLines(
    Set<int> lineIds, {
    DateTime? date,
    int? supplierId,
    DateTime? expectedDate,
  }) {
    return _guard('Изменение товаров заявки', () async {
      if (lineIds.isEmpty) return;
      if (date != null && supplierId != null) {
        throw ArgumentError('Укажите одно изменение для товаров заявки.');
      }
      final targetDate = date == null ? null : _dateKey(date);
      final sourceDate = expectedDate == null ? null : _dateKey(expectedDate);
      final db = await database.database;
      await database.runTransaction(db, (txn) async {
        final placeholders = List.filled(lineIds.length, '?').join(',');
        final rows = await txn.rawQuery('''
          SELECT l.id,l.operation_id,l.supplier_id,l.received_at,l.receipt_status,
                 l.receipt_task_uid,l.receipt_moysklad_id,c.id AS card_id,
                 COALESCE(c.calendar_date,o.calendar_date) AS request_date,
                 c.request_status,o.operation_uid
          FROM business_operation_lines l
          JOIN business_operations o ON o.id=l.operation_id
          LEFT JOIN business_operation_supplier_cards c
            ON c.operation_id=l.operation_id AND c.supplier_id=l.supplier_id
          WHERE l.id IN ($placeholders) AND l.quantity>0
            AND o.business_status='completed'
            AND o.operation_type IN ('purchase','order')
          ''', lineIds.toList());
        if (rows.length != lineIds.length ||
            rows.any(
              (row) =>
                  row['received_at'] != null ||
                  row['receipt_task_uid'] != null ||
                  row['receipt_moysklad_id'] != null ||
                  row['receipt_status'] == 'accepted' ||
                  row['receipt_status'] == 'uncertain' ||
                  (sourceDate != null && row['request_date'] != sourceDate),
            )) {
          throw StateError(
            'Состав заявки или состояние приёмки изменились. Обновите календарь.',
          );
        }
        // An intentional subset edit must remain a new invoice group even
        // if its date/supplier later reconverges with the original invoice.
        final physicalTargets = <(String, int?, String?), String>{};
        final reservedGroups = <String>{};
        for (final row in rows) {
          final group = physicalInvoiceGroupId(
            row['operation_uid']?.toString(),
          );
          if (group == null) continue;
          final key = (
            group,
            row['supplier_id'] as int?,
            row['request_date'] as String?,
          );
          if (physicalTargets.containsKey(key)) continue;
          final cards = await _cardsForGroup(txn, {
            'id': row['card_id'],
            'operation_id': row['operation_id'],
            'supplier_id': row['supplier_id'],
            'calendar_date': row['request_date'],
            'operation_uid': row['operation_uid'],
          });
          if (cards.isEmpty)
            throw StateError('Состав накладной изменился. Обновите календарь.');
          final invoiceLines = <Map<String, Object?>>[];
          for (final card in cards) {
            invoiceLines.addAll(
              await txn.query(
                'business_operation_lines',
                where: 'operation_id=? AND supplier_id=? AND quantity>0',
                whereArgs: [card['operation_id'], card['supplier_id']],
              ),
            );
          }
          if (invoiceLines.any(_protectedRequestLine))
            throw StateError('Сначала проверьте результат приёмки.');
          var targetGroup = group;
          if ((targetDate != null || supplierId != null) &&
              invoiceLines.any((l) => !lineIds.contains(l['id']))) {
            var candidate = DateTime.now().microsecondsSinceEpoch;
            targetGroup = await _newPhysicalGroupId(txn, initial: candidate);
            while (reservedGroups.contains(targetGroup)) {
              candidate = int.parse(targetGroup) + 1;
              targetGroup = await _newPhysicalGroupId(txn, initial: candidate);
            }
            reservedGroups.add(targetGroup);
          }
          physicalTargets[key] = targetGroup;
        }
        if (targetDate == null && supplierId == null) {
          final operationIds = rows
              .map((row) => row['operation_id'] as int)
              .toSet();
          for (final operationId in operationIds) {
            final selected = rows
                .where((row) => row['operation_id'] == operationId)
                .map((row) => row['id'] as int)
                .toList();
            final all = await txn.rawQuery(
              'SELECT COUNT(*) AS n FROM business_operation_lines WHERE operation_id=?',
              [operationId],
            );
            if (all.single['n'] == selected.length) {
              await deleteOperationInTransaction(txn, operationId);
            } else {
              await txn.delete(
                'business_operation_lines',
                where: 'id IN (${List.filled(selected.length, '?').join(',')})',
                whereArgs: selected,
              );
            }
          }
        } else {
          Map<String, Object?>? supplier;
          if (supplierId != null) {
            supplier = (await txn.query(
              'suppliers',
              columns: ['name'],
              where: 'id=?',
              whereArgs: [supplierId],
            )).firstOrNull;
            if (supplier == null) throw StateError('Поставщик не найден.');
          }
          final groups = <(int, int?), List<Map<String, Object?>>>{};
          for (final row in rows) {
            final key = (
              row['operation_id'] as int,
              row['supplier_id'] as int?,
            );
            groups.putIfAbsent(key, () => []).add(row);
          }
          final timestamp = DateTime.now().microsecondsSinceEpoch;
          var groupIndex = 0;
          for (final entry in groups.entries) {
            final (operationId, oldSupplierId) = entry.key;
            final source = entry.value.first;
            final oldDate = source['request_date'] as String?;
            final nextDate = targetDate ?? oldDate;
            if (nextDate == null) throw StateError('Дата заявки не найдена.');
            if (targetDate == oldDate ||
                (supplierId != null && supplierId == oldSupplierId)) {
              continue;
            }

            var destinationOperationId = operationId;
            final nextSupplierId = supplierId ?? oldSupplierId;
            Map<String, Object?>? destinationCard;
            if (nextSupplierId != null) {
              destinationCard = (await txn.query(
                'business_operation_supplier_cards',
                where: 'operation_id=? AND supplier_id=?',
                whereArgs: [operationId, nextSupplierId],
              )).firstOrNull;
            }
            final supplierChanged = supplierId != null;
            final sourcePhysicalGroup = physicalInvoiceGroupId(
              source['operation_uid']?.toString(),
            );
            final destinationPhysicalGroup = sourcePhysicalGroup == null
                ? null
                : physicalTargets[(
                    sourcePhysicalGroup,
                    oldSupplierId,
                    oldDate,
                  )];
            final detachedPhysical =
                sourcePhysicalGroup != null &&
                destinationPhysicalGroup != sourcePhysicalGroup;
            if (!supplierChanged && !detachedPhysical) {
              final total = await txn.rawQuery(
                'SELECT COUNT(*) AS n FROM business_operation_lines '
                'WHERE operation_id=?'
                '${oldSupplierId == null ? '' : ' AND supplier_id=? AND quantity>0'}',
                [operationId, if (oldSupplierId != null) oldSupplierId],
              );
              if (total.single['n'] == entry.value.length) {
                if (destinationCard != null) {
                  await txn.update(
                    'business_operation_supplier_cards',
                    {'calendar_date': nextDate},
                    where: 'id=?',
                    whereArgs: [destinationCard['id']],
                  );
                  continue;
                }
                if (oldSupplierId == null) {
                  await txn.update(
                    'business_operations',
                    {'calendar_date': nextDate},
                    where: 'id=?',
                    whereArgs: [operationId],
                  );
                  continue;
                }
              }
            }
            if (sourcePhysicalGroup != null ||
                !supplierChanged ||
                (destinationCard != null &&
                    (destinationCard['calendar_date'] != nextDate ||
                        destinationCard['request_status'] != 'not_sent'))) {
              final operation = (await txn.query(
                'business_operations',
                where: 'id=?',
                whereArgs: [operationId],
              )).single;
              final template = Map<String, Object?>.of(operation)..remove('id');
              final split = (source['operation_uid'] as String).startsWith(
                'calendar-split-',
              );
              destinationOperationId = await txn.insert('business_operations', {
                ...template,
                'operation_uid': destinationPhysicalGroup != null
                    ? 'calendar-split-invoice-$destinationPhysicalGroup-$timestamp$groupIndex'
                    : 'calendar-${split ? 'split-' : ''}edit-$timestamp-$groupIndex',
                'supplier_id': nextSupplierId,
                'calendar_date': nextDate,
              });
              groupIndex++;
              destinationCard = null;
            }
            if (nextSupplierId != null && destinationCard == null) {
              await txn.insert('business_operation_supplier_cards', {
                'operation_id': destinationOperationId,
                'supplier_id': nextSupplierId,
                'calendar_date': nextDate,
                'request_status': supplierChanged
                    ? 'not_sent'
                    : source['request_status'] ?? 'not_sent',
              });
            }
            for (final row in entry.value) {
              await txn.update(
                'business_operation_lines',
                {
                  'operation_id': destinationOperationId,
                  if (supplierChanged) ...{
                    'supplier_id': supplierId,
                    'supplier_name_snapshot': supplier!['name'],
                  },
                },
                where: 'id=?',
                whereArgs: [row['id']],
              );
            }
          }
        }
        for (final cardId
            in rows.map((row) => row['card_id']).whereType<int>().toSet()) {
          await txn.delete(
            'business_operation_supplier_cards',
            where: '''id=? AND NOT EXISTS (
              SELECT 1 FROM business_operation_lines l
              WHERE l.operation_id=business_operation_supplier_cards.operation_id
                AND l.supplier_id=business_operation_supplier_cards.supplier_id
                AND (l.quantity>0 OR l.received_at IS NOT NULL))''',
            whereArgs: [cardId],
          );
        }
        if (targetDate != null || supplierId != null) {
          for (final operationId
              in rows.map((row) => row['operation_id']).toSet()) {
            final remaining = await txn.rawQuery(
              'SELECT 1 FROM business_operations o WHERE o.id=? '
              'AND NOT EXISTS (SELECT 1 FROM business_operation_lines WHERE operation_id=o.id) '
              'AND NOT EXISTS (SELECT 1 FROM business_operation_supplier_cards WHERE operation_id=o.id)',
              [operationId],
            );
            if (remaining.isNotEmpty) {
              await deleteOperationInTransaction(txn, operationId as int);
            }
          }
        }
      });
    });
  }

  Future<void> restoreAcceptedLine(int lineId) {
    return _guard('Возврат принятой позиции в непринятые', () async {
      final db = await database.database;
      final changed = await db.update(
        'business_operation_lines',
        {
          'received_at': null,
          'receipt_status': 'not_accepted',
          'receipt_moysklad_id': null,
          'receipt_task_uid': null,
          'receipt_quantity': null,
          'receipt_amount': null,
          'receipt_use_base_unit': 0,
        },
        where: "id=? AND received_at IS NOT NULL AND COALESCE(receipt_task_uid,'') NOT LIKE 'physical-invoice-%'",
        whereArgs: [lineId],
      );
      if (changed == 0)
        throw StateError('Позиция не найдена или ещё не была принята.');
    });
  }

  Future<void> updateReceiptResult({
    required int lineId,
    required String status,
    String? moyskladId,
    double? quantity,
    double? amount,
  }) {
    return _guard('Сохранение результата приёмки', () async {
      if (!{'not_accepted', 'uncertain', 'accepted'}.contains(status))
        throw ArgumentError.value(status);
      final db = await database.database;
      final changed = await db.update(
        'business_operation_lines',
        {
          'receipt_status': status,
          'receipt_moysklad_id': moyskladId,
          'receipt_quantity': quantity,
          'receipt_amount': amount,
          'received_at': status == 'accepted'
              ? DateTime.now().millisecondsSinceEpoch
              : null,
        },
        where: "id=? AND COALESCE(receipt_task_uid,'') NOT LIKE 'physical-invoice-%'",
        whereArgs: [lineId],
      );
      if (changed != 1)
        throw StateError(
          'Строка не найдена или связана с физической накладной.',
        );
    });
  }

  Future<int> receiveLines(List<int> lineIds, {DateTime? receivedAt}) {
    return _guard('Отметка строк как принятых', () async {
      if (lineIds.isEmpty) return 0;
      final db = await database.database;
      final uniqueIds = lineIds.toSet().toList();
      final placeholders = List.filled(uniqueIds.length, '?').join(',');
      return await db.update(
        'business_operation_lines',
        {'received_at': (receivedAt ?? DateTime.now()).millisecondsSinceEpoch},
        where: 'id IN ($placeholders) AND $_unprotectedLine',
        whereArgs: uniqueIds,
      );
    });
  }

  Future<void> deleteLine(int lineId) {
    return _guard('Удаление строки календарной операции', () async {
      final deleted = await database.trackedTransaction(
        'Calendar: delete line',
        (txn) => txn.delete(
          'business_operation_lines',
          where: 'id=? AND $_unprotectedLine',
          whereArgs: [lineId],
        ),
      );
      if (deleted != 1)
        throw StateError('Позиция уже участвует в приёмке или удалена.');
    });
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}
