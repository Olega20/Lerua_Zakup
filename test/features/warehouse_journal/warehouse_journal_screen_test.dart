import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/presentation/warehouse_journal_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  testWidgets(
    'deleted purchase, order and transfer journal entries have readable labels',
    (tester) async {
      final database = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      try {
        final db = await database.database;
        final now = DateTime.now().millisecondsSinceEpoch;
        final entries = [
          ('purchase', 'Закупка • Поставщик'),
          ('order', 'Заказ • Поставщик'),
          ('transfer', 'Перемещение • Склад 1 → Склад 2'),
        ];
        int? transferJournalId;
        for (final (type, summary) in entries) {
          final id = await db.insert('warehouse_journal_entries', {
            'entry_uid': 'deleted-$type',
            'entry_type': type,
            'operation_id': null,
            'state': 'deleted',
            'summary': summary,
            'snapshot_json': '{}',
            'created_at': now,
            'updated_at': now,
          });
          if (type == 'transfer') transferJournalId = id;
        }
        await db.insert('warehouse_journal_events', {
          'journal_entry_id': transferJournalId,
          'event_type': 'operation_deleted',
          'from_state': 'completed',
          'to_state': 'deleted',
          'level': 'info',
          'message': 'Операция удалена.',
          'created_at': now,
        });

        await tester.pumpWidget(
          MaterialApp(
            home: WarehouseJournalScreen(
              repository: WarehouseJournalRepository(database: database),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Закупка • Удалена'), findsOneWidget);
        expect(find.text('Заказ • Удалена'), findsOneWidget);
        expect(find.text('Перемещение • Удалена'), findsOneWidget);

        await tester.tap(find.text('Перемещение • Склад 1 → Склад 2'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('Операция удалена'), findsOneWidget);
      } finally {
        await database.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
