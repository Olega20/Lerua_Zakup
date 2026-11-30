import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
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
    'purchase draft switches between list and one-by-one modes and saves on exit',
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
                child: const Text('Открыть закупку'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть закупку'));
      await _pumpSeveral(tester);

      expect(find.text('Шуруп UI'), findsOneWidget);
      await tester.tap(find.byTooltip('Поштучный режим'));
      await tester.pump();
      expect(find.text('1 из 2'), findsOneWidget);

      await tester.tap(find.text('Далее'));
      await tester.pump();
      expect(find.text('2 из 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pump();
      expect(find.text('Шуруп UI'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('purchase-quantity-101')),
        '7.5',
      );
      await tester.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.tap(find.byTooltip('Сохранить и выйти'));
      await _pumpSeveral(tester);

      expect(repository.savedQuantities[101], 7.5);
      expect(find.text('Открыть закупку'), findsOneWidget);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
