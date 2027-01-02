import '../../mock_voice.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/inventory_screens.dart';
import 'package:lerua_zakup/features/references/presentation/reference_screens.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_task.dart';

class _TokenStore implements SecureTokenStore {
  @override
  Future<String?> readToken() async => 'test-token';

  @override
  Future<void> writeToken(String token) async {}

  @override
  Future<void> deleteToken() async {}
}

class _MemoryInventoryRepository extends ReferenceDataRepository {
  _MemoryInventoryRepository() : this._(AppDatabase());

  _MemoryInventoryRepository._(AppDatabase database)
    : super(
        database: database,
        api: ApiTaskDispatcher(
          repository: ApiTaskRepository(database: database),
          apiClient: MoySkladApiClient(),
          tokenStore: _TokenStore(),
          internet: const Stream<bool>.empty(),
        ),
      );

  final List<Map<String, Object?>> lines = [
    {
      'id': 1,
      'product_name_snapshot': 'Товар UI',
      'expected_stock': 7,
      'actual_quantity': null,
      'uom_name_snapshot': 'шт',
      'include_in_inventory': 1,
    },
  ];

  final List<Map<String, Object?>> sessions = [
    {
      'id': 42,
      'status': 'draft',
      'warehouse_name_snapshot': 'Склад UI',
      'organization_name_snapshot': 'Организация UI',
    },
  ];

  @override
  Future<List<Map<String, Object?>>> inventoryLines(int sessionId) async =>
      lines.map(Map<String, Object?>.from).toList();

  @override
  Future<List<Map<String, Object?>>> inventorySessions() async =>
      sessions.map(Map<String, Object?>.from).toList();

  @override
  Future<void> saveInventoryCount(int lineId, double? quantity) async {
    final lineIndex = lines.indexWhere((line) => line['id'] == lineId);
    if (lineIndex < 0) {
      throw StateError('Строка инвентаризации не найдена');
    }
    lines[lineIndex] = {...lines[lineIndex], 'actual_quantity': quantity};
  }
}

class _GuardedInventoryRepository extends _MemoryInventoryRepository {
  int syncCalls = 0;
  int resolveCalls = 0;
  final writes = <(int, double?)>[];
  Completer<void>? waitForSave;
  Set<int>? zeroIds;
  @override
  Future<void> saveInventoryCount(int lineId, double? quantity) async {
    writes.add((lineId, quantity));
    final pending = waitForSave;
    if (pending != null) await pending.future;
    await super.saveInventoryCount(lineId, quantity);
  }

  @override
  Future<void> resolveSkippedInventoryLines(
    int sessionId, {
    required Set<int> zeroLineIds,
  }) async {
    resolveCalls++;
    zeroIds = zeroLineIds;
  }

  @override
  Future<void> syncInventorySession(
    int sessionId, {
    Set<int>? zeroLineIds,
    Set<int>? expectedSkippedLineIds,
  }) async {
    syncCalls++;
  }
}

class _FailingInventoryRepository extends _MemoryInventoryRepository {
  @override
  Future<List<Map<String, Object?>>> inventoryLines(int sessionId) async {
    throw StateError('inventory database unavailable');
  }
}

