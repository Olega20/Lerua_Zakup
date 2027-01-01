import '../../mock_voice.dart';

import 'package:lerua_zakup/core/voice.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/inventory_screens.dart';
import 'package:lerua_zakup/features/references/presentation/product_inventory_screens.dart';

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

class _MemoryInventoryHomeRepository extends _MemoryInventoryRepository {
  final organizationSync = Completer<void>();
  final warehouseSync = Completer<void>();
  final remoteInventoryLoad = Completer<List<Map<String, dynamic>>>();

  @override
  Future<List<Map<String, Object?>>> organizations() async => [
    {'id': 1, 'name': 'Организация из локальной базы'},
  ];

  @override
  Future<List<Map<String, Object?>>> warehouses() async => [
    {'id': 2, 'name': 'Склад из локальной базы'},
  ];

  @override
  Future<List<Map<String, Object?>>> storageLocations(int warehouseId) async =>
      [
        {'id': 3, 'name': 'Зона хранения'},
      ];

  @override
  Future<void> syncOrganizations() => organizationSync.future;

  @override
  Future<void> syncWarehouses() => warehouseSync.future;

  @override
  Future<List<Map<String, dynamic>>> moySkladInventories() =>
      remoteInventoryLoad.future;

  @override
  Future<int> createInventoryDraft({
    required int organizationId,
    required int warehouseId,
    required Iterable<int> storageLocationIds,
  }) async => 42;
}

class _ManyLocationsRepository extends _MemoryInventoryHomeRepository {
  Iterable<int>? createdLocationIds;

  @override
  Future<List<Map<String, Object?>>> storageLocations(int warehouseId) async =>
      List.generate(
        30,
        (i) => {'id': 100 + i, 'name': 'Место хранения номер ${i + 1}'},
      );

  @override
  Future<int> createInventoryDraft({
    required int organizationId,
    required int warehouseId,
    required Iterable<int> storageLocationIds,
  }) async {
    createdLocationIds = storageLocationIds.toList();
    return 42;
  }
}

class _FailingInventoryHomeRepository extends _MemoryInventoryHomeRepository {
  @override
  Future<List<Map<String, Object?>>> inventorySessions() async {
    throw StateError('local inventory database unavailable');
  }
}

class _FailingLocationsRepository extends _MemoryInventoryHomeRepository {
  var requests = 0;
  @override
  Future<List<Map<String, Object?>>> storageLocations(int warehouseId) async {
    requests++;
    if (requests == 1) throw StateError('Storage unavailable');
    return [
      {'id': 3, 'name': 'Shelf'},
    ];
  }
}

class _CatalogSelectionRepository extends _MemoryInventoryHomeRepository {
  @override
  Future<List<Map<String, Object?>>> warehouses() async => [
    {'id': 2, 'name': 'Warehouse', 'moysklad_id': 'warehouse-id'},
  ];
  @override
  Future<List<Map<String, Object?>>> products({
    String search = '',
    String? status,
    String? operationFilter,
    bool archived = false,
    String? warehouseMoyskladId,
  }) async => [
    if (search.isEmpty || search == 'Alpha')
      {'id': 1, 'name': 'Alpha', 'uom_name': 'kg'},
    if (search.isEmpty || search == 'Beta')
      {'id': 2, 'name': 'Beta', 'uom_name': 'kg'},
  ];
  @override
  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> ids,
  ) async => [];
}

