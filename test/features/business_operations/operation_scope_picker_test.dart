import 'dart:convert';

import 'package:lerua_zakup/features/business_operations/presentation/operation_scope_picker.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/order/data/order_repository.dart';
import 'package:lerua_zakup/features/order/presentation/order_screens.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';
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

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 350));
  }
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder.hitTestable());
  await tester.pump();
}

// Large text can make a single warehouse card taller than the viewport.
// Scroll by actual gestures until the intended touch target is accessible.
Future<void> _scrollToHit(
  WidgetTester tester,
  Finder target,
  Finder scrollable,
) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    if (target.hitTestable().evaluate().isNotEmpty) return;
    final viewport = tester.getRect(scrollable);
    final targetY = target.evaluate().isEmpty
        ? viewport.bottom + 50
        : tester.getRect(target).center.dy;
    final dy = targetY < viewport.center.dy ? 70.0 : -70.0;
    await tester.drag(scrollable, Offset(0, dy));
    await tester.pump(const Duration(milliseconds: 350));
  }
  final position = tester.state<ScrollableState>(scrollable).position;
  fail(
    'Could not scroll to $target with viewport ${position.viewportDimension}, position ${position.pixels} of ${position.maxScrollExtent}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late AppDatabase database;
  late int warehouseA;
  late int warehouseB;
  late int shelfA1;
  late int shelfA2;
  late int shelfB1;

  setUp(() async {
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await database.database;
    warehouseA = await db.insert('warehouses', {
      'moysklad_id': 'warehouse-a',
      'name': 'Warehouse A',
    });
    warehouseB = await db.insert('warehouses', {
      'moysklad_id': 'warehouse-b',
      'name': 'Warehouse B',
    });
    await db.insert('warehouses', {
      'moysklad_id': 'warehouse-c',
      'name': 'Warehouse C',
    });
    Future<int> addShelf(int warehouse, String name, int order) async {
      final shelf = await db.insert('storage_locations', {
        'warehouse_id': warehouse,
        'name': name,
        'sort_order': order,
        'created_at': 1,
        'updated_at': 1,
      });
      final product = await db.insert('products', {
        'moysklad_id': 'product-$shelf',
        'name': 'Product $shelf',
        'kind': 'product',
        'uom_name': 'kg',
        'is_purchase': 1,
        'is_order': 1,
        'relevance_status': 'relevant',
      });
      await db.insert('product_storage_assignments', {
        'product_id': product,
        'warehouse_id': warehouse,
        'storage_location_id': shelf,
        'assigned_at': 1,
      });
      return shelf;
    }

    shelfA1 = await addShelf(warehouseA, 'Shelf A1', 1);
    shelfA2 = await addShelf(warehouseA, 'Shelf A2', 2);
    shelfB1 = await addShelf(warehouseB, 'Shelf B1', 1);
  });

  tearDown(() => database.close());

  testWidgets(
    'warehouse search expands matching shelves without changing selection',
    (tester) async {
      Map<int, Set<int>>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await OperationScopePicker.showLoaded(
                    context,
                    [
                      {'id': 1, 'name': 'Склад А'},
                      {'id': 2, 'name': 'Склад Б'},
                    ],
                    {
                      1: [
                        {'id': 11, 'name': 'Холодное место'},
                      ],
                      2: [
                        {'id': 22, 'name': 'Сухое место'},
                      ],
                    },
                    {
                      1: {11},
                      2: {22},
                    },
                    null,
                  );
                },
                child: const Text('Выбор'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Выбор'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('warehouse-location-search')),
        'Холодное',
      );
      await tester.pumpAndSettle();
      expect(find.text('Холодное место'), findsOneWidget);
      expect(find.text('Склад Б'), findsNothing);
      expect(find.textContaining('2 склада'), findsOneWidget);
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();
      expect(result, {
        1: {11},
        2: {22},
      });
    },
  );

  Finder warehouseTile(String name) =>
      find.widgetWithText(CheckboxListTile, name);
  Finder shelfTile(String name) => find.widgetWithText(CheckboxListTile, name);
  Finder arrow(String tooltip) => find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
    description: 'IconButton with tooltip "$tooltip"',
  );
  Finder expand(String name) => arrow('Развернуть места хранения: $name');
  Finder collapse(String name) => arrow('Свернуть места хранения: $name');

  Future<void> openPicker(WidgetTester tester, String label) async {
    await _waitFor(tester, find.text(label));
    await _tap(tester, find.text(label));
    await _waitFor(tester, find.byType(AlertDialog));
    final list = find.descendant(
      of: find.byKey(const ValueKey('warehouse-location-list')),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );
    await tester.scrollUntilVisible(
      warehouseTile('Warehouse A'),
      100,
      scrollable: list,
    );
    expect(shelfTile('Shelf A1'), findsNothing);
    expect(shelfTile('Shelf A2'), findsNothing);
    expect(shelfTile('Shelf B1'), findsNothing);
    expect(
      tester.widget<CheckboxListTile>(warehouseTile('Warehouse A')).value,
      isTrue,
    );
    await tester.scrollUntilVisible(
      warehouseTile('Warehouse B'),
      100,
      scrollable: list,
    );
    expect(
      tester.widget<CheckboxListTile>(warehouseTile('Warehouse B')).value,
      isTrue,
    );
    await tester.scrollUntilVisible(
      warehouseTile('Warehouse A'),
      -100,
      scrollable: list,
    );
    expect(tester.takeException(), isNull);
  }

  Future<void> expectDraft(
    WidgetTester tester,
    String type,
    Set<int> warehouses,
    Set<int> locations,
  ) async {
    final screen = type == 'purchase' ? PurchaseDraftScreen : OrderDraftScreen;
    await _waitFor(tester, find.byType(screen));
    final result = await tester.runAsync(() async {
      final db = await database.database;
      final operation = (await db.query(
        'business_operations',
        where: 'operation_type=?',
        whereArgs: [type],
      )).single;
      final lines = await db.query(
        'business_operation_lines',
        where: 'operation_id=?',
        whereArgs: [operation['id']],
      );
      return (operation: operation, lines: lines);
    });
    final payload = jsonDecode(
      result!.operation['payload_json'] as String,
    ) as Map<String, dynamic>;
    expect((payload['selected_location_ids'] as List).toSet(), locations);
    expect((payload['selected_warehouse_ids'] as List).toSet(), warehouses);
    expect(
      result.lines.map((line) => line['storage_location_id']).toSet(),
      locations,
    );
    expect(result.lines, hasLength(locations.length));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets(
    'new purchase starts collapsed, retains partial selection on collapse and reopen, then creates only selected products',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: PurchaseHomeScreen(
            repository: PurchaseRepository(database: database),
          ),
        ),
      );

      await openPicker(tester, 'Новая закупка');
      await _tap(tester, expand('Warehouse A'));
      expect(shelfTile('Shelf A1'), findsOneWidget);
      expect(shelfTile('Shelf A2'), findsOneWidget);
      expect(shelfTile('Shelf B1'), findsNothing);
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A1')).value,
        isTrue,
      );
      await _tap(tester, shelfTile('Shelf A2'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A2')).value,
        isFalse,
      );
      await _tap(tester, collapse('Warehouse A'));
      expect(shelfTile('Shelf A1'), findsNothing);
      expect(find.text('1 из 2 мест хранения'), findsOneWidget);
      await _tap(tester, expand('Warehouse A'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A1')).value,
        isTrue,
      );
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A2')).value,
        isFalse,
      );
      await _tap(tester, collapse('Warehouse A'));

      await _tap(tester, warehouseTile('Warehouse B'));
      expect(
        tester.widget<CheckboxListTile>(warehouseTile('Warehouse B')).value,
        isFalse,
      );
      // Expanding must not select a warehouse, including one-location warehouses.
      await _tap(tester, expand('Warehouse B'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf B1')).value,
        isFalse,
      );
      await _tap(tester, collapse('Warehouse B'));
      expect(
        tester.widget<CheckboxListTile>(warehouseTile('Warehouse B')).value,
        isFalse,
      );

      // Empty warehouses cannot create an empty scope or silently enable Continue.
      await _tap(tester, warehouseTile('Warehouse A'));
      expect(
        tester.widget<CheckboxListTile>(warehouseTile('Warehouse A')).value,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Продолжить'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<CheckboxListTile>(warehouseTile('Warehouse C')).onChanged,
        isNull,
      );
      await _tap(tester, expand('Warehouse A'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A1')).value,
        isFalse,
      );
      await _tap(tester, shelfTile('Shelf A1'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A1')).value,
        isTrue,
      );
      await _tap(tester, collapse('Warehouse A'));
      await _tap(tester, find.text('Продолжить'));
      await expectDraft(tester, 'purchase', {warehouseA}, {shelfA1});
    },
  );

  testWidgets(
    'new order on a narrow phone starts collapsed on each opening and accepts all default selections without expansion',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: OrderHomeScreen(
            repository: OrderRepository(database: database),
          ),
        ),
      );

      await openPicker(tester, 'Новый заказ');
      await _tap(tester, expand('Warehouse A'));
      expect(shelfTile('Shelf A1'), findsOneWidget);
      await _tap(tester, shelfTile('Shelf A1'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A1')).value,
        isFalse,
      );
      await _tap(tester, find.text('Отмена'));
      await tester.pump(const Duration(milliseconds: 350));
      await openPicker(tester, 'Новый заказ');
      await _tap(tester, find.text('Продолжить'));
      await expectDraft(
        tester,
        'order',
        {warehouseA, warehouseB},
        {shelfA1, shelfA2, shelfB1},
      );
    },
  );

  testWidgets(
    'long Russian warehouse and Continue remain accessible at 320dp with 160 percent text',
    (tester) async {
      const longName = 'Линейная 2К2 — склад охлаждённой продукции';
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      await tester.runAsync(() async {
        final db = await database.database;
        await db.update(
          'warehouses',
          {'name': longName},
          where: 'id=?',
          whereArgs: [warehouseA],
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: PurchaseHomeScreen(
            repository: PurchaseRepository(database: database),
          ),
        ),
      );
      await _waitFor(tester, find.text('Новая закупка'));
      await _tap(tester, find.text('Новая закупка'));
      await _waitFor(tester, find.byType(AlertDialog));
      final list = find.descendant(
        of: find.byKey(const ValueKey('warehouse-location-list')),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      expect(
        tester.state<ScrollableState>(list).position.viewportDimension,
        greaterThanOrEqualTo(120),
      );
      await _scrollToHit(tester, expand(longName), list);
      expect(shelfTile('Shelf A1'), findsNothing);
      final warehouse = warehouseTile(longName);
      expect(tester.widget<CheckboxListTile>(warehouse).value, isTrue);
      expect(
        tester.getRect(warehouse).right,
        lessThanOrEqualTo(tester.getRect(expand(longName)).left),
      );
      await _tap(tester, expand(longName));
      expect(shelfTile('Shelf A1'), findsOneWidget);
      await _scrollToHit(tester, shelfTile('Shelf A2'), list);
      await _tap(tester, shelfTile('Shelf A2'));
      expect(
        tester.widget<CheckboxListTile>(shelfTile('Shelf A2')).value,
        isFalse,
      );
      await _scrollToHit(tester, collapse(longName), list);
      await _tap(tester, collapse(longName));
      expect(shelfTile('Shelf A1'), findsNothing);
      final confirm = find.widgetWithText(FilledButton, 'Продолжить');
      expect(confirm.hitTestable(), findsOneWidget);
      expect(tester.getRect(confirm).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      await _tap(tester, confirm);
      await expectDraft(
        tester,
        'purchase',
        {warehouseA, warehouseB},
        {shelfA1, shelfB1},
      );
    },
  );
}
