import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/transfer/data/transfer_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Future<(AppDatabase, TransferRepository)> createTransferRepository() async {
    final database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    final db = await database.database;
    Future<void> addProduct({
      required String id,
      required String name,
      int transfer = 1,
      String relevance = 'relevant',
      int archived = 0,
      int present = 1,
    }) async {
      await db.insert('products', {
        'moysklad_id': id,
        'name': name,
        'kind': 'product',
        'is_transfer': transfer,
        'relevance_status': relevance,
        'is_archived': archived,
        'is_present': present,
      });
    }

    await addProduct(id: 'transfer-1', name: 'Шуруп');
    await addProduct(id: 'transfer-2', name: 'Саморез');
    await addProduct(id: 'transfer-3', name: 'Гайка');
    await addProduct(id: 'transfer-4', name: 'Шайба');
    await addProduct(id: 'not-marked', name: 'Без маркера', transfer: 0);
    await addProduct(
      id: 'irrelevant',
      name: 'Не актуален',
      relevance: 'irrelevant',
    );
    await addProduct(id: 'archived', name: 'Архивный', archived: 1);
    await addProduct(id: 'missing', name: 'Удалён из каталога', present: 0);
    return (database, TransferRepository(database: database));
  }

  test(
    'draft contains all and only current relevant products marked for transfer',
    () async {
      final (database, repository) = await createTransferRepository();
      try {
        final id = await repository.createDraft();
        final rows = await repository.lines(id);
        expect(rows, hasLength(4));
        expect(rows.map((row) => row['product_name_snapshot']).toSet(), {
          'Шуруп',
          'Саморез',
          'Гайка',
          'Шайба',
        });
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('draft quantity is persisted and completed transfer becomes read-only history', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft();
      final row = (await repository.lines(id)).first;
      await repository.updateQuantity(
        operationId: id,
        lineId: row['id'] as int,
        quantity: 12.5,
      );
      await repository.completeDraft(id);

      final completed = await repository.completedTransfers();
      expect(completed, hasLength(1));
      final savedLines = await repository.lines(id);
      expect(savedLines.first['quantity'], 12.5);
      await expectLater(
        repository.updateQuantity(
          operationId: id,
          lineId: row['id'] as int,
          quantity: 20,
        ),
        throwsA(isA<StateError>()),
      );
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'at most three drafts can exist and deleting one frees a slot',
    () async {
      final (database, repository) = await createTransferRepository();
      try {
        final first = await repository.createDraft();
        await repository.createDraft();
        await repository.createDraft();
        expect(await repository.drafts(), hasLength(3));
        await expectLater(repository.createDraft(), throwsA(isA<StateError>()));
        await repository.deleteTransfer(first);
        await repository.createDraft();
        expect(await repository.drafts(), hasLength(3));
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('completed transfer can be deleted together with its lines', () async {
    final (database, repository) = await createTransferRepository();
    try {
      final id = await repository.createDraft();
      await repository.completeDraft(id);
      await repository.deleteTransfer(id);
      expect(await repository.completedTransfers(), isEmpty);
      expect(await repository.lines(id), isEmpty);
    } finally {
      await database.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
