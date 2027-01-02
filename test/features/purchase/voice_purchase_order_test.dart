import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/voice.dart';
import 'package:lerua_zakup/core/widgets/custom_units.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';
import 'package:lerua_zakup/features/business_operations/domain/voice_draft_entry.dart';
import 'package:lerua_zakup/features/order/data/order_repository.dart';
import 'package:lerua_zakup/features/order/presentation/order_screens.dart';
import 'package:lerua_zakup/features/purchase/data/purchase_repository.dart';
import 'package:lerua_zakup/features/purchase/presentation/purchase_screens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../mock_voice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('local draft transaction rejects ambiguous warehouses and rolls back on session change', () async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(database.close);
    final db = await database.database;
    final scopes = <int, Set<int>>{};
    final product = await db.insert('products', {
      'moysklad_id': 'cherry',
      'name': 'Черри',
      'kind': 'product',
      'uom_name': 'кг',
      'is_purchase': 1,
      'is_order': 1,
      'relevance_status': 'relevant',
    });
    for (final name in ['Линейная 2Ф', 'Линейная 2К2']) {
      final warehouse = await db.insert('warehouses', {
        'moysklad_id': name,
        'name': name,
      });
      final location = await db.insert('storage_locations', {
        'warehouse_id': warehouse,
        'name': 'Холодильник',
        'created_at': 1,
        'updated_at': 1,
      });
      await db.insert('product_storage_assignments', {
        'product_id': product,
        'warehouse_id': warehouse,
        'storage_location_id': location,
        'assigned_at': 1,
      });
      scopes[warehouse] = {location};
    }
    final repo = PurchaseRepository(database: database);
    for (final order in [false, true]) {
      var ticks = 0;
      final orderRepo = OrderRepository(database: database);
      await expectLater(
        order
            ? orderRepo.createVoiceDraft(
                selectedLocationsByWarehouse: scopes,
                stillValid: () => ++ticks < 5,
              )
            : repo.createVoiceDraft(
                selectedLocationsByWarehouse: scopes,
                stillValid: () => ++ticks < 5,
              ),
        throwsStateError,
      );
      expect(ticks, 5);
      expect(await db.query('business_operations'), isEmpty);
      expect(await db.query('business_operation_lines'), isEmpty);
    }
    final operation = await repo.createDraft(
      selectedLocationsByWarehouse: scopes,
    );
    final before = await repo.lines(operation);
    Future<List<VoiceDraftUpdate>> apply(String words, bool Function() valid) =>
        applyVoiceDraftEntries(
          database: database,
          operationId: operation,
          operationType: 'purchase',
          text: words,
          rows: before,
          currentLineId: before.first['id'] as int,
          stillValid: valid,
        );
    await expectLater(
      apply('черри 2 кг', () => true),
      throwsA(isA<VoiceDraftRejection>()),
    );
    expect(await repo.lines(operation), before);
    var checks = 0;
    await expectLater(
      apply('черри 2 кг склад 2Ф, черри 3 кг склад 2К2', () => ++checks < 5),
      throwsA(isA<VoiceDraftRejection>()),
    );
    expect(
      checks,
      5,
      reason: 'Cancellation reached the second write inside one transaction',
    );
    expect(await repo.lines(operation), before);
    final applied = await apply('черри 2 кг склад 2F', () => true);
    expect(applied, hasLength(1));
    final after = await repo.lines(operation);
    expect(
      after.singleWhere(
        (r) => r['warehouse_name_snapshot'] == 'Линейная 2Ф',
      )['quantity'],
      2,
    );
    expect(
      after.singleWhere(
        (r) => r['warehouse_name_snapshot'] == 'Линейная 2К2',
      )['quantity'],
      0,
    );
  });
  for (final order in [false, true]) {
    testWidgets(
      '${order ? "Заказ" : "Закупка"}: spoken quantities use linked units, refuse entire invalid batch, remain draft',
      (tester) async {
        final (database, purchase, orders, id) = (await tester.runAsync(
          () async {
            final database = AppDatabase(
              databaseFactory: databaseFactoryFfi,
              databasePath: inMemoryDatabasePath,
            );
            final purchase = PurchaseRepository(database: database);
            final orders = OrderRepository(database: database);
            final db = await database.database;
            final wh = await db.insert('warehouses', {
              'moysklad_id': 'w',
              'name': 'Линейная 2Ф',
            });
            final loc = await db.insert('storage_locations', {
              'warehouse_id': wh,
              'name': 'Холодильник',
              'created_at': 1,
              'updated_at': 1,
            });
            for (final (name, uom) in [
              ('Помидоры черри', 'кг'),
              ('Помидор', 'кг'),
            ]) {
              final p = await db.insert('products', {
                'moysklad_id': name,
                'name': name,
                'kind': 'product',
                'uom_name': uom,
                'is_purchase': 1,
                'is_order': 1,
                'relevance_status': 'relevant',
              });
              await db.insert('product_storage_assignments', {
                'product_id': p,
                'warehouse_id': wh,
                'storage_location_id': loc,
                'assigned_at': 1,
              });
              if (name.endsWith('черри')) {
                await CustomUnitsRepository(database: database)
                    .saveForProduct(productId: p, name: 'пак', baseQuantity: 4);
              }
            }
            final scopes = {
              wh: {loc},
            };
            final id = order
                ? await orders.createDraft(selectedLocationsByWarehouse: scopes)
                : await purchase.createDraft(
                    selectedLocationsByWarehouse: scopes,
                  );
            return (database, purchase, orders, id);
          },
        ))!;
        final mic = MockVoice();
        await mic.start();
        await voice.setDataEntry(true);
        addTearDown(() => voice.setDataEntry(false));
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [VoiceRoutes()],
            home: order
                ? OrderDraftScreen(repository: orders, operationId: id)
                : PurchaseDraftScreen(repository: purchase, operationId: id),
          ),
        );
        Future<void> wait() async {
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () async =>
                  Future<void>.delayed(const Duration(milliseconds: 35)),
            );
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        Future<Map<String, Map<String, Object?>>> snapshot() async {
          final rows = (await tester.runAsync(
            () => order ? orders.lines(id) : purchase.lines(id),
          ))!;
          return {
            for (final row in rows) row['product_name_snapshot'] as String: row,
          };
        }

        await wait();
        expect(find.text('В черновике нет товаров'), findsNothing);
        await tester.runAsync(
          () => mic.event('final', 'черри 3 пака, помидор 2 кг', 1),
        );
        await wait();
        var rows = await snapshot();
        expect(rows['Помидоры черри']!['quantity'], 12);
        expect(rows['Помидоры черри']!['display_quantity'], 3);
        expect(rows['Помидоры черри']!['custom_unit_id_snapshot'], isNotNull);
        expect(rows['Помидор']!['quantity'], 2);
        expect(
          tester
              .widget<QuantityKeyboard>(find.byType(QuantityKeyboard))
              .controller
              .text,
          '2',
        );
        await tester.runAsync(
          () => mic.event('final', 'черри 5 паков, помидор 4 пака', 2),
        );
        await wait();
        expect(
          await snapshot(),
          rows,
          reason: 'Unlinked package: whole phrase must leave prior quantities unchanged',
        );
        await tester.runAsync(
          () => mic.event('final', 'черри 2 пака, черри 5 паков', 3),
        );
        await wait();
        expect(
          await snapshot(),
          rows,
          reason: 'One item cannot receive conflicting quantities in the same phrase',
        );
        await tester.runAsync(() => mic.event('final', 'черри 3 пака', 4));
        await wait();
        expect(
          await snapshot(),
          rows,
          reason: 'Repeated quantity must replace, not add',
        );
        await tester.runAsync(() => mic.event('final', 'черри 2 кг', 5));
        await wait();
        rows = await snapshot();
        expect(rows['Помидоры черри']!['quantity'], 2);
        expect(rows['Помидоры черри']!['display_quantity'], 2);
        expect(rows['Помидоры черри']!['custom_unit_id_snapshot'], isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [VoiceRoutes()],
            home: order
                ? OrderDraftScreen(repository: orders, operationId: id)
                : PurchaseDraftScreen(repository: purchase, operationId: id),
          ),
        );
        await wait();
        await tester.runAsync(() => mic.event('final', 'черри 7', 6));
        await wait();
        rows = await snapshot();
        expect(
          rows['Помидоры черри']!['quantity'],
          7,
          reason: 'Explicit base unit survives reopening the draft with a favorite package.',
        );
        expect(rows['Помидоры черри']!['custom_unit_id_snapshot'], isNull);
        await tester.runAsync(() async {
          final db = await database.database;
          final record = (await db.query(
            'business_operations',
            where: 'id=?',
            whereArgs: [id],
          )).single;
          expect(record['business_status'], 'draft');
          // Status may have changed outside this screen. Voice must not edit a completed document.
          await db.update(
            'business_operations',
            {'business_status': 'completed'},
            where: 'id=?',
            whereArgs: [id],
          );
        });
        await tester.runAsync(() => mic.event('final', 'черри 9 кг', 7));
        await wait();
        expect(await snapshot(), rows);
        await voice.stop();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(database.close);
      },
    );
  }
}
