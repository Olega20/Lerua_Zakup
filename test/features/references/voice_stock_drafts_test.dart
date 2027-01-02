import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/voice.dart';
import 'package:lerua_zakup/core/storage/secure_token_store.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_dispatcher.dart';
import 'package:lerua_zakup/features/connectivity/data/api_task_repository.dart';
import 'package:lerua_zakup/features/connectivity/data/moysklad_api_client.dart';
import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/inventory_screens.dart';
import 'package:lerua_zakup/features/transfer/data/transfer_repository.dart';
import 'package:lerua_zakup/features/transfer/presentation/transfer_screens.dart';

import '../../mock_voice.dart';

class _NoToken implements SecureTokenStore {
  @override
  Future<String?> readToken() async => null;
  @override
  Future<void> writeToken(String token) async => throw StateError('offline');
  @override
  Future<void> deleteToken() async => throw StateError('offline');
}

Future<
  ({
    AppDatabase database,
    ReferenceDataRepository inventory,
    TransferRepository transfer,
    int inventoryId,
    int transferId,
  })
>
fixture() async {
  final database = AppDatabase(
    databaseFactory: databaseFactoryFfiNoIsolate,
    databasePath: inMemoryDatabasePath,
  );
  final db = await database.database;
  final target = await db.insert('warehouses', {
    'name': 'Линейная 2Ф',
    'moysklad_id': 'w1',
  });
  final source = await db.insert('warehouses', {
    'name': 'Линейная 2К2',
    'moysklad_id': 'w2',
  });
  final org = await db.insert('organizations', {
    'name': 'Организация',
    'moysklad_id': 'o1',
  });
  final place = await db.insert('storage_locations', {
    'warehouse_id': target,
    'name': 'Полка',
    'created_at': 1,
    'updated_at': 1,
  });
  for (final (name, id) in [
    ('Черри', 'p1'),
    ('Помидор', 'p2'),
    ('Помидор замороженный', 'p3'),
  ]) {
    final product = await db.insert('products', {
      'name': name,
      'moysklad_id': id,
      'kind': 'product',
      'uom_name': 'кг',
      'relevance_status': 'relevant',
      'is_transfer': 1,
    });
    await db.insert('product_storage_assignments', {
      'product_id': product,
      'warehouse_id': target,
      'storage_location_id': place,
      'assigned_at': 1,
    });
  }
  final inventory = ReferenceDataRepository(
    database: database,
    api: ApiTaskDispatcher(
      repository: ApiTaskRepository(database: database),
      apiClient: MoySkladApiClient(),
      tokenStore: _NoToken(),
      internet: const Stream<bool>.empty(),
    ),
  );
  final transfer = TransferRepository(database: database);
  final inventoryId = await inventory.createInventoryDraft(
    organizationId: org,
    warehouseId: target,
    storageLocationIds: [place],
  );
  final transferId = await transfer.createDraft(
    destinationWarehouseId: target,
    organizationMoyskladId: 'o1',
    organizationName: 'Организация',
  );
  final unit = await db.insert('custom_units', {
    'name': 'пак',
    'created_at': 1,
    'updated_at': 1,
  });
  for (final line in await transfer.lines(transferId)) {
    if (line['product_name_snapshot'] == 'Черри') {
      await db.insert('product_custom_units', {
        'product_id': line['product_id'],
        'custom_unit_id': unit,
        'base_quantity': 0.5,
        'updated_at': 1,
      });
    }
    if (line['product_name_snapshot'] != 'Помидор') {
      await transfer.updateSourceWarehouse(
        operationId: transferId,
        lineId: line['id'] as int,
        productId: line['product_id'] as int,
        warehouseId: source,
      );
    }
  }
  return (
    database: database,
    inventory: inventory,
    transfer: transfer,
    inventoryId: inventoryId,
    transferId: transferId,
  );
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
  }
}

