import 'package:lerua_zakup/core/voice.dart';

import '../../mock_voice.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';

class _MemoryPurchaseRepository extends PurchaseRepository {
  _MemoryPurchaseRepository() : super(database: AppDatabase());

  final Map<int, double> savedQuantities = {};
  final Map<
    int,
    ({
      int? customUnitId,
      double? conversionFactor,
      String? customUnitName,
      bool? useBaseUnit,
    })
  >
  savedUnitSnapshots = {};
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
  Future<void> updateQuantity({
    required int operationId,
    required int lineId,
    required double quantity,
    double? displayQuantity,
    String? displayUomName,
    int? customUnitId,
    double? conversionFactor,
    String? customUnitName,
    bool? useBaseUnit,
  }) async {
    savedQuantities[lineId] = quantity;
    savedUnitSnapshots[lineId] = (
      customUnitId: customUnitId,
      conversionFactor: conversionFactor,
      customUnitName: customUnitName,
      useBaseUnit: useBaseUnit,
    );
    final index = testLines.indexWhere((line) => line['id'] == lineId);
    if (index >= 0) {
      final line = testLines[index];
      line['quantity'] = quantity;
      line['display_quantity'] = displayQuantity ?? quantity;
      line['display_uom_name_snapshot'] = displayUomName;
      line['custom_unit_id_snapshot'] = customUnitId;
      line['conversion_factor_snapshot'] = conversionFactor;
      if (customUnitName != null) {
        line['custom_uom_name_snapshot'] = customUnitName;
      }
      if (useBaseUnit != null) {
        line['use_base_unit_snapshot'] = useBaseUnit ? 1 : 0;
      }
    }
  }
}

Future<void> _pumpSeveral(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

class _FailingMemoryPurchaseRepository extends _MemoryPurchaseRepository {
  @override
  Future<List<Map<String, Object?>>> drafts() async {
    throw StateError('local database unavailable');
  }

  @override
  Future<List<Map<String, Object?>>> completedPurchases() async => [];
}

class _FailingMemoryPurchaseRepositoryLines extends _MemoryPurchaseRepository {
  @override
  Future<List<Map<String, Object?>>> lines(int operationId) async {
    throw StateError('draft lines unavailable');
  }
}

void main() {
  testWidgets('voice back saves current draft once', (tester) async {
    final repo = _MemoryPurchaseRepository();
    final mic = MockVoice();
    await mic.start();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      PurchaseDraftScreen(repository: repo, operationId: 1),
                ),
              ),
              child: const Text('draft'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('draft'));
    await _pumpSeveral(tester);
    await tester.tap(find.text('7'));
    await tester.pump();
    await mic.event('final', 'Назад');
    await mic.event('final', 'Назад');
    await _pumpSeveral(tester);
    expect(repo.savedQuantities[101], 7);
    expect(find.text('draft'), findsOneWidget);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'purchase input uses the inventory keypad, one-by-one navigation and autosaves',
    (tester) async {
      final repository = _MemoryPurchaseRepository();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PurchaseDraftScreen(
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
      expect(find.text('Шуруп UI'), findsOneWidget);
      expect(find.text('шт'), findsOneWidget);
      expect(find.text('упак'), findsNothing);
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

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      // A pinned keyboard must reserve space rather than cover the list.
      expect(
        tester.getRect(find.byType(ListView)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(TextField)).top),
      );
      expect(find.text('Гайка UI'), findsOneWidget);
      expect(find.byType(QuantityKeyboard), findsOneWidget);

      await tester.tap(find.text('Гайка UI'));
      await _pumpSeveral(tester);
      expect(find.text('2 из 2'), findsOneWidget);
      await tester.tap(find.text('4'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '4',
      );
      expect(repository.savedQuantities[102], 4);

      await tester.tap(find.byTooltip('Поштучный режим'));
      await _pumpSeveral(tester);
      expect(find.text('Гайка UI'), findsOneWidget);
      expect(find.byType(QuantityKeyboard), findsOneWidget);

      await tester.tap(find.byTooltip('Сохранить и выйти'));
      await _pumpSeveral(tester);
      expect(find.text('Открыть операцию'), findsOneWidget);
      expect(repository.savedQuantities[101], 7.5);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'completed purchase defaults to custom units and can switch to base units',
    (tester) async {
      final repository = _MemoryPurchaseRepository();
      repository.testLines
        ..removeAt(1)
        ..[0].addAll({
          'product_id': 33,
          'uom_name_snapshot': 'кг',
          'quantity': 30.0,
          'display_quantity': 30.0,
          'display_uom_name_snapshot': 'кг',
          'custom_unit_id_snapshot': 7,
          'conversion_factor_snapshot': 10.0,
          'custom_uom_name_snapshot': 'пак',
          // Existing records from the old receiving screen have no explicit
          // mode flag; after migration they must default to custom units.
        });

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PurchaseDraftScreen(
                      repository: repository,
                      operationId: 1,
                      isCompletedRecord: true,
                    ),
                  ),
                ),
                child: const Text('Открыть приёмку закупки'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть приёмку закупки'));
      await _pumpSeveral(tester);

      expect(find.text('Редактирование закупки'), findsOneWidget);
      expect(find.textContaining('3 пак'), findsOneWidget);
      await tester.tap(find.byTooltip('Поштучный режим'));
      await _pumpSeveral(tester);
      await tester.tap(find.byType(Checkbox));
      await _pumpSeveral(tester);
      expect(find.textContaining('30 кг'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '30',
      );

      await tester.tap(find.byTooltip('Сохранить и выйти'));
      await _pumpSeveral(tester);
      expect(repository.savedQuantities[101], 30);
      expect(repository.savedUnitSnapshots[101]?.customUnitId, 7);
      expect(repository.savedUnitSnapshots[101]?.conversionFactor, 10);
      expect(repository.savedUnitSnapshots[101]?.customUnitName, 'пак');
      expect(repository.savedUnitSnapshots[101]?.useBaseUnit, isTrue);

      await tester.tap(find.text('Открыть приёмку закупки'));
      await _pumpSeveral(tester);
      expect(find.textContaining('30 кг'), findsOneWidget);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  testWidgets('purchase editor fits a compact screen with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repository = _MemoryPurchaseRepository();
    const productName =
        'Длинное наименование товара для проверки компактного экрана и переноса строк';
    repository.testLines[0]['product_name_snapshot'] = productName;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: PurchaseDraftScreen(repository: repository, operationId: 1),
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
    'закупки list shows a retryable load error instead of an empty state',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PurchaseHomeScreen(
            repository: _FailingMemoryPurchaseRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Не удалось загрузить закупки'), findsOneWidget);
      expect(
        find.text('Bad state: local database unavailable'),
        findsOneWidget,
      );
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.text('Завершённых закупки пока нет'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('purchase editor shows a retryable load error', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseDraftScreen(
          repository: _FailingMemoryPurchaseRepositoryLines(),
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
