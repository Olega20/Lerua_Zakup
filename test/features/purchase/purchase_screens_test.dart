import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';

class _MemoryPurchaseRepository extends PurchaseRepository {
  _MemoryPurchaseRepository() : super(database: AppDatabase());

  final Map<int, double> savedQuantities = {};
  final List<Map<String, Object?>> testLines = [
    {
      'id': 101,
      'product_name_snapshot': 'Шуруп UI',
      'uom_name_snapshot': 'шт',
      'quantity': 0.0,
      'display_quantity': 4.0,
      'display_uom_name_snapshot': 'упак',
      'custom_unit_id_snapshot': 7,
      'conversion_factor_snapshot': 10.0,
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
  }) async {
    savedQuantities[lineId] = quantity;
  }
}

Future<void> _pumpSeveral(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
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

      await tester.tap(find.text('Далее'));
      await _pumpSeveral(tester);
      expect(find.text('2 из 2'), findsOneWidget);
      expect(repository.savedQuantities[101], 7.5);

      await tester.tap(find.text('Назад'));
      await _pumpSeveral(tester);
      expect(find.text('1 из 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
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
}