void main() {
  sqfliteFfiInit();
  testWidgets(
    'inventory final voice writes base counts and explicit zero, rejects ambiguous and incompatible rows before writing',
    (tester) async {
      final f = (await tester.runAsync(fixture))!;
      addTearDown(f.database.close);
      final mic = MockVoice();
      await mic.start();
      await voice.setDataEntry(true);
      await tester.pumpWidget(
        MaterialApp(
          home: InventorySessionScreen(
            repository: f.inventory,
            sessionId: f.inventoryId,
          ),
        ),
      );
      await settle(tester);
      await mic.event('final', 'Черри 3 кг, помидор замороженный 0 кг', 1);
      await settle(tester);
      final rows = (await tester.runAsync(
        () => f.inventory.inventoryLines(f.inventoryId),
      ))!;
      expect(
        rows.singleWhere(
          (r) => r['product_name_snapshot'] == 'Черри',
        )['actual_quantity'],
        3,
      );
      expect(
        rows.singleWhere(
          (r) => r['product_name_snapshot'] == 'Помидор замороженный',
        )['actual_quantity'],
        0,
      );
      await mic.event('final', 'Черри 4 кг, пом 2 кг', 2);
      await settle(tester);
      await mic.event('final', 'Черри 8 паков', 3);
      await settle(tester);
      await mic.event('final', 'Черри 9 кг отправить', 4);
      await settle(tester);
      await voice.setDataEntry(false);
      await mic.event('final', 'Черри 11 кг', 5);
      await settle(tester);
      final after = (await tester.runAsync(
        () => f.inventory.inventoryLines(f.inventoryId),
      ))!;
      expect(
        after.singleWhere(
          (r) => r['product_name_snapshot'] == 'Черри',
        )['actual_quantity'],
        3,
      );
      expect(
        after.singleWhere(
          (r) => r['product_name_snapshot'] == 'Помидор',
        )['actual_quantity'],
        isNull,
      );
    },
  );

  testWidgets(
    'transfer voice writes existing pack factor but rejects unselected source and unit mismatch',
    (tester) async {
      final f = (await tester.runAsync(fixture))!;
      addTearDown(f.database.close);
      final mic = MockVoice();
      await mic.start();
      await voice.setDataEntry(true);
      await tester.pumpWidget(
        MaterialApp(
          home: TransferDraftScreen(
            repository: f.transfer,
            operationId: f.transferId,
          ),
        ),
      );
      await settle(tester);
      await mic.event('final', 'Черри 3 пака, помидор замороженный 2 кг', 1);
      await settle(tester);
      var rows = (await tester.runAsync(() => f.transfer.lines(f.transferId)))!;
      final cherry = rows.singleWhere(
        (r) => r['product_name_snapshot'] == 'Черри',
      );
      expect(cherry['quantity'], 1.5);
      expect(cherry['display_quantity'], 3);
      expect(cherry['display_uom_name_snapshot'], 'пак');
      expect(
        rows.singleWhere(
          (r) => r['product_name_snapshot'] == 'Помидор замороженный',
        )['quantity'],
        2,
      );
      await mic.event('final', 'Черри 4 пака, помидор 2 кг', 2);
      await settle(tester);
      await mic.event('final', 'Черри 8 литров', 3);
      await settle(tester);
      rows = (await tester.runAsync(() => f.transfer.lines(f.transferId)))!;
      expect(
        rows.singleWhere(
          (r) => r['product_name_snapshot'] == 'Черри',
        )['quantity'],
        1.5,
      );
      expect(
        rows.singleWhere(
          (r) => r['product_name_snapshot'] == 'Помидор',
        )['quantity'],
        0,
      );
    },
  );
  test(
    'inventory atomic phrase rejects wrong unit and completed state',
    () async {
      final f = await fixture();
      addTearDown(f.database.close);
      final rows = await f.inventory.inventoryLines(f.inventoryId);
      final values = [
        (lineId: rows.first['id'] as int, quantity: 3.0, unit: 'кг'),
        (lineId: rows.last['id'] as int, quantity: 7.0, unit: 'литр'),
      ];
      await expectLater(
        f.inventory.saveVoiceInventoryCounts(
          sessionId: f.inventoryId,
          values: values,
          stillValid: () => true,
        ),
        throwsStateError,
      );
      expect(
        (await f.inventory.inventoryLines(f.inventoryId))
            .every((row) => row['actual_quantity'] == null),
        isTrue,
      );
      var validityChecks = 0;
      await expectLater(
        f.inventory.saveVoiceInventoryCounts(
          sessionId: f.inventoryId,
          values: values.take(1).toList(),
          stillValid: () => ++validityChecks < 4,
        ),
        throwsStateError,
      );
      expect(
        (await f.inventory.inventoryLines(f.inventoryId))
            .every((row) => row['actual_quantity'] == null),
        isTrue,
      );
      await (await f.database.database).update(
        'inventory_sessions',
        {'status': 'completed'},
        where: 'id=?',
        whereArgs: [f.inventoryId],
      );
      await expectLater(
        f.inventory.saveVoiceInventoryCounts(
          sessionId: f.inventoryId,
          values: values.take(1).toList(),
          stillValid: () => true,
        ),
        throwsStateError,
      );
      expect(
        (await f.inventory.inventoryLines(f.inventoryId))
            .every((row) => row['actual_quantity'] == null),
        isTrue,
      );
    },
  );

  test('transfer atomic phrase rolls back changed source and prohibits completed record', () async {
    final f = await fixture();
    addTearDown(f.database.close);
    final rows = await f.transfer.lines(f.transferId);
    final cherry = rows.singleWhere(
      (r) => r['product_name_snapshot'] == 'Черри',
    );
    final tomato = rows.singleWhere(
      (r) => r['product_name_snapshot'] == 'Помидор',
    );
    final source = cherry['warehouse_id'] as int;
    final destination =
        (await (await f.database.database).query(
              'warehouses',
              where: 'moysklad_id=?',
              whereArgs: ['w1'],
            )).single['id']
            as int;
    final values = [
      (
        lineId: cherry['id'] as int,
        sourceWarehouseId: source,
        quantity: 3.0,
        displayQuantity: 3.0,
        displayUomName: 'кг',
        customUnitId: null as int?,
        conversionFactor: 1.0,
      ),
      (
        lineId: tomato['id'] as int,
        sourceWarehouseId: source,
        quantity: 7.0,
        displayQuantity: 7.0,
        displayUomName: 'кг',
        customUnitId: null as int?,
        conversionFactor: 1.0,
      ),
    ];
    await expectLater(
      f.transfer.updateVoiceDraftQuantities(
        operationId: f.transferId,
        destinationWarehouseId: destination,
        values: values,
        stillValid: () => true,
      ),
      throwsStateError,
    );
    expect(
      (await f.transfer.lines(f.transferId)).every((r) => r['quantity'] == 0),
      isTrue,
    );
    var validityChecks = 0;
    await expectLater(
      f.transfer.updateVoiceDraftQuantities(
        operationId: f.transferId,
        destinationWarehouseId: destination,
        values: values.take(1).toList(),
        stillValid: () => ++validityChecks < 4,
      ),
      throwsStateError,
    );
    expect(
      (await f.transfer.lines(f.transferId)).every((r) => r['quantity'] == 0),
      isTrue,
    );
    await (await f.database.database).update(
      'business_operations',
      {'business_status': 'completed'},
      where: 'id=?',
      whereArgs: [f.transferId],
    );
    await expectLater(
      f.transfer.updateVoiceDraftQuantities(
        operationId: f.transferId,
        destinationWarehouseId: destination,
        values: values.take(1).toList(),
        stillValid: () => true,
      ),
      throwsStateError,
    );
    expect(
      (await f.transfer.lines(f.transferId)).every((r) => r['quantity'] == 0),
      isTrue,
    );
  });
}
