import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/custom_units.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 300));
      return;
    }
  }
  fail('Widget did not appear: $finder');
}

class _PurchaseWithUnits extends PurchaseRepository {
  _PurchaseWithUnits(AppDatabase database, this.productId)
    : super(database: database);
  final int productId;
  @override
  Future<List<Map<String, Object?>>> lines(int operationId) async => [
    {
      'id': 101,
      'product_id': productId,
      'product_name_snapshot': 'Мука',
      'uom_name_snapshot': 'кг',
      'quantity': 0.0,
      'warehouse_name_snapshot': 'Линейная 2Ф',
      'supplier_name_snapshot': 'Поставщик',
    },
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late AppDatabase database;
  late CustomUnitsRepository repository;
  late int first;
  late int second;
  late int packId;
  late int boxId;

  setUp(() async {
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await database.database;
    first = await db.insert('products', {
      'moysklad_id': 'unit-first',
      'name': 'Мука',
      'kind': 'product',
      'uom_name': 'кг',
    });
    second = await db.insert('products', {
      'moysklad_id': 'unit-second',
      'name': 'Сахар',
      'kind': 'product',
      'uom_name': 'кг',
    });
    repository = CustomUnitsRepository(database: database);
    packId =
        (await repository.saveForProduct(
              productId: first,
              name: 'пак',
              baseQuantity: 2.5,
            ))['id']
            as int;
    boxId =
        (await repository.saveForProduct(
              productId: second,
              name: 'короб',
              baseQuantity: 10,
            ))['id']
            as int;
  });
  tearDown(() => database.close());

  Future<void> openEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ProductCustomUnitsEditor(
            repository: repository,
            productId: second,
            baseUnit: 'кг',
          ),
        ),
      ),
    );
    await _waitFor(tester, find.text('1 короб = 10 кг'));
  }

  testWidgets(
    'product card selects existing global unit and sets per-product factor',
    (tester) async {
      await openEditor(tester);
      await tester.tap(find.text('Выбрать существующую'));
      await _waitFor(tester, find.text('пак'));
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('короб'),
        ),
        findsNothing,
      );
      await tester.tap(find.text('пак'));
      await _waitFor(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), '1,25');
      await tester.tap(find.text('Сохранить'));
      await _waitFor(tester, find.text('1 пак = 1.25 кг'));
      await tester.runAsync(() async {
        final rows = await repository.unitsForProduct(second);
        expect(rows, hasLength(2));
        final pack = rows.singleWhere((r) => r['id'] == packId);
        expect(pack['base_quantity'], 1.25);
        expect(pack['is_favorite'], 1);
        expect(rows.singleWhere((r) => r['id'] == boxId)['base_quantity'], 10);
        final original = await repository.unitsForProduct(first);
        expect(
          original.singleWhere((r) => r['id'] == packId)['base_quantity'],
          2.5,
        );
        final db = await database.database;
        expect(await db.query('custom_units'), hasLength(2));
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('cancel and separate creation do not alter existing unit links', (
    tester,
  ) async {
    await openEditor(tester);
    await tester.tap(find.text('Выбрать существующую'));
    await _waitFor(tester, find.text('пак'));
    await tester.tap(find.text('пак'));
    await _waitFor(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), '0');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.text('1 пак = 0 кг'), findsNothing);
    await tester.tap(find.byTooltip('Создать новую единицу'));
    await _waitFor(tester, find.byType(TextField).first);
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).first, 'мешок');
    await tester.enterText(find.byType(TextField).last, '5');
    await tester.tap(find.text('Добавить'));
    await _waitFor(tester, find.text('1 мешок = 5 кг'));
    await tester.runAsync(() async {
      final rows = await repository.unitsForProduct(second);
      expect(rows.singleWhere((r) => r['id'] == packId)['is_configured'], 0);
      expect(rows.singleWhere((r) => r['id'] == boxId)['base_quantity'], 10);
      expect(rows.singleWhere((r) => r['name'] == 'мешок')['base_quantity'], 5);
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'creating an existing name with different case cannot duplicate the unit',
    (tester) async {
      await openEditor(tester);
      await tester.tap(find.byIcon(Icons.add));
      await _waitFor(tester, find.byType(TextField).first);
      await tester.enterText(find.byType(TextField).first, 'ПАК');
      await tester.enterText(find.byType(TextField).last, '7');
      await tester.tap(find.text('Добавить'));
      await _waitFor(tester, find.textContaining('Единица уже существует'));
      await tester.runAsync(() async {
        final rows = await repository.unitsForProduct(second);
        expect(rows, hasLength(2));
        expect(rows.singleWhere((r) => r['id'] == packId)['is_configured'], 0);
        expect(rows.singleWhere((r) => r['id'] == boxId)['base_quantity'], 10);
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'purchase unit picker retains selected coefficient after dialog closes',
    (tester) async {
      Map<String, Object?>? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => CustomUnitSelector(
                repository: repository,
                productId: first,
                baseUnit: 'кг',
                selectedUnit: selected,
                onChanged: (unit) => setState(() => selected = unit),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Единица: кг'));
      await _waitFor(tester, find.text('короб'));
      await tester.tap(find.text('короб'));
      await _waitFor(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), '4,5');
      await tester.tap(find.text('Сохранить'));
      await _waitFor(tester, find.text('Единица: короб'));
      expect(selected?['id'], boxId);
      expect(selected?['base_quantity'], 4.5);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'purchase plus creates and selects new unit without a dialog lifecycle error',
    (tester) async {
      Map<String, Object?>? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => CustomUnitSelector(
                repository: repository,
                productId: first,
                baseUnit: 'кг',
                selectedUnit: selected,
                onChanged: (unit) => setState(() => selected = unit),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Создать единицу измерения'));
      await _waitFor(tester, find.byType(TextField).first);
      await tester.enterText(find.byType(TextField).first, 'мешок');
      await tester.enterText(find.byType(TextField).last, '5');
      await tester.tap(find.text('Создать'));
      await _waitFor(tester, find.text('Единица: мешок'));
      expect(selected?['base_quantity'], 5.0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('purchase list action and unit buttons have breathing room', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: PurchaseDraftScreen(
          repository: _PurchaseWithUnits(database, first),
          operationId: 1,
        ),
      ),
    );
    await _waitFor(tester, find.text('Единица: пак'));
    expect(
      tester.getRect(find.byTooltip('Список товаров')).right,
      lessThanOrEqualTo(356),
    );
    final select = tester.getRect(
      find.ancestor(
        of: find.text('Единица: пак'),
        matching: find.byWidgetPredicate((w) => w is OutlinedButton),
      ),
    );
    final edit = tester.getRect(
      find.byTooltip('Изменить пересчёт для этого товара'),
    );
    final add = tester.getRect(find.byTooltip('Создать единицу измерения'));
    expect(edit.left - select.right, greaterThanOrEqualTo(4));
    expect(add.left - edit.right, greaterThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
  });
}