class _InventoryTasksRepo extends Fake implements ApiTaskRepository {
  @override
  Future<List<ApiTask>> listTaskSummaries({
    String? logicalQueue,
    Set<ApiTaskStatus>? statuses,
    int limit = 200,
  }) async => [
    ApiTask(
      id: 1,
      uid: 'inventory-uid',
      type: 'inventory_create',
      logicalQueue: 'inventory',
      status: ApiTaskStatus.uncertain,
      fifoSequence: 1,
      request: {},
      attemptsCount: 1,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];
  @override
  Future<bool> requiresResumeConfirmation() async => false;
}

class _InventoryTasksApi extends Fake implements ApiTaskDispatcher {
  @override
  final repository = _InventoryTasksRepo();
  @override
  Future<bool> isGloballyPaused() async => false;
  @override
  Future<bool> isQueuePaused(String queue) async => false;
}

class _RemotePositionRepository extends _MemoryInventoryRepository {
  int edits = 0;
  double? expected;
  String? expectedProduct;
  @override
  Future<List<Map<String, dynamic>>> moySkladInventoryPositions(
    String inventoryId,
  ) async => [
    {
      'id': 'missing',
      'assortment': {'name': 'Missing count'},
    },
    {
      'id': 'valid',
      'quantity': 3.0,
      'assortment': {
        'name': 'Valid count',
        'meta': {
          'href':
              'https://api.moysklad.ru/api/remap/1.2/entity/product/product-id',
        },
        'uom': {'name': 'kg'},
      },
    },
  ];
  @override
  Future<void> updateMoySkladInventoryPosition({
    required String inventoryId,
    required String positionId,
    required String productName,
    required double quantity,
    required String documentName,
    double? expectedQuantity,
    String? expectedProductId,
  }) async {
    edits++;
    expected = expectedQuantity;
    expectedProduct = expectedProductId;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'inventory shows current storage location in editor and list and spaces rows',
    (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _MemoryInventoryRepository();
      repository.lines[0]['storage_location_name'] = 'Верхняя полка';
      repository.lines.add({
        ...repository.lines.single,
        'id': 2,
        'product_name_snapshot': 'Лосось на киш',
        'storage_location_name': 'Холодильник',
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: InventorySessionScreen(repository: repository, sessionId: 42),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Верхняя полка'), findsOneWidget);
      expect(find.textContaining('Склад UI'), findsWidgets);
      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Верхняя полка'), findsOneWidget);
      expect(find.textContaining('Холодильник'), findsOneWidget);
      final first = find.widgetWithText(ListTile, 'Товар UI');
      final second = find.widgetWithText(ListTile, 'Лосось на киш');
      expect(
        tester.getRect(second).top - tester.getRect(first).bottom,
        greaterThanOrEqualTo(3.9),
      );
      final search = find.byKey(const ValueKey('inventory-list-search'));
      expect(
        tester.element(first).findAncestorWidgetOfExactType<Material>(),
        isNot(
          same(
            tester.element(search).findAncestorWidgetOfExactType<Material>(),
          ),
        ),
        reason: 'List tile Ink must be clipped inside its own viewport',
      );
      await tester.enterText(search, 'ло ки');
      await tester.pump();
      expect(first, findsNothing);
      expect(second, findsOneWidget);
      await tester.tap(second);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Холодильник'), findsOneWidget);
      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<ListTile>(second).selected, isTrue);
      expect(second.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'inventory list permits wrapping beyond two lines with accurate status',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _MemoryInventoryRepository();
      const name = 'Масло сливочное 82,5 процента высшее качество';
      repository.lines[0]['product_name_snapshot'] = name;
      repository.lines[0]['actual_quantity'] = 1.5;
      await tester.pumpWidget(
        MaterialApp(
          home: InventorySessionScreen(repository: repository, sessionId: 42),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byIcon(Icons.list_alt));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final title = tester.widget<Text>(find.text(name));
      expect(title.maxLines == null || title.maxLines! >= 3, isTrue);
      expect(find.textContaining('Расхождение'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'inventory list prefix search selects the original row and preserves its scroll anchor',
    (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _MemoryInventoryRepository();
      repository.lines.addAll(
        List.generate(
          40,
          (i) => {
            'id': i + 2,
            'product_name_snapshot': i == 30
                ? '\u041c\u0430\u0441\u043b\u043e \u0441\u043b\u0438\u0432\u043e\u0447\u043d\u043e\u0435 \u0432\u044b\u0441\u0448\u0435\u0435 \u043a\u0430\u0447\u0435\u0441\u0442\u0432\u043e'
                : 'Product $i',
            'expected_stock': 7,
            'actual_quantity': null,
            'uom_name_snapshot': 'pc',
            'include_in_inventory': 1,
          },
        ),
      );
      final name = repository.lines[31]['product_name_snapshot'] as String;
      await tester.pumpWidget(
        MaterialApp(
          home: InventorySessionScreen(repository: repository, sessionId: 42),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byIcon(Icons.list_alt));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(
        find.byKey(const ValueKey('inventory-list-search')),
        '\u043c\u0430 \u0441\u043b\u0438 \u0432\u044b',
      );
      await tester.pump();
      expect(find.text(name), findsOneWidget);
      expect(find.text('Product 0'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, name));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(QuantityKeyboard), findsOneWidget);
      expect(find.text(name), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '1').first);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, ',').first);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '5').first);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byIcon(Icons.list_alt));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final selected = find.widgetWithText(ListTile, name);
      expect(selected, findsOneWidget);
      expect(tester.widget<ListTile>(selected).selected, isTrue);
      expect(selected.hitTestable(), findsOneWidget);
      expect(repository.lines[31]['actual_quantity'], 1.5);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('inventory-list-search')),
            )
            .controller!
            .text,
        'ма сли вы',
      );
    },
  );

  testWidgets(
    'inventory keypad saves counts and list mode remains switchable',
    (tester) async {
      final repository = _MemoryInventoryRepository();
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;

      await tester.pumpWidget(
        MaterialApp(
          home: InventorySessionScreen(repository: repository, sessionId: 42),
        ),
      );
      // Do not use pumpAndSettle: the focused read-only quantity field
      // keeps its cursor blink animation alive, so the tree never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Товар UI'), findsOneWidget);
      expect(find.text('Инвентаризация'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '1').first);
      await tester.pump();
      await tester.pump();
      expect(
        repository.lines.single['actual_quantity'],
        1,
        reason: 'Keypad count was not passed to the repository',
      );

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Товар UI'), findsOneWidget);
      expect(find.textContaining('Факт: 1 шт'), findsOneWidget);

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  testWidgets('inventory session shows a retryable load error', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: InventorySessionScreen(
          repository: _FailingInventoryRepository(),
          sessionId: 42,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Не удалось загрузить инвентаризацию'), findsOneWidget);
    expect(
      find.textContaining('inventory database unavailable'),
      findsOneWidget,
    );
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('В инвентаризации нет товаров'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inventory editor fits a compact screen with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repository = _MemoryInventoryRepository();
    const productName =
        'Длинное наименование товара для проверки компактного экрана и переноса строк';
    repository.lines.single['product_name_snapshot'] = productName;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: InventorySessionScreen(repository: repository, sessionId: 42),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text(productName), findsOneWidget);
    expect(find.byType(QuantityKeyboard), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  Future<void> pumpInventory(
    WidgetTester tester,
    _MemoryInventoryRepository repo,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: InventorySessionScreen(repository: repo, sessionId: 42),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> advance(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets(
    'voice previous returns to preceding inventory item without leaving draft',
    (tester) async {
      final repo = _GuardedInventoryRepository();
      repo.lines.add({
        ...repo.lines.first,
        'id': 2,
        'product_name_snapshot': 'Second',
      });
      repo.lines.add({
        ...repo.lines.first,
        'id': 3,
        'product_name_snapshot': 'Third',
      });
      await pumpInventory(tester, repo);
      final mic = MockVoice();
      await mic.start();
      await mic.event('final', 'далее', 1);
      await advance(tester);
      await mic.event('final', 'далее', 2);
      await advance(tester);
      expect(find.text('Third'), findsOneWidget);
      await mic.event('final', 'вернуть', 3);
      await advance(tester);
      expect(find.text('Second'), findsOneWidget);
      await mic.event('final', 'верни', 4);
      await advance(tester);
      expect(find.text('Товар UI'), findsOneWidget);
      await mic.event('final', 'верните', 5);
      await advance(tester);
      expect(find.text('Товар UI'), findsOneWidget);
      expect(repo.syncCalls, 0);
      expect(repo.writes, isEmpty);
    },
  );

  testWidgets(
    'skipped inventory rows preselected explicitly and cancelling final send leaves draft untouched',
    (tester) async {
      final repo = _GuardedInventoryRepository();
      repo.lines.insert(0, {
        ...repo.lines.single,
        'id': 2,
        'product_name_snapshot': 'Already counted',
        'actual_quantity': 4.0,
      });
      await pumpInventory(tester, repo);
      await speakNext();
      await advance(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Синхронизировать'));
      await advance(tester);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(find.text('Выбрано к обнулению: 1 из 1'), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await advance(tester);
      expect(find.text('Выбрано к обнулению: 0 из 1'), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await advance(tester);
      await tester.tap(find.text('Да, обнулить отмеченные'));
      await advance(tester);
      expect(find.textContaining('2 позиц'), findsOneWidget);
      expect(repo.resolveCalls, 0);
      await tester.tap(find.text('Продолжить позже'));
      await advance(tester);
      expect(repo.syncCalls, 0);
      expect(repo.resolveCalls, 0);
      expect(repo.lines.last['actual_quantity'], isNull);
    },
  );
  testWidgets(
    'inventory list mode hides keypad and tapping another row opens correct editor',
    (tester) async {
      final repo = _GuardedInventoryRepository();
      repo.lines.add({
        ...repo.lines.single,
        'id': 2,
        'product_name_snapshot': 'Next product',
      });
      await pumpInventory(tester, repo);
      await tester.tap(find.byTooltip('Список товаров'));
      await advance(tester);
      expect(find.byType(QuantityKeyboard), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Next product'));
      await advance(tester);
      expect(find.byType(QuantityKeyboard), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '2').first);
      await advance(tester);
      expect(repo.lines.first['actual_quantity'], isNull);
      expect(repo.lines.last['actual_quantity'], 2);
    },
  );
  testWidgets(
    'inventory navigation and writes remain bound to original row during pending autosave',
    (tester) async {
      final repo = _GuardedInventoryRepository();
      repo.lines.add({
        ...repo.lines.first,
        'id': 2,
        'product_name_snapshot': 'Second',
      });
      repo.lines.add({
        ...repo.lines.first,
        'id': 3,
        'product_name_snapshot': 'Third',
      });
      repo.waitForSave = Completer<void>();
      await pumpInventory(tester, repo);
      await tester.tap(find.widgetWithText(FilledButton, '1').first);
      await tester.pump();
      final next = find.widgetWithText(FilledButton, 'Далее');
      await tester.tap(next);
      await tester.pump();
      expect(tester.widget<FilledButton>(next).onPressed, isNull);
      repo.waitForSave!.complete();
      await advance(tester);
      expect(find.text('Second'), findsOneWidget);
      expect(repo.writes.where((write) => write.$1 == 2), isEmpty);
      expect(repo.lines.first['actual_quantity'], 1);
    },
  );
  testWidgets(
    'sync_failed inventory is read only and offers reconciliation rather than edits',
    (tester) async {
      final repo = _GuardedInventoryRepository();
      repo.sessions.single['status'] = 'sync_failed';
      repo.sessions.single['sync_error'] = 'Проверьте документ';
      repo.lines.single['actual_quantity'] = 2.0;
      await pumpInventory(tester, repo);
      expect(find.byType(QuantityKeyboard), findsNothing);
      expect(find.textContaining('Проверьте документ'), findsOneWidget);
      expect(find.text('Проверить отправку'), findsOneWidget);
      expect(repo.writes, isEmpty);
    },
  );
  testWidgets(
    'uncertain inventory write queue cannot force confirmation or repeat',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: ApiTasksScreen(api: _InventoryTasksApi())),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Действия с задачей'));
      await tester.pumpAndSettle();
      expect(find.text('Подтвердить выполнение'), findsNothing);
      expect(find.text('Подтвердить отсутствие'), findsNothing);
      expect(find.text('Сверить в разделе «Инвентаризация»'), findsOneWidget);
    },
  );
  testWidgets(
    'remote inventory missing count cannot invent zero and update uses exact original quantity',
    (tester) async {
      final repo = _RemotePositionRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: MoySkladInventoryScreen(
            repository: repo,
            inventory: const {'id': 'invoice', 'name': 'Inventory'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Missing count'));
      await tester.pumpAndSettle();
      expect(find.byType(QuantityKeyboard), findsNothing);
      expect(repo.edits, 0);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Valid count'));
      await advance(tester);
      expect(find.text('Было: 3.0 kg'), findsOneWidget);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.edits, 1);
      expect(repo.expected, 3.0);
      expect(repo.expectedProduct, 'product-id');
      expect(tester.takeException(), isNull);
    },
  );
}
