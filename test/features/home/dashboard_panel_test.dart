import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/features/home/domain/dashboard_summary.dart';
import 'package:lerua_zakup/features/home/presentation/home_screen.dart';

void main() {
  testWidgets(
    'dashboard reports known and unknown cash, counts and next date, narrow layout',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      DateTime? opened;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: Scaffold(
              body: HomeScreen(
                now: DateTime(2027, 1, 2),
                onOpenCalendar: () {},
                onOpenCalendarDate: (d) => opened = d,
                onOpenSettings: () {},
                onShowPlaceholder: (_) {},
                loadDashboard: (_) async => DashboardSummary(
                  total: 5,
                  accepted: 3,
                  knownCash: 12450,
                  missingCashPrices: 1,
                  unknownPayment: 1,
                  nextDate: DateTime(2027, 1, 4),
                  nextCount: 4,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('3 из 5'), findsOneWidget);
      expect(find.textContaining('не рассчитано'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('dashboard-next-delivery')),
      );
      await tester.tap(find.byKey(const ValueKey('dashboard-next-delivery')));
      expect(opened, DateTime(2027, 1, 4));
    },
  );
  testWidgets(
    'changing date loads the selected date and calendar receives it',
    (tester) async {
      final seen = <DateTime>[];
      DateTime? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeScreen(
              now: DateTime(2027, 1, 2),
              onOpenCalendar: () {},
              onOpenCalendarDate: (d) => opened = d,
              onOpenSettings: () {},
              onShowPlaceholder: (_) {},
              loadDashboard: (d) async {
                seen.add(d);
                return const DashboardSummary(
                  total: 0,
                  accepted: 0,
                  knownCash: 0,
                  missingCashPrices: 0,
                  unknownPayment: 0,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Нет заявок'), findsOneWidget);
      await tester.tap(find.text('3'));
      await tester.pumpAndSettle();
      expect(seen.last, DateTime(2027, 1, 3));
      await tester.tap(find.byKey(const ValueKey('expand-calendar')));
      expect(opened, DateTime(2027, 1, 3));
    },
  );
  testWidgets('failed local read is explicit and can be retried', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(
            now: DateTime(2027, 1, 2),
            onOpenCalendar: () {},
            onOpenSettings: () {},
            onShowPlaceholder: (_) {},
            loadDashboard: (_) async {
              if (++calls == 1) throw StateError('unavailable');
              return const DashboardSummary(
                total: 0,
                accepted: 0,
                knownCash: 0,
                missingCashPrices: 0,
                unknownPayment: 0,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('План не загружен. Повторить'), findsOneWidget);
    expect(find.text('Нет заявок'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('План не загружен. Повторить'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Нет заявок'), findsOneWidget);
  });
}
