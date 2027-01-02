import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../mock_voice.dart';

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/features/transfer/data/transfer_repository.dart';
import 'package:lerua_zakup/features/transfer/presentation/transfer_screens.dart';

class _MemoryTransferRepository extends TransferRepository {
  _MemoryTransferRepository([AppDatabase? db])
    : super(database: db ?? AppDatabase());

  final Map<int, double> savedQuantities = {};
  final List<Map<String, Object?>> testLines = [
    {
      'id': 101,
      'product_name_snapshot': 'Шуруп UI',
      'uom_name_snapshot': 'шт',
      'quantity': 0.0,
    },
    {
      'id': 102,
      'product_name_snapshot': 'Гайка UI',
      'uom_name_snapshot': 'шт',
      'quantity': 0.0,
    },
  ];

  @override
  Future<List<Map<String, Object?>>> lines(int operationId) async =>
      testLines.map(Map<String, Object?>.from).toList();

  @override
  Future<List<Map<String, Object?>>> warehouses() async => [
    {'id': 1, 'name': 'Склад назначения'},
    {'id': 2, 'name': 'Склад источник'},
  ];

  @override
  Future<Map<String, Object?>?> operation(int operationId) async => {
    'payload_json': jsonEncode({
      'destination_warehouse_id': 1,
      'destination_warehouse_name': 'Склад назначения',
    }),
  };

  @override
  Future<void> updateQuantity({
    required int operationId,
    required int lineId,
    required double quantity,
    double? displayQuantity,
    String? displayUomName,
    int? customUnitId,
    double? conversionFactor,
  }) async {
    savedQuantities[lineId] = quantity;
  }
}

Future<void> _pumpSeveral(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

class _FailingMemoryTransferRepository extends _MemoryTransferRepository {
  @override
  Future<List<Map<String, Object?>>> drafts() async {
    throw StateError('local database unavailable');
  }

  @override
  Future<List<Map<String, Object?>>> completedTransfers() async => [];
}

class _FailingMemoryTransferRepositoryLines extends _MemoryTransferRepository {
  @override
  Future<List<Map<String, Object?>>> lines(int operationId) async {
    throw StateError('draft lines unavailable');
  }
}

class _WarehouseTransfer extends _MemoryTransferRepository {
  _WarehouseTransfer()
    : super(
        AppDatabase(
          databaseFactory: databaseFactoryFfiNoIsolate,
          databasePath: inMemoryDatabasePath,
        ),
      );
  int? source;
  @override
  Future<List<Map<String, Object?>>> drafts() async => [];
  @override
  Future<List<Map<String, Object?>>> completedTransfers() async => [];
  @override
  Future<List<Map<String, Object?>>> organizations() async => [
    {'id': 1, 'name': 'Org'},
  ];
  @override
  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> productIds,
  ) async => [];
  @override
  Future<void> updateSourceWarehouse({
    required int operationId,
    required int lineId,
    required int productId,
    required int warehouseId,
  }) async {
    source = warehouseId;
  }
}

void main() {
  testWidgets('transfer voice keeps destination and source separate', (
    tester,
  ) async {
    sqfliteFfiInit();
    final repo = _WarehouseTransfer();
    final mic = MockVoice();
    await mic.start();
    await tester.pumpWidget(
      MaterialApp(home: TransferHomeScreen(repository: repo)),
    );
    await _pumpSeveral(tester);
    await mic.event('final', 'склад склад источник', 1);
    await _pumpSeveral(tester);
    expect(find.text('Параметры перемещения'), findsOneWidget);
    expect(find.text('Склад источник'), findsOneWidget);
    expect(find.text('Продолжить'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await _pumpSeveral(tester);
    repo.testLines.first['product_id'] = 19;
    await tester.pumpWidget(
      MaterialApp(home: TransferDraftScreen(repository: repo, operationId: 5)),
    );
    await _pumpSeveral(tester);
    await tester.tap(find.text('Выбрать склад-источник'));
    await _pumpSeveral(tester);
    await mic.event('final', 'склад склад назначения', 2);
    await _pumpSeveral(tester);
    expect(repo.source, isNull);
    await mic.event('final', 'склад склад источник', 3);
    await _pumpSeveral(tester);
    expect(repo.source, 2);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'transfer input uses the inventory keypad, one-by-one navigation and autosaves',
    (tester) async {
      final repository = _MemoryTransferRepository();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => TransferDraftScreen(
                      repository: repository,
                      operationId: 1,
                    ),
                  ),
                ),
                child: const Text('Открыть операцию'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть операцию'));
      await _pumpSeveral(tester);

      expect(find.text('1 из 2'), findsOneWidget);
      expect(find.text('Перемещение'), findsOneWidget);
      expect(find.text('Шуруп UI'), findsOneWidget);
      expect(find.byType(QuantityKeyboard), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );

      await tester.tap(find.text('7'));
      await tester.tap(find.text(','));
      await tester.tap(find.text('5'));
      await tester.pump();

      await speakNext();
      await _pumpSeveral(tester);
      expect(find.text('2 из 2'), findsOneWidget);
      expect(repository.savedQuantities[101], 7.5);

      await tester.tap(find.text('Назад'));
      await _pumpSeveral(tester);
      expect(find.text('1 из 2'), findsOneWidget);
      await speakNext();
      await _pumpSeveral(tester);
      expect(find.text('2 из 2'), findsOneWidget);
      final mic = MockVoice();
      await mic.start();
      await mic.event('final', 'верни', 1);
      await _pumpSeveral(tester);
      expect(find.text('1 из 2'), findsOneWidget);
      await mic.event('final', 'вернуть', 2);
      await _pumpSeveral(tester);
      expect(find.text('1 из 2'), findsOneWidget);
      expect(repository.savedQuantities[101], 7.5);

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      expect(find.text('Гайка UI'), findsOneWidget);

      await tester.tap(find.text('Гайка UI'));
      await _pumpSeveral(tester);
      expect(find.text('2 из 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Поштучный режим'));
      await _pumpSeveral(tester);
      expect(find.text('Гайка UI'), findsOneWidget);

      await tester.tap(find.byTooltip('Сохранить и выйти'));
      await _pumpSeveral(tester);
      expect(find.text('Открыть операцию'), findsOneWidget);
      expect(repository.savedQuantities[101], 7.5);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  testWidgets('transfer editor fits a compact screen with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repository = _MemoryTransferRepository();
    const productName =
        'Длинное наименование товара для проверки компактного экрана и переноса строк';
    repository.testLines[0]['product_name_snapshot'] = productName;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: TransferDraftScreen(repository: repository, operationId: 1),
        ),
      ),
    );
    await _pumpSeveral(tester);

    expect(find.text(productName), findsOneWidget);
    expect(find.byType(QuantityKeyboard), findsOneWidget);
    expect(find.byTooltip('Сохранить и выйти'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'перемещения list shows a retryable load error instead of an empty state',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: TransferHomeScreen(
            repository: _FailingMemoryTransferRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Не удалось загрузить перемещения'), findsOneWidget);
      expect(
        find.text('Bad state: local database unavailable'),
        findsOneWidget,
      );
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.text('Завершённых перемещения пока нет'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('transfer editor shows a retryable load error', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TransferDraftScreen(
          repository: _FailingMemoryTransferRepositoryLines(),
          operationId: 1,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Не удалось открыть черновик'), findsOneWidget);
    expect(find.textContaining('draft lines unavailable'), findsOneWidget);
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('В черновике нет товаров'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
