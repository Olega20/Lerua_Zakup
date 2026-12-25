import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/features/connectivity/domain/api_connection_state.dart';
import 'package:lerua_zakup/features/connectivity/presentation/connectivity_indicator.dart';

void main() {
  testWidgets(
    'four-state connectivity strip exposes a readable status without extra height',
    (tester) async {
      final statuses = StreamController<ApiConnectionState>.broadcast();
      final handle = tester.ensureSemantics();
      addTearDown(statuses.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectivityIndicator(statuses: statuses.stream),
          ),
        ),
      );
      for (final item in [
        (ApiConnectionState.offline, 'МойСклад: нет соединения'),
        (ApiConnectionState.checking, 'МойСклад: проверка соединения'),
        (ApiConnectionState.connected, 'МойСклад: соединение установлено'),
        (ApiConnectionState.unavailable, 'МойСклад: сервис недоступен'),
      ]) {
        statuses.add(item.$1);
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(item.$2), findsOneWidget);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('connectivity-indicator')))
              .height,
          4,
        );
      }
      handle.dispose();
    },
  );

  testWidgets('starts red while internet status is not yet confirmed', (
    tester,
  ) async {
    final statuses = StreamController<ApiConnectionState>.broadcast();
    addTearDown(statuses.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ConnectivityIndicator(statuses: statuses.stream)),
      ),
    );

    final indicator = tester.widget<Container>(
      find.byKey(const ValueKey('connectivity-indicator')),
    );
    expect(indicator.color, Colors.red);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('connectivity-indicator')))
          .height,
      4,
    );
  });

  testWidgets(
    'uses yellow while checking and immediately changes to red offline',
    (tester) async {
      final statuses = StreamController<ApiConnectionState>.broadcast();
      addTearDown(statuses.close);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectivityIndicator(statuses: statuses.stream),
          ),
        ),
      );

      statuses.add(ApiConnectionState.unavailable);
      await tester.pump();
      expect(
        tester
            .widget<Container>(
              find.byKey(const ValueKey('connectivity-indicator')),
            )
            .color,
        Colors.amber,
      );

      statuses.add(ApiConnectionState.offline);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Container>(
              find.byKey(const ValueKey('connectivity-indicator')),
            )
            .color,
        Colors.red,
      );
    },
  );

  testWidgets('shows green only after successful API confirmation', (
    tester,
  ) async {
    final statuses = StreamController<ApiConnectionState>.broadcast();
    addTearDown(statuses.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ConnectivityIndicator(statuses: statuses.stream)),
      ),
    );

    statuses.add(ApiConnectionState.unavailable);
    await tester.pump();
    final color = tester
        .widget<Container>(find.byKey(const ValueKey('connectivity-indicator')))
        .color;
    expect(color, Colors.amber);
    statuses.add(ApiConnectionState.connected);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Container>(
            find.byKey(const ValueKey('connectivity-indicator')),
          )
          .color,
      Colors.green,
    );
  });
}
