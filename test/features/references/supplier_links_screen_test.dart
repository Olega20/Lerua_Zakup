import 'dart:io';

import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/references/data/supplier_links_service.dart';
import 'package:lerua_zakup/features/references/presentation/supplier_links_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ServiceFake extends Fake implements SupplierLinksService {
  _ServiceFake(this.preview);
  SupplierLinksPreview preview;
  int applies = 0;
  bool stale = false;
  @override
  Future<List<int>> exportWorkbook() async => [1, 2, 3];
  @override
  Future<SupplierLinksPreview> previewWorkbook(List<int> _) async => preview;
  @override
  Future<SupplierLinksImportResult> applyPreview(SupplierLinksPreview _) async {
    applies++;
    if (stale) throw StateError('Данные изменились после предпросмотра');
    return const SupplierLinksImportResult(1, 0, 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory dir;
  late AppDatabase db;
  late SupplierLinksPreview valid, invalid;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('supplier-ui-');
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: '${dir.path}/test.db',
    );
    final d = await db.database;
    await d.insert('products', {
      'id': 1,
      'moysklad_id': 'p',
      'name': 'Очень длинное наименование товара для закупки',
      'kind': 'product',
    });
    await d.insert('suppliers', {
      'id': 1,
      'moysklad_id': 's',
      'name': 'Новый поставщик с длинным названием',
    });
    final service = SupplierLinksService(db);
    final workbook = xls.Excel.decodeBytes(await service.exportWorkbook());
    final sheet = workbook['Связи'];
    sheet
        .cell(xls.CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 1))
        .value = xls.TextCellValue(
      's',
    );
    valid = await service.previewWorkbook(workbook.encode()!);
    sheet
        .cell(xls.CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 1))
        .value = xls.TextCellValue(
      'missing',
    );
    invalid = await service.previewWorkbook(workbook.encode()!);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  Future<void> show(
    WidgetTester tester,
    _ServiceFake fake, {
    bool cancel = false,
    Future<void> Function(List<int>)? share,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: child!,
        ),
        home: SupplierLinksScreen(
          service: fake,
          pickWorkbook: () async => cancel ? null : [1],
          shareWorkbook: share ?? (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final finder = find.text(text);
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        180,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'preview requires explicit confirmation, cancel never applies, success clears preview',
    (tester) async {
      final fake = _ServiceFake(valid);
      await show(tester, fake);
      await tap(tester, 'Импортировать Excel');
      expect(find.textContaining('Изменения товаров: 1'), findsOneWidget);
      expect(fake.applies, 0);
      await tap(tester, 'Применить изменения');
      expect(find.text('Подтвердить импорт?'), findsOneWidget);
      await tap(tester, 'Отмена');
      expect(fake.applies, 0);
      await tap(tester, 'Применить изменения');
      await tap(tester, 'Подтвердить');
      expect(fake.applies, 1);
      expect(find.textContaining('Изменено товаров: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('invalid workbook prevents apply and export is shareable', (
    tester,
  ) async {
    final fake = _ServiceFake(invalid);
    List<int>? shared;
    await show(tester, fake, share: (bytes) async => shared = bytes);
    await tap(tester, 'Выгрузить Excel');
    expect(shared, [1, 2, 3]);
    await tap(tester, 'Импортировать Excel');
    expect(find.textContaining('Ошибки: 1'), findsOneWidget);
    expect(find.text('Применить изменения'), findsNothing);
    expect(fake.applies, 0);
    expect(tester.takeException(), isNull);
  });
}
