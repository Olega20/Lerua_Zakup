import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/inventory_screens.dart';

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

class _FailingInventoryRepository extends _MemoryInventoryRepository {
  @override
  Future<List<Map<String, Object?>>> inventoryLines(int sessionId) async {
    throw StateError('inventory database unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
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
}
