import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart' as xls;
import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import 'supplier_links_xlsx.dart';

class SupplierLinkChange {
  SupplierLinkChange({
    required this.productName,
    required this.oldSupplierName,
    required this.newSupplierName,
    required this.eligibleLineCount,
    required this.blockedLineCount,
    required List<String> blockedReasons,
  }) : blockedReasons = List.unmodifiable(blockedReasons);
  final String productName;
  final String oldSupplierName;
  final String newSupplierName;
  final int eligibleLineCount;
  final int blockedLineCount;
  final List<String> blockedReasons;
}

class SupplierLinksPreview {
  SupplierLinksPreview._(
    List<SupplierLinkChange> changes,
    List<String> issues,
    this.unchangedCount,
    this.alreadyAssignedCount,
    this._requests,
    this._fingerprint,
    this._plans,
  ) : changes = List.unmodifiable(changes),
      issues = List.unmodifiable(issues);
  final List<SupplierLinkChange> changes;
  final List<String> issues;
  final int unchangedCount;

  /// Explicitly requested, resolved supplier already matches the master entry.
  /// This is a subset of [unchangedCount]; no calendar lines are reassigned.
  final int alreadyAssignedCount;
  int get eligibleLineCount =>
      changes.fold(0, (n, c) => n + c.eligibleLineCount);
  int get blockedLineCount => changes.fold(0, (n, c) => n + c.blockedLineCount);
  bool get canApply => issues.isEmpty && changes.isNotEmpty;
  final List<_Request> _requests;
  final String _fingerprint;
  final List<_Plan> _plans;
}

class SupplierLinksImportResult {
  const SupplierLinksImportResult(
    this.changedProducts,
    this.changedLines,
    this.skippedLines,
  );
  final int changedProducts;
  final int changedLines;
  final int skippedLines;
}

class _Request {
  const _Request(
    this.row,
    this.productId,
    this.productName,
    this.oldId,
    this.oldName,
    this.newId,
    this.newName,
  );
  final int row;
  final String productId, productName, oldId, oldName, newId, newName;
}

class _Plan {
  _Plan(this.product, this.newSupplier, this.eligible);
  final Map<String, Object?> product;
  final Map<String, Object?>? newSupplier;
  final List<Map<String, Object?>> eligible;
}

