import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/core/widgets/custom_units.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'custom unit is global while conversion and favorite are per product',
    () async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final first = await db.insert('products', {
          'moysklad_id': 'p1',
          'name': 'product one',
          'kind': 'product',
        });
        final second = await db.insert('products', {
          'moysklad_id': 'p2',
          'name': 'product two',
          'kind': 'product',
        });
        final repository = CustomUnitsRepository(database: database);

        final pack = await repository.saveForProduct(
          productId: first,
          name: 'pack',
          baseQuantity: 2.5,
        );
        expect(pack['base_quantity'], 2.5);
        expect(pack['is_favorite'], 1);

        final secondUnits = await repository.unitsForProduct(second);
        expect(secondUnits, hasLength(1));
        expect(secondUnits.single['name'], 'pack');
        expect(secondUnits.single['is_configured'], 0);
        expect(secondUnits.single['base_quantity'], isNull);

        final configured = await repository.saveForProduct(
          productId: second,
          name: 'pack',
          baseQuantity: 1.25,
        );
        expect(configured['id'], pack['id']);
        expect(configured['base_quantity'], 1.25);

        await repository.saveForProduct(
          productId: first,
          name: 'box',
          baseQuantity: 10,
        );
        final firstUnits = await repository.unitsForProduct(first);
        final favorite = firstUnits.singleWhere(
          (unit) => unit['is_favorite'] == 1,
        );
        expect(favorite['name'], 'box');
        expect(
          firstUnits.singleWhere(
            (unit) => unit['name'] == 'pack',
          )['base_quantity'],
          2.5,
        );

        await repository.updateFactor(
          productId: first,
          customUnitId: pack['id'] as int,
          baseQuantity: 3,
        );
        expect(
          (await repository.unitsForProduct(first))
              .singleWhere((unit) => unit['name'] == 'pack')['base_quantity'],
          3,
        );

        await repository.removeFromProduct(first, pack['id'] as int);
        expect(
          (await repository.unitsForProduct(first))
              .where((unit) => unit['name'] == 'pack')
              .single['is_configured'],
          0,
        );
        expect(
          (await repository.unitsForProduct(second))
              .singleWhere((unit) => unit['name'] == 'pack')['name'],
          'pack',
        );
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
