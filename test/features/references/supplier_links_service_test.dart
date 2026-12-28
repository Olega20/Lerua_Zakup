import 'dart:io';
import 'dart:convert';

import 'package:archive/archive.dart';

import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/references/data/supplier_links_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory dir;
  late AppDatabase database;
  late Database db;
  late SupplierLinksService service;
  late DateTime clock;
  const date = '2026-12-29';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('supplier-links-');
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: '${dir.path}/test.db',
    );
    db = await database.database;
    clock = DateTime(2026, 12, 28);
    service = SupplierLinksService(database, now: () => clock);
    await db.insert('organizations', {
      'id': 1,
      'moysklad_id': 'org1',
      'name': 'Орг 1',
    });
    await db.insert('organizations', {
      'id': 2,
      'moysklad_id': 'org2',
      'name': 'Орг 2',
    });
    for (final i in [1, 2]) {
      await db.insert('payment_methods', {
        'id': i,
        'name': 'Оплата $i',
        'organization_id': i,
        'created_at': 1,
        'updated_at': 1,
      });
    }
    for (final (i, name, pm) in [
      (1, 'Альфа', 1),
      (2, 'Бета', 1),
      (3, 'Гамма', 2),
      (4, 'Бета', 1),
    ]) {
      await db.insert('suppliers', {
        'id': i,
        'moysklad_id': 's$i',
        'name': name,
        'payment_method_id': pm,
        'relevance_status': 'current',
      });
    }
    for (final (i, name) in [
      (1, 'Мука'),
      (2, 'Сливки'),
      (3, 'Без назначения'),
      (4, 'Архив'),
    ]) {
      await db.insert('products', {
        'id': i,
        'moysklad_id': 'p$i',
        'name': name,
        'kind': 'product',
        'is_archived': i == 4 ? 1 : 0,
      });
    }
    for (final i in [1, 2]) {
      await db.insert('product_supplier_assignments', {
        'product_id': i,
        'supplier_id': 1,
        'assigned_at': 1,
      });
    }
    await db.insert('warehouses', {
      'id': 1,
      'moysklad_id': 'w1',
      'name': 'Склад',
    });
    await db.insert('storage_locations', {
      'id': 1,
      'warehouse_id': 1,
      'name': 'Место',
      'created_at': 1,
      'updated_at': 1,
    });
  });
  tearDown(() async {
    await database.close();
    await dir.delete(recursive: true);
  });

  Future<int> op(String status, {String day = date}) =>
      db.insert('business_operations', {
        'operation_uid': 'op-${DateTime.now().microsecondsSinceEpoch}',
        'operation_type': 'order',
        'business_status': status,
        'calendar_date': day,
        'organization_moysklad_id_snapshot': 'org1',
        'organization_name_snapshot': 'Орг 1',
        'created_at': 1,
        'updated_at': 1,
      });
  Future<int> card(
    int operation,
    int supplier,
    String status, {
    String day = date,
  }) => db.insert('business_operation_supplier_cards', {
    'operation_id': operation,
    'supplier_id': supplier,
    'calendar_date': day,
    'request_status': status,
  });
  Future<int> line(
    int operation,
    int product,
    int? supplier, {
    String receipt = 'not_accepted',
    int? received,
  }) => db.insert('business_operation_lines', {
    'operation_id': operation,
    'product_id': product,
    'product_moysklad_id_snapshot': 'p$product',
    'product_name_snapshot': 'Товар $product',
    'quantity': 3.5,
    'uom_name_snapshot': 'кг',
    'warehouse_id': 1,
    'warehouse_name_snapshot': 'Склад',
    'storage_location_id': 1,
    'storage_location_name_snapshot': 'Место',
    'supplier_id': supplier,
    'supplier_name_snapshot': supplier == 1 ? 'Альфа' : 'Бета',
    'receipt_status': receipt,
    'received_at': received,
    'display_quantity': 7.0,
    'display_uom_name_snapshot': 'уп',
    'conversion_factor_snapshot': 0.5,
  });
  Future<Map<String, Object?>> row(int id) async => (await db.query(
    'business_operation_lines',
    where: 'id=?',
    whereArgs: [id],
  )).single;
  Future<List<int>> edit(
    Map<String, (String, String)> updates, {
    bool duplicate = false,
  }) async {
    final wb = xls.Excel.decodeBytes(await service.exportWorkbook());
    final sheet = wb['Связи'];
    for (var i = 1; i < sheet.maxRows; i++) {
      final pid = sheet
          .cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: i))
          .value
          .toString();
      final val = updates[pid];
      if (val == null) continue;
      sheet
          .cell(xls.CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: i))
          .value = xls.TextCellValue(
        val.$1,
      );
      sheet
          .cell(xls.CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: i))
          .value = xls.TextCellValue(
        val.$2,
      );
      if (duplicate) {
        sheet.appendRow(sheet.rows[i].map((c) => c?.value).toList());
        break;
      }
    }
    return wb.encode()!;
  }

  test('export includes unassigned but not archived, and supplier lookup by stable ID', () async {
    final wb = xls.Excel.decodeBytes(await service.exportWorkbook());
    expect(wb['Связи'].maxRows, 4);
    expect(wb['Поставщики'].maxRows, 5);
    final ids = wb['Связи'].rows.skip(1).map((r) => r[0]!.value.toString());
    expect(ids, unorderedEquals(['p1', 'p2', 'p3']));
    final preview = await service.previewWorkbook(
      await service.exportWorkbook(),
    );
    expect(preview.changes, isEmpty);
    expect(preview.issues, isEmpty);
  });
  test('moves only draft and pending lines, preserves sent accepted and uncertain rows and splits incompatible target', () async {
    final draft = await op('draft');
    final draftLine = await line(draft, 1, 1);
    final pending = await op('completed');
    final oldCard = await card(pending, 1, 'not_sent');
    final incomingCard = await card(pending, 2, 'confirmed', day: '2026-12-30');
    final moved = await line(pending, 1, 1);
    final unrelated = await line(pending, 2, 1);
    final targetSent = await line(pending, 2, 2);
    final accepted = await line(
      pending,
      1,
      1,
      receipt: 'accepted',
      received: 5,
    );
    final uncertain = await line(pending, 1, 1, receipt: 'uncertain');
    final sent = await op('completed', day: '2026-12-30');
    await card(sent, 1, 'not_confirmed', day: '2026-12-30');
    final sentLine = await line(sent, 1, 1);
    final original = await row(moved);
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s2', 'Бета')}),
    );
    expect(preview.issues, isEmpty);
    expect(preview.changes.single.eligibleLineCount, 2);
    expect(preview.changes.single.blockedLineCount, 3);
    expect((await row(moved))['supplier_id'], 1);
    final result = await service.applyPreview(preview);
    expect(result.changedProducts, 1);
    expect(result.changedLines, 2);
    expect((await row(draftLine))['supplier_id'], 2);
    final updated = await row(moved);
    expect(updated['supplier_id'], 2);
    expect(updated['operation_id'], isNot(pending));
    for (final key in [
      'quantity',
      'uom_name_snapshot',
      'warehouse_id',
      'storage_location_id',
      'display_quantity',
      'display_uom_name_snapshot',
      'conversion_factor_snapshot',
    ]) {
      expect(updated[key], original[key]);
    }
    final dest = (await db.query(
      'business_operation_supplier_cards',
      where: 'operation_id=? AND supplier_id=2',
      whereArgs: [updated['operation_id']],
    )).single;
    expect(dest['calendar_date'], date);
    expect(dest['request_status'], 'not_sent');
    expect(
      (await db.query(
        'business_operations',
        where: 'id=?',
        whereArgs: [updated['operation_id']],
      )).single['organization_moysklad_id_snapshot'],
      'org1',
    );
    for (final id in [unrelated, accepted, uncertain, sentLine]) {
      expect((await row(id))['supplier_id'], 1);
    }
    expect((await row(targetSent))['supplier_id'], 2);
    expect(
      (await db.query(
        'business_operation_supplier_cards',
        where: 'id=?',
        whereArgs: [oldCard],
      )).single['request_status'],
      'not_sent',
    );
    expect(
      (await db.query(
        'business_operation_supplier_cards',
        where: 'id=?',
        whereArgs: [incomingCard],
      )).single['request_status'],
      'confirmed',
    );
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=1',
      )).single['supplier_id'],
      2,
    );
  });
  test('different payment organization is shown as a calendar conflict; confirmed master assignment alone is safe', () async {
    final pending = await op('completed');
    await card(pending, 1, 'not_sent');
    final id = await line(pending, 1, 1);
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s3', 'Гамма')}),
    );
    expect(preview.issues, isEmpty);
    expect(preview.changes.single.eligibleLineCount, 0);
    expect(preview.changes.single.blockedLineCount, 1);
    final result = await service.applyPreview(preview);
    expect(result.changedProducts, 1);
    expect(result.changedLines, 0);
    expect((await row(id))['supplier_id'], 1);
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=1',
      )).single['supplier_id'],
      3,
    );
  });
  test('ambiguous name, duplicate, stale and inconsistent ID/name cannot mutate any rows', () async {
    for (final bytes in [
      await edit({'p1': ('', 'Бета')}),
      await edit({'p1': ('s2', 'Гамма')}),
      await edit({'p1': ('s2', 'Бета')}, duplicate: true),
    ]) {
      final preview = await service.previewWorkbook(bytes);
      expect(preview.issues, isNotEmpty);
      await expectLater(
        service.applyPreview(preview),
        throwsA(isA<StateError>()),
      );
    }
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s2', 'Бета')}),
    );
    await db.update('product_supplier_assignments', {
      'supplier_id': 3,
    }, where: 'product_id=1');
    await expectLater(
      service.applyPreview(preview),
      throwsA(isA<StateError>()),
    );
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=1',
      )).single['supplier_id'],
      3,
    );
  });
  test(
    'moving the last pending line removes only empty unsent source card',
    () async {
      final pending = await op('completed');
      final source = await card(pending, 1, 'not_sent');
      final id = await line(pending, 1, 1);
      final preview = await service.previewWorkbook(
        await edit({'p1': ('s2', 'Бета')}),
      );
      expect(preview.issues, isEmpty);
      await service.applyPreview(preview);
      expect((await row(id))['operation_id'], pending);
      expect((await row(id))['supplier_id'], 2);
      expect(
        await db.query(
          'business_operation_supplier_cards',
          where: 'id=?',
          whereArgs: [source],
        ),
        isEmpty,
      );
      final newCard = (await db.query(
        'business_operation_supplier_cards',
        where: 'operation_id=?',
        whereArgs: [pending],
      )).single;
      expect(newCard['supplier_id'], 2);
      expect(newCard['calendar_date'], date);
      expect(newCard['request_status'], 'not_sent');
    },
  );
  test('assign unassigned; explicit removal clears master but leaves conflicting completed card', () async {
    final preview = await service.previewWorkbook(
      await edit({'p3': ('s2', 'Бета'), 'p1': ('', 'БЕЗ ПОСТАВЩИКА')}),
    );
    expect(preview.issues, isEmpty);
    expect(preview.changes.length, 2);
    await service.applyPreview(preview);
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=3',
      )).single['supplier_id'],
      2,
    );
    expect(
      await db.query('product_supplier_assignments', where: 'product_id=1'),
      isEmpty,
    );
  });
  test('ordinary target on a different operation is isolated from previously sent card', () async {
    final pending = await op('completed');
    await card(pending, 1, 'not_sent');
    final id = await line(pending, 1, 1);
    final sent = await op('completed');
    final sentCard = await card(sent, 2, 'confirmed');
    final protected = await line(sent, 2, 2);
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s2', 'Бета')}),
    );
    await service.applyPreview(preview);
    final dest = (await row(id))['operation_id'];
    expect(dest, isNot(pending));
    expect(dest, isNot(sent));
    final operation = (await db.query(
      'business_operations',
      where: 'id=?',
      whereArgs: [dest],
    )).single;
    expect(
      operation['operation_uid'].toString(),
      startsWith('calendar-split-import-'),
    );
    expect(
      (operation['updated_at'] as int),
      lessThan(DateTime(2027).millisecondsSinceEpoch),
    );
    expect((await row(protected))['operation_id'], sent);
    expect(
      (await db.query(
        'business_operation_supplier_cards',
        where: 'id=?',
        whereArgs: [sentCard],
      )).single['request_status'],
      'confirmed',
    );
  });
  test('source ordinary group with a sent sibling is not modified', () async {
    final pending = await op('completed');
    await card(pending, 1, 'not_sent');
    final id = await line(pending, 1, 1);
    final sent = await op('completed');
    await card(sent, 1, 'not_confirmed');
    await line(sent, 2, 1);
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s2', 'Бета')}),
    );
    expect(preview.changes.single.eligibleLineCount, 0);
    expect(preview.changes.single.blockedLineCount, 1);
    await service.applyPreview(preview);
    expect((await row(id))['supplier_id'], 1);
  });
  test(
    'a preview becoming past due across midnight cannot silently change plan',
    () async {
      final pending = await op('completed', day: '2026-12-28');
      await card(pending, 1, 'not_sent', day: '2026-12-28');
      final id = await line(pending, 1, 1);
      final preview = await service.previewWorkbook(
        await edit({'p1': ('s2', 'Бета')}),
      );
      expect(preview.eligibleLineCount, 1);
      clock = DateTime(2026, 12, 29);
      await expectLater(
        service.applyPreview(preview),
        throwsA(isA<StateError>()),
      );
      expect((await row(id))['supplier_id'], 1);
    },
  );
  test('extra spreadsheet column is rejected before import', () async {
    final workbook = xls.Excel.decodeBytes(await service.exportWorkbook());
    workbook['Связи']
        .cell(xls.CellIndex.indexByColumnRow(columnIndex: 8, rowIndex: 1))
        .value = xls.TextCellValue(
      'untrusted',
    );
    await expectLater(
      service.previewWorkbook(workbook.encode()!),
      throwsA(isA<FormatException>()),
    );
  });
  test(
    'standard openpyxl inline-string workbook imports without sharedStrings',
    () async {
      final bytes = await File('test/fixtures/supplier_links_inline.xlsx')
          .readAsBytes();
      final preview = await service.previewWorkbook(bytes);
      expect(preview.issues, isEmpty);
      expect(preview.changes.single.newSupplierName, 'Бета');
      await service.applyPreview(preview);
      expect(
        (await db.query(
          'product_supplier_assignments',
          where: 'product_id=1',
        )).single['supplier_id'],
        2,
      );
    },
  );
  test('export declares full dimensions for streaming Excel readers', () async {
    final archive = ZipDecoder().decodeBytes(await service.exportWorkbook());
    final main = utf8.decode(
      archive.findFile('xl/worksheets/sheet1.xml')!.content as List<int>,
    );
    final suppliers = utf8.decode(
      archive.findFile('xl/worksheets/sheet2.xml')!.content as List<int>,
    );
    expect(main, contains('dimension ref="A1:F4"'));
    expect(suppliers, contains('dimension ref="A1:B5"'));
  });
  test('physical invoice rows stay untouched by supplier import despite a pending sibling', () async {
    final physicalA = await op('completed');
    final physicalB = await op('completed');
    for (final (source, suffix) in [(physicalA, 1), (physicalB, 2)]) {
      await db.update(
        'business_operations',
        {'operation_uid': 'calendar-split-invoice-123456-$suffix'},
        where: 'id=?',
        whereArgs: [source],
      );
      await card(source, 1, 'not_sent');
    }
    final untouched = await line(physicalA, 1, 1);
    final pending = await line(physicalB, 2, 1);
    await db.update(
      'business_operation_lines',
      {'receipt_task_uid': 'physical-invoice-pending'},
      where: 'id=?',
      whereArgs: [pending],
    );
    final before = await row(untouched);
    final pendingBefore = await row(pending);
    final preview = await service.previewWorkbook(
      await edit({'p1': ('s2', '')}),
    );
    expect(preview.issues, isEmpty);
    expect(preview.changes.single.eligibleLineCount, 0);
    expect(preview.changes.single.blockedLineCount, 1);
    expect(
      preview.changes.single.blockedReasons.single,
      contains('Отдельная накладная — измените её товары вручную'),
    );
    final result = await service.applyPreview(preview);
    expect(result.changedProducts, 1);
    expect(result.changedLines, 0);
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=1',
      )).single['supplier_id'],
      2,
    );
    expect(await row(untouched), before);
    expect(await row(pending), pendingBefore);
  });
  test('already assigned target in stale workbook is no-op without editing calendar', () async {
    final pending = await op('completed');
    await card(pending, 1, 'not_sent');
    final untouched = await line(pending, 1, 1);
    final before = await row(untouched);
    final bytes = await edit({'p1': ('s2', ''), 'p2': ('s2', '')});
    await db.update('product_supplier_assignments', {
      'supplier_id': 2,
    }, where: 'product_id=1');
    final preview = await service.previewWorkbook(bytes);
    expect(preview.issues, isEmpty);
    expect(preview.changes, hasLength(1));
    expect(preview.eligibleLineCount, 0);
    expect(preview.unchangedCount, 2);
    expect(preview.alreadyAssignedCount, 1);
    final applied = await service.applyPreview(preview);
    expect(applied.changedProducts, 1);
    expect(applied.changedLines, 0);
    expect(await row(untouched), before);
    final repeated = await service.previewWorkbook(bytes);
    expect(repeated.issues, isEmpty);
    expect(repeated.changes, isEmpty);
    expect(repeated.unchangedCount, 3);
    expect(repeated.alreadyAssignedCount, 2);
    expect(await row(untouched), before);
  });

  test('stale conflicting supplier names product and actual supplier, and invalid target still blocks', () async {
    final bytes = await edit({'p1': ('s2', ''), 'p2': ('s2', '')});
    final badTarget = await edit({'p1': ('s3', 'INVALID TARGET')});
    await db.update('product_supplier_assignments', {
      'supplier_id': 3,
    }, where: 'product_id=1');
    final actualName =
        (await db.query('suppliers', where: 'id=3')).single['name'] as String;
    final productName =
        (await db.query('products', where: 'id=1')).single['name'] as String;
    final preview = await service.previewWorkbook(bytes);
    expect(preview.issues.single, contains(actualName));
    expect(preview.issues.single, contains(productName));
    expect(preview.canApply, isFalse);
    await expectLater(service.applyPreview(preview), throwsStateError);
    expect(
      (await db.query(
        'product_supplier_assignments',
        where: 'product_id=2',
      )).single['supplier_id'],
      1,
    );
    final invalid = await service.previewWorkbook(badTarget);
    expect(invalid.issues, hasLength(1));
    expect(invalid.canApply, isFalse);
  });
}
