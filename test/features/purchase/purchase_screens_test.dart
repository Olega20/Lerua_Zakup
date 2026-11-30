import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  testWidgets(
    'purchase draft switches between list and one-by-one modes and saves on exit',
    (tester) async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      final db = await database.database;
      await db.insert('products', {
        'moysklad_id': 'purchase-ui-1',
        'name': 'Шуруп UI',
        'kind': 'product',
        'is_purchase': 1,
        'relevance_status': 'relevant',
        'is_archived': 0,
        'is_present': 1,
      });
      await db.insert('products', {
        'moysklad_id': 'purchase-ui-2',
        'name': 'Гайка UI',
        'kind': 'product',
        'is_purchase': 1,
        'relevance_status': 'relevant',
        'is_archived': 0,
        'is_present': 1,
      });
      final repository = PurchaseRepository(database: database);
      final operationId = await repository.createDraft();
      final lines = await repository.lines(operationId);
      final firstLineId = lines.first['id'] as int;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PurchaseDraftScreen(
                      repository: repository,
                      operationId: operationId,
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
      await tester.pumpAndSettle(timeout: const Duration(seconds: 2));

      expect(find.text('Шуруп UI'), findsOneWidget);
      await tester.tap(find.byTooltip('Поштучный режим'));
      await tester.pumpAndSettle(timeout: const Duration(seconds: 2));
      expect(find.text('1 из 2'), findsOneWidget);

      await tester.tap(find.text('Далее'));
      await tester.pumpAndSettle(timeout: const Duration(seconds: 2));
      expect(find.text('2 из 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Список товаров'));
      await tester.pumpAndSettle(timeout: const Duration(seconds: 2));
      expect(find.text('Шуруп UI'), findsOneWidget);

      await tester.enterText(
        find.byKey(ValueKey('purchase-quantity-$firstLineId')),
        '7.5',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.tap(find.byTooltip('Сохранить и выйти'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle(timeout: const Duration(seconds: 2));

      final saved = await repository.lines(operationId);
      expect(saved.first['quantity'], 7.5);
      expect(find.text('Открыть закупку'), findsOneWidget);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
