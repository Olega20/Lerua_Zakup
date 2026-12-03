import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/storage/app_database.dart';
import 'package:lerua_zakup/features/calendar/data/calendar_repository.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';

class _EmptyCalendarRepository extends CalendarRepository {
  _EmptyCalendarRepository() : super(database: AppDatabase());

  @override
  Future<List<Map<String, Object?>>> operationsForDate(DateTime date) async =>
      [];
}

void main() {
  final now = DateTime(2026, 11, 19);

  Future<void> pumpCalendar(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FullCalendarScreen(
          now: now,
          repository: _EmptyCalendarRepository(),
        ),
      ),
    );
  }

  testWidgets(
    'receiving screen shows one calendar line and editable total amount',
    (tester) async {
      final repository = _EmptyCalendarRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: ReceiveGoodsScreen(
            repository: repository,
            onConfirm: ({
              required line,
              required displayQuantity,
              required totalAmount,
            }) async => {'status': 'accepted'},
            line: {
              'id': 42,
              'calendar_date': '2026-11-19',
              'organization_name': 'ООО Организация',
              'supplier_name': 'Поставщик',
              'product_name_snapshot': 'Крепёж',
              'calendar_quantity': 5,
              'calendar_uom_name_snapshot': 'шт',
              'operation_type': 'purchase',
              'receipt_status': 'not_accepted',
            },
          ),
        ),
      );
      expect(find.text('Приёмка товара'), findsOneWidget);
      expect(find.text('ООО Организация'), findsOneWidget);
      expect(find.text('Поставщик'), findsOneWidget);
      expect(find.text('Крепёж'), findsOneWidget);
      expect(find.text('Подтвердить приёмку'), findsOneWidget);
    },
  );

  testWidgets('opens on the current month and selects today', (tester) async {
    await pumpCalendar(tester);
    await tester.pumpAndSettle();

    expect(find.text('Ноябрь'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar-date-2026-11-19')),
      findsOneWidget,
    );
    expect(find.text('Нет операций за этот день'), findsOneWidget);
  });

  testWidgets('shows weekday headings and only the required month rows', (
    tester,
  ) async {
    await pumpCalendar(tester);

    for (final label in ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'calendar-week-row-',
            ),
      ),
      findsNWidgets(6),
    );
  });

  testWidgets('selecting an adjacent-month date selects it and changes month', (
    tester,
  ) async {
    await pumpCalendar(tester);

    await tester.tap(find.byKey(const ValueKey('calendar-date-2026-12-01')));
    await tester.pumpAndSettle();

    expect(find.text('Декабрь'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar-date-2026-12-01')),
      findsOneWidget,
    );
  });

  testWidgets(
    'swiping changes the displayed month without changing selection',
    (tester) async {
      await pumpCalendar(tester);

      await tester.drag(
        find.byKey(const ValueKey('calendar-month-grid')),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();

      expect(find.text('Декабрь'), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('calendar-month-grid')),
        const Offset(400, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ноябрь'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-date-2026-11-19')),
        findsOneWidget,
      );
    },
  );
}
