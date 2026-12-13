import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/warehouse_journal/data/warehouse_journal_repository.dart';
import 'package:lerua_zakup/features/warehouse_journal/presentation/warehouse_journal_screen.dart';

class _FakeJournalRepository extends WarehouseJournalRepository {
  _FakeJournalRepository({
    required this.rows,
    required this.eventRows,
    this.failLoad = false,
  }) : super(database: AppDatabase());

  final List<Map<String, Object?>> rows;
  final List<Map<String, Object?>> eventRows;
  bool failLoad;

  @override
  Future<List<Map<String, Object?>>> latestEntries({int limit = 300}) async {
    if (failLoad) throw StateError('database unavailable');
    return rows;
  }

  @override
  Future<List<Map<String, Object?>>> events(int journalEntryId) async =>
      eventRows;
}

void main() {
  test(
    'warehouse journal labels deleted purchase, order and transfer entries',
    () {
      expect(journalEntryTypeLabel('purchase'), 'Закупка');
      expect(journalEntryTypeLabel('order'), 'Заказ');
      expect(journalEntryTypeLabel('transfer'), 'Перемещение');
      expect(journalStateLabel('deleted'), 'Удалена');
      expect(journalEventLabel('operation_deleted'), 'Операция удалена');
    },
  );
  testWidgets(
    'journal handles long summaries and event details on narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const summary =
          'Очень длинное наименование складской операции с большим количеством символов для проверки интерфейса';
      final repository = _FakeJournalRepository(
        rows: [
          {
            'id': 7,
            'summary': summary,
            'entry_type': 'purchase',
            'state': 'deleted',
            'created_at': 1794787200000,
          },
        ],
        eventRows: [
          {
            'id': 1,
            'journal_entry_id': 7,
            'event_type': 'operation_deleted',
            'message': 'Операция удалена, но полная история и все позиции сохранены в снимке журнала',
            'created_at': 1794787200000,
          },
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: WarehouseJournalScreen(repository: repository),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(summary), findsOneWidget);
      expect(find.textContaining('Удалена'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(summary));
      await tester.pumpAndSettle();

      expect(find.textContaining('полная история'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('journal shows an error state and retries failed loading', (
    tester,
  ) async {
    final repository = _FakeJournalRepository(
      rows: [],
      eventRows: [],
      failLoad: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: WarehouseJournalScreen(repository: repository)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Не удалось загрузить журнал операций'), findsOneWidget);
    expect(
      find.text(
        'Не удалось прочитать локальный журнал. Повторите попытку.',
      ),
      findsOneWidget,
    );
    expect(find.text('database unavailable'), findsNothing);
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('Операций пока нет'), findsNothing);
    expect(tester.takeException(), isNull);

    repository.failLoad = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();

    expect(find.text('Операций пока нет'), findsOneWidget);
    expect(find.text('Не удалось загрузить журнал операций'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('journal displays a dedicated empty state', (tester) async {
    final repository = _FakeJournalRepository(rows: [], eventRows: []);
    await tester.pumpWidget(
      MaterialApp(home: WarehouseJournalScreen(repository: repository)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Операций пока нет'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