/// Local-only Excel exchange. Preview and commit use the same validation, and
/// commit rechecks the full plan in one database transaction before any write.
class SupplierLinksService {
  SupplierLinksService(this.database, {DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final AppDatabase database;
  final DateTime Function() _now;
  static const maxFileBytes = 10 * 1024 * 1024;
  static const maxRows = 20000;
  static const sheetName = 'Связи';
  static const suppliersSheetName = 'Поставщики';
  static const clearSupplier = 'БЕЗ ПОСТАВЩИКА';
  static const headers = [
    'ID товара',
    'Товар',
    'ID текущего поставщика',
    'Текущий поставщик',
    'ID нового поставщика',
    'Новый поставщик',
  ];
  static const supplierHeaders = ['ID поставщика', 'Поставщик'];
  String get _today {
    final t = _now();
    return '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }

  Future<List<Map<String, Object?>>> _products(DatabaseExecutor db) =>
      db.rawQuery(
        '''
    SELECT p.id,p.moysklad_id,p.name,psa.supplier_id,s.moysklad_id AS old_id,s.name AS old_name,s.payment_method_id AS old_payment,pm.organization_id AS old_org
    FROM products p LEFT JOIN product_supplier_assignments psa ON psa.product_id=p.id
    LEFT JOIN suppliers s ON s.id=psa.supplier_id LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
    WHERE p.is_present=1 AND p.is_archived=0 AND p.kind='product' ORDER BY p.name COLLATE NOCASE,p.id''',
      );
  Future<List<Map<String, Object?>>> _suppliers(DatabaseExecutor db) =>
      db.rawQuery(
        '''
    SELECT s.id,s.moysklad_id,s.name,s.payment_method_id,pm.organization_id
    FROM suppliers s LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id ORDER BY s.name COLLATE NOCASE,s.id''',
      );
  Future<List<int>> exportWorkbook() async {
    final db = await database.database;
    final products = await _products(db);
    final suppliers = await _suppliers(db);
    final wb = xls.Excel.createExcel();
    final initial = wb.getDefaultSheet();
    if (initial != null && initial != sheetName) wb.rename(initial, sheetName);
    final sheet = wb[sheetName];
    void append(xls.Sheet s, Iterable<String> values) =>
        s.appendRow(values.map(xls.TextCellValue.new).toList());
    append(sheet, headers);
    for (final p in products) {
      append(sheet, [
        p['moysklad_id'].toString(),
        p['name'].toString(),
        p['old_id']?.toString() ?? '',
        p['old_name']?.toString() ?? '',
        '',
        '',
      ]);
    }
    final supplierSheet = wb[suppliersSheetName];
    append(supplierSheet, supplierHeaders);
    for (final s in suppliers) {
      append(supplierSheet, [
        s['moysklad_id'].toString(),
        s['name'].toString(),
      ]);
    }
    for (final (i, width) in [36.0, 48.0, 36.0, 40.0, 36.0, 40.0].indexed) {
      sheet.setColumnWidth(i, width);
    }
    supplierSheet.setColumnWidth(0, 36);
    supplierSheet.setColumnWidth(1, 40);
    final encoded = wb.encode();
    if (encoded == null || encoded.isEmpty) {
      throw StateError('Не удалось создать Excel.');
    }
    return SupplierLinksXlsx.setDimensions(encoded, {
      sheetName: 'A1:F${products.length + 1}',
      suppliersSheetName: 'A1:B${suppliers.length + 1}',
    });
  }

  // XLSX is a ZIP. Inspect its central directory before the Excel library
  // allocates decompressed XML or the sheet's rectangular cell matrix.
  void _validateZipLimits(List<int> bytes) {
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    const maxEntry = 16 * 1024 * 1024;
    const maxTotal = 64 * 1024 * 1024;
    const maxEntries = 512;
    Never invalid() => throw const FormatException(
      'Некорректный либо слишком большой архив Excel.',
    );
    int u16(int offset) => data.getUint16(offset, Endian.little);
    int u32(int offset) => data.getUint32(offset, Endian.little);
    if (bytes.length < 22) invalid();
    var end = -1;
    for (var i = bytes.length - 22; i >= 0 && i >= bytes.length - 65557; i--) {
      if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == bytes.length) {
        end = i;
        break;
      }
    }
    if (end < 0 || u16(end + 4) != 0 || u16(end + 6) != 0) invalid();
    final count = u16(end + 10);
    final directorySize = u32(end + 12);
    final directoryOffset = u32(end + 16);
    if (count == 0 ||
        count > maxEntries ||
        u16(end + 8) != count ||
        directoryOffset + directorySize != end) {
      invalid();
    }
    var pos = directoryOffset;
    var total = 0;
    for (var i = 0; i < count; i++) {
      if (pos + 46 > end || u32(pos) != 0x02014b50 || u16(pos + 8) & 1 != 0) {
        invalid();
      }
      final compressed = u32(pos + 20);
      final expanded = u32(pos + 24);
      if (expanded > maxEntry || compressed > bytes.length) invalid();
      total += expanded;
      if (total > maxTotal) invalid();
      pos += 46 + u16(pos + 28) + u16(pos + 30) + u16(pos + 32);
      if (pos > end) invalid();
    }
    if (pos != end) invalid();
  }

  Future<SupplierLinksPreview> previewWorkbook(List<int> bytes) async {
    if (bytes.isEmpty || bytes.length > maxFileBytes) {
      throw const FormatException('Файл Excel пуст или больше 10 МБ.');
    }
    _validateZipLimits(bytes);
    final sheetRows = SupplierLinksXlsx.readRows(
      bytes,
      sheetName,
      maxRows + 1,
      headers.length,
    );
    if (sheetRows.isEmpty || sheetRows.first.join('|') != headers.join('|')) {
      throw const FormatException(
        'Заголовки листа «Связи» не совпадают с шаблоном.',
      );
    }
    final requests = <_Request>[];
    final issues = <String>[];
    final seen = <String>{};
    var unchanged = 0;
    for (var i = 1; i < sheetRows.length; i++) {
      final row = sheetRows[i];
      try {
        final values = row;
        if (values.every((v) => v.isEmpty)) continue;
        if (values[0].isEmpty || values[1].isEmpty) {
          throw const FormatException('Нет ID или названия товара.');
        }
        if (!seen.add(values[0])) {
          throw const FormatException('Повторяющийся ID товара.');
        }
        if (values[4].isEmpty && values[5].isEmpty) {
          unchanged++;
          continue;
        }
        requests.add(
          _Request(
            i + 1,
            values[0],
            values[1],
            values[2],
            values[3],
            values[4],
            values[5],
          ),
        );
      } catch (e) {
        issues.add('Строка ${i + 1}: $e');
      }
    }
    final db = await database.database;
    return _plan(db, requests, issues, unchanged);
  }

  // Ordinary cards are grouped by supplier/date across operation IDs in the
  // actual calendar. A new card must not merge with a sent/protected group.
  Future<List<Map<String, Object?>>> _ordinaryCards(
    DatabaseExecutor db,
    Object supplierId,
    String day,
  ) => db.rawQuery(
    '''
    SELECT c.*,o.operation_uid,o.updated_at,
      EXISTS(SELECT 1 FROM business_operation_lines l WHERE l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id AND (l.received_at IS NOT NULL OR l.receipt_status!='not_accepted' OR l.receipt_task_uid IS NOT NULL OR l.receipt_moysklad_id IS NOT NULL)) AS protected
    FROM business_operation_supplier_cards c JOIN business_operations o ON o.id=c.operation_id
    WHERE c.supplier_id=? AND c.calendar_date=? AND o.operation_uid NOT LIKE 'calendar-split-%' ORDER BY c.id''',
    [supplierId, day],
  );
  bool _isSplit(Map<String, Object?> row) =>
      row['operation_uid'].toString().startsWith('calendar-split-');
  bool _unsafeDestination(Map<String, Object?> card) =>
      card['request_status'] != 'not_sent' || card['protected'] == 1;
  Future<SupplierLinksPreview> _plan(
    DatabaseExecutor db,
    List<_Request> requests,
    List<String> initialIssues,
    int unchanged,
  ) async {
    final products = {for (final p in await _products(db)) p['moysklad_id']: p};
    final suppliers = await _suppliers(db);
    final suppliersById = {for (final s in suppliers) s['moysklad_id']: s};
    final linesByProduct = <int, List<Map<String, Object?>>>{};
    // Do not load the entire operation history when only a few products were
    // corrected. Chunk the scoped IDs below SQLite's parameter limit.
    final requestedIds = requests
        .map((r) => products[r.productId]?['id'])
        .whereType<int>()
        .toSet()
        .toList();
    for (var start = 0; start < requestedIds.length; start += 400) {
      final ids = requestedIds.skip(start).take(400).toList();
      final placeholders = List.filled(ids.length, '?').join(',');
      final lines = await db.rawQuery(
        '''SELECT l.*,o.business_status,o.operation_type,o.calendar_date AS operation_date,o.operation_uid,o.organization_moysklad_id_snapshot,o.payment_method_id_snapshot,o.supplier_id AS operation_supplier_id,
        c.id AS card_id,c.calendar_date AS card_date,c.request_status,
        s.payment_method_id AS line_payment,pm.organization_id AS line_org
        FROM business_operation_lines l JOIN business_operations o ON o.id=l.operation_id
        LEFT JOIN business_operation_supplier_cards c ON c.operation_id=o.id AND c.supplier_id=l.supplier_id
        LEFT JOIN suppliers s ON s.id=l.supplier_id LEFT JOIN payment_methods pm ON pm.id=s.payment_method_id
        WHERE o.operation_type IN ('purchase','order') AND o.business_status IN ('draft','completed') AND l.product_id IN ($placeholders)
        ORDER BY l.id''',
        ids,
      );
      for (final l in lines) {
        linesByProduct.putIfAbsent(l['product_id'] as int, () => []).add(l);
      }
    }
    final issues = [...initialIssues];
    var alreadyAssigned = 0;
    final changes = <SupplierLinkChange>[];
    final plans = <_Plan>[];
    final fingerprints = <Object?>[];
    final ordinaryCache = <(Object, String), List<Map<String, Object?>>>{};
    Future<List<Map<String, Object?>>> ordinary(Object id, String day) async {
      final key = (id, day);
      final existing = ordinaryCache[key];
      if (existing != null) return existing;
      return ordinaryCache[key] = await _ordinaryCards(db, id, day);
    }

    for (final r in requests) {
      try {
        final p = products[r.productId];
        if (p == null || p['name'] != r.productName) {
          throw const FormatException(
            'Не найден товар с указанными ID и названием.',
          );
        }
        Map<String, Object?>? target;
        if (r.newId.isEmpty && r.newName.toUpperCase() == clearSupplier) {
          target = null;
        } else if (r.newId.isNotEmpty) {
          target = suppliersById[r.newId];
          if (target == null ||
              (r.newName.isNotEmpty && target['name'] != r.newName)) {
            throw const FormatException(
              'ID/название нового поставщика не совпадают со справочником.',
            );
          }
        } else {
          final matches = suppliers
              .where(
                (s) =>
                    s['name'].toString().trim().toLowerCase() ==
                    r.newName.toLowerCase(),
              )
              .toList();
          if (matches.length != 1) {
            throw const FormatException(
              'Название нового поставщика не найдено или неоднозначно. Укажите ID.',
            );
          }
          target = matches.single;
        }
        // Resolve the requested supplier before accepting idempotent imports.
        // Never reassign calendar rows for a product already at that exact supplier.
        if (target != null && p['supplier_id'] == target['id']) {
          unchanged++;
          alreadyAssigned++;
          continue;
        }
        if ((p['old_id'] ?? '') != r.oldId ||
            (p['old_name'] ?? '') != r.oldName) {
          final actual = p['old_name'] ?? 'Без поставщика';
          throw FormatException(
            'Товар «${p['name']}»: текущий поставщик «$actual» изменился после выгрузки. Выгрузите заново.',
          );
        }
        if (p['supplier_id'] == target?['id']) {
          unchanged++;
          continue;
        }
        final eligible = <Map<String, Object?>>[];
        final blocked = <String>[];
        final fingerprintsForProduct = <Object?>[];
        final sourceGroups = <Object?>[];
        for (final l
            in linesByProduct[p['id'] as int] ?? <Map<String, Object?>>[]) {
          String? reason;
          if (l['operation_uid'].toString().startsWith(
            'calendar-split-invoice-',
          )) {
            reason = 'Отдельная накладная — измените её товары вручную';
          } else if (l['received_at'] != null ||
              l['receipt_status'] != 'not_accepted' ||
              l['receipt_task_uid'] != null ||
              l['receipt_moysklad_id'] != null) {
            reason = 'Принята или существует задача приёмки';
          } else if (l['business_status'] == 'completed' &&
              (l['quantity'] as num) <= 0) {
            continue;
          } else if (l['business_status'] == 'completed' &&
              l['supplier_id'] != null &&
              l['request_status'] != 'not_sent') {
            reason = 'Заявка отправлена либо её статус не подтверждён локально';
          } else if (l['supplier_id'] != p['supplier_id']) {
            reason = 'Поставщик строки уже отличается от справочника';
          } else if (l['business_status'] == 'completed') {
            final day = (l['card_date'] ?? l['operation_date']) as String?;
            if (day == null || day.compareTo(_today) < 0) {
              reason = 'Дата заявки прошла или не задана';
            } else if (l['line_payment'] != target?['payment_method_id'] ||
                l['line_org'] != target?['organization_id']) {
              reason =
                  'У нового поставщика другая организация или способ оплаты';
            }
          } else if (l['organization_moysklad_id_snapshot'] != null &&
              (l['line_payment'] != target?['payment_method_id'] ||
                  l['line_org'] != target?['organization_id'])) {
            reason = 'У черновика задана организация; новый поставщик имеет другой способ оплаты или организацию';
          }
          if (reason == null &&
              l['business_status'] == 'completed' &&
              l['supplier_id'] != null &&
              !_isSplit(l)) {
            final day = (l['card_date'] ?? l['operation_date']) as String;
            final siblings = await ordinary(l['supplier_id']!, day);
            sourceGroups.add(siblings);
            if (siblings.any((c) => c['request_status'] != 'not_sent')) {
              reason = 'В этой группе поставщика уже есть отправленная заявка';
            }
          }
          fingerprintsForProduct.add(l);
          if (reason == null) {
            eligible.add(l);
          } else {
            blocked.add('$reason (строка ${l['id']})');
          }
        }
        // Destination card's status/date can change between preview and apply.
        final destinationState = <Object?>[];
        if (target != null) {
          for (final opId
              in eligible
                  .where((l) => l['business_status'] == 'completed')
                  .map((l) => l['operation_id'])
                  .toSet()) {
            destinationState.addAll(
              await db.rawQuery(
                '''SELECT c.*, EXISTS(SELECT 1 FROM business_operation_lines l WHERE l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id AND (l.received_at IS NOT NULL OR l.receipt_status!='not_accepted' OR l.receipt_task_uid IS NOT NULL OR l.receipt_moysklad_id IS NOT NULL)) AS protected FROM business_operation_supplier_cards c WHERE c.operation_id=? AND c.supplier_id=?''',
                [opId, target['id']],
              ),
            );
          }
        }
        if (target != null) {
          for (final l in eligible.where(
            (l) => l['business_status'] == 'completed' && !_isSplit(l),
          )) {
            final day = (l['card_date'] ?? l['operation_date']) as String;
            destinationState.add(await ordinary(target['id']!, day));
          }
        }
        changes.add(
          SupplierLinkChange(
            productName: p['name'].toString(),
            oldSupplierName: p['old_name']?.toString() ?? 'Без поставщика',
            newSupplierName: target?['name']?.toString() ?? 'Без поставщика',
            eligibleLineCount: eligible.length,
            blockedLineCount: blocked.length,
            blockedReasons: blocked,
          ),
        );
        plans.add(_Plan(p, target, eligible));
        fingerprints.add([
          p,
          target,
          fingerprintsForProduct,
          sourceGroups,
          destinationState,
          eligible.map((l) => l["id"]).toList(),
          blocked,
        ]);
      } catch (e) {
        issues.add('Строка ${r.row}: $e');
      }
    }
    return SupplierLinksPreview._(
      changes,
      issues,
      unchanged,
      alreadyAssigned,
      List.unmodifiable(requests),
      jsonEncode([_today, fingerprints, issues]),
      plans,
    );
  }

  Future<SupplierLinksImportResult> applyPreview(
    SupplierLinksPreview preview,
  ) async {
    if (!preview.canApply) {
      throw StateError('Нет корректных изменений для применения.');
    }
    final db = await database.database;
    return database.runTransaction(db, (txn) async {
      final current = await _plan(txn, preview._requests, [], 0);
      if (!current.canApply || current._fingerprint != preview._fingerprint) {
        throw StateError(
          'Данные изменились после предпросмотра. Импортируйте файл заново.',
        );
      }
      var moved = 0;
      var serial = 0;
      final now = _now().millisecondsSinceEpoch;
      final touchedCards = <int>{};
      for (final plan in current._plans) {
        final productId = plan.product['id'];
        final target = plan.newSupplier;
        final targetId = target?['id'];
        final targetName = target?['name'];
        if (targetId == null) {
          await txn.delete(
            'product_supplier_assignments',
            where: 'product_id=?',
            whereArgs: [productId],
          );
        } else {
          await txn.insert('product_supplier_assignments', {
            'product_id': productId,
            'supplier_id': targetId,
            'assigned_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        // Group by original operation and source card/date for consistent edits.
        final groups = <(int, String?), List<Map<String, Object?>>>{};
        for (final l in plan.eligible) {
          groups
              .putIfAbsent((
                l['operation_id'] as int,
                (l['card_date'] ?? l['operation_date']) as String?,
              ), () => [])
              .add(l);
        }
        for (final entry in groups.entries) {
          final (opId, day) = entry.key;
          final lines = entry.value;
          final completed = lines.first['business_status'] == 'completed';
          var dest = opId;
          if (completed) {
            Map<String, Object?>? card;
            if (targetId != null) {
              card = (await txn.rawQuery(
                '''SELECT c.*, EXISTS(SELECT 1 FROM business_operation_lines l WHERE l.operation_id=c.operation_id AND l.supplier_id=c.supplier_id AND (l.received_at IS NOT NULL OR l.receipt_status!='not_accepted' OR l.receipt_task_uid IS NOT NULL OR l.receipt_moysklad_id IS NOT NULL)) AS protected FROM business_operation_supplier_cards c WHERE c.operation_id=? AND c.supplier_id=?''',
                [opId, targetId],
              )).firstOrNull;
            }
            final ordinaryUnsafe =
                targetId != null &&
                !_isSplit(lines.first) &&
                (await _ordinaryCards(
                  txn,
                  targetId,
                  day!,
                )).any(_unsafeDestination);
            final needsSeparate =
                ordinaryUnsafe ||
                (card != null &&
                    (card['calendar_date'] != day ||
                        _unsafeDestination(card))) ||
                (targetId == null &&
                    (lines.first['operation_date'] != day ||
                        lines.first['operation_supplier_id'] != null));
            if (needsSeparate) {
              final template = Map<String, Object?>.of(
                (await txn.query(
                  'business_operations',
                  where: 'id=?',
                  whereArgs: [opId],
                )).single,
              )..remove('id');
              final marker = DateTime.now().microsecondsSinceEpoch;
              // Business timestamps are milliseconds. Reserve a unique valid
              // value for separated cards (calendar sharing uses this key).
              var splitUpdatedAt = now + serial;
              while ((await txn.query(
                'business_operations',
                columns: ['id'],
                where: "updated_at=? AND operation_uid LIKE 'calendar-split-%'",
                whereArgs: [splitUpdatedAt],
                limit: 1,
              )).isNotEmpty) {
                splitUpdatedAt++;
              }
              dest = await txn.insert('business_operations', {
                ...template,
                'operation_uid': 'calendar-split-import-$marker-${serial++}',
                'supplier_id': targetId,
                'calendar_date': day,
                'updated_at': splitUpdatedAt,
              });
              card = null;
            }
            if (targetId != null && card == null) {
              await txn.insert('business_operation_supplier_cards', {
                'operation_id': dest,
                'supplier_id': targetId,
                'calendar_date': day,
                'request_status': 'not_sent',
              });
            }
          }
          for (final l in lines) {
            final count = await txn.update(
              'business_operation_lines',
              {
                'operation_id': dest,
                'supplier_id': targetId,
                'supplier_name_snapshot': targetName,
              },
              where: 'id=?',
              whereArgs: [l['id']],
            );
            if (count != 1) throw StateError('Строка заявки изменилась.');
            moved += count;
            if (l['card_id'] is int) touchedCards.add(l['card_id'] as int);
          }
        }
      }
      for (final id in touchedCards) {
        await txn.delete(
          'business_operation_supplier_cards',
          where: '''id=? AND request_status='not_sent' AND NOT EXISTS (SELECT 1 FROM business_operation_lines l WHERE l.operation_id=business_operation_supplier_cards.operation_id AND l.supplier_id=business_operation_supplier_cards.supplier_id AND (l.quantity>0 OR l.received_at IS NOT NULL OR l.receipt_status!='not_accepted' OR l.receipt_task_uid IS NOT NULL OR l.receipt_moysklad_id IS NOT NULL))''',
          whereArgs: [id],
        );
      }
      return SupplierLinksImportResult(
        current.changes.length,
        moved,
        current.blockedLineCount,
      );
    }, component: 'Supplier links import');
  }
}