void main() {
  testWidgets('voice warehouse to inventory entry uses cached data', (
    tester,
  ) async {
    final mic = MockVoice();
    await mic.start();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: InventoryHomeScreen(repository: _MemoryInventoryHomeRepository()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await mic.event('final', 'Склад Склад из локальной базы', 1);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.textContaining('Все места хранения?'), findsOneWidget);
    await mic.event('final', 'да', 2);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.text('Товар UI'), findsOneWidget);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'inventory draft can be created while remote refresh is still pending',
    (tester) async {
      final repository = _MemoryInventoryHomeRepository();
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;

      await tester.pumpWidget(
        MaterialApp(home: InventoryHomeScreen(repository: repository)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(repository.organizationSync.isCompleted, isFalse);
      expect(repository.warehouseSync.isCompleted, isFalse);
      expect(repository.remoteInventoryLoad.isCompleted, isFalse);

      await tester.tap(find.text('Новая'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Организация из локальной базы'), findsOneWidget);
      expect(find.text('Склад из локальной базы'), findsOneWidget);
      expect(find.text('Зона хранения'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Создать'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Товар UI'), findsOneWidget);
      expect(repository.organizationSync.isCompleted, isFalse);
      expect(repository.warehouseSync.isCompleted, isFalse);
      expect(repository.remoteInventoryLoad.isCompleted, isFalse);

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  testWidgets(
    'inventory home remains usable on a compact enlarged-text screen',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: InventoryHomeScreen(
              repository: _MemoryInventoryHomeRepository(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Инвентаризация'), findsOneWidget);
      expect(find.text('Новая'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'inventory setup keeps first label and actions visible with many locations',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final repository = _ManyLocationsRepository();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: InventoryHomeScreen(repository: repository),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Новая'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      final dialog = find.byType(InventorySetupDialog);
      final scroll = find.descendant(
        of: dialog,
        matching: find.byType(SingleChildScrollView),
      );
      final label = find.text('Организация');
      final create = find.widgetWithText(FilledButton, 'Создать');
      final cancel = find.widgetWithText(TextButton, 'Отмена');
      final viewport = tester.getRect(scroll);
      final createBefore = tester.getRect(create);
      final cancelBefore = tester.getRect(cancel);
      expect(tester.getRect(label).top, greaterThanOrEqualTo(viewport.top));
      expect(viewport.bottom, lessThanOrEqualTo(createBefore.top));
      expect(viewport.bottom, lessThanOrEqualTo(cancelBefore.top));
      expect(create.hitTestable(), findsOneWidget);
      expect(cancel.hitTestable(), findsOneWidget);

      final last = find.widgetWithText(
        CheckboxListTile,
        'Место хранения номер 30',
      );
      await tester.ensureVisible(last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(last.hitTestable(), findsOneWidget);
      // Checkbox/ListTile fills are Ink features painted on their
      // nearest Material. The viewport must own that Material.
      expect(
        tester.element(last).findAncestorWidgetOfExactType<Material>(),
        isNot(
          same(
            tester.element(create).findAncestorWidgetOfExactType<Material>(),
          ),
        ),
      );
      expect(tester.getRect(last).bottom, lessThanOrEqualTo(viewport.bottom));
      expect(tester.getRect(create), createBefore);
      expect(tester.getRect(cancel), cancelBefore);
      await tester.tap(last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(create);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(repository.createdLocationIds, hasLength(29));
      expect(repository.createdLocationIds, isNot(contains(129)));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'inventory home distinguishes local load errors from an empty list',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: InventoryHomeScreen(
            repository: _FailingInventoryHomeRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.text('Не удалось загрузить локальные данные'),
        findsOneWidget,
      );
      expect(
        find.text('Bad state: local inventory database unavailable'),
        findsOneWidget,
      );
      expect(find.text('Повторить'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'storage-list failure remains distinct from empty warehouse and retries safely',
    (tester) async {
      final repo = _FailingLocationsRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InventorySetupDialog(
              repository: repo,
              organizations: const [
                {'id': 1, 'name': 'Org'},
              ],
              warehouses: const [
                {'id': 2, 'name': 'Warehouse'},
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Storage unavailable'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Создать'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.text('Shelf'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Создать'))
            .onPressed,
        isNotNull,
      );
    },
  );
  testWidgets(
    'catalog search cannot keep hidden selected products for bulk edits',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: InventoryCatalogScreen(
            repository: _CatalogSelectionRepository(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Alpha'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Снять выделение'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Beta');
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsNothing);
      expect(find.widgetWithText(ListTile, 'Beta'), findsOneWidget);
      expect(find.byTooltip('Снять выделение'), findsNothing);
    },
  );
}
