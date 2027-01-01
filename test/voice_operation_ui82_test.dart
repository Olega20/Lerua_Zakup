import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:convert';

import 'package:lerua_zakup/features/business_operations/presentation/operation_scope_picker.dart';

import 'mock_voice.dart';

void main() {
  testWidgets('new operation labels invoke only their matching screen action', (
    tester,
  ) async {
    var opens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          floatingActionButton: WarehouseStart(
            newAction: Command.purchase,
            open: ([request]) async {
              expect(request, isNotNull);
              expect(request!.text, isEmpty);
              expect(request.valid, isTrue);
              opens++;
            },
            child: const Text('Новая закупка'),
          ),
        ),
      ),
    );
    final mic = MockVoice();
    await mic.start();
    await mic.event('final', 'Новый заказ', 1);
    await mic.event('final', 'Новая закупка завтра', 2);
    expect(opens, 0);
    await mic.event('final', 'Новая закупка', 3);
    expect(opens, 1);
    await mic.event('final', 'Новая закупка', 3);
    expect(opens, 1);
  });

  testWidgets(
    'continuous warehouse prefix stays on screen until complete compound final',
    (tester) async {
      var opens = 0;
      Map<int, Set<int>>? result;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Builder(
            builder: (context) => Scaffold(
              floatingActionButton: WarehouseStart(
                newAction: Command.purchase,
                open: ([request]) async {
                  opens++;
                  result = await OperationScopePicker.showLoaded(
                    context,
                    const [
                      {'id': 42, 'name': 'Линейная 2Ф'},
                      {'id': 43, 'name': 'Линейная 2К2'},
                    ],
                    const {
                      42: [
                        {'id': 3, 'name': 'A'},
                      ],
                      43: [
                        {'id': 4, 'name': 'B'},
                      ],
                    },
                    {
                      42: {3},
                      43: {4},
                    },
                    request,
                  );
                },
                child: const Text('Новая закупка'),
              ),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setContinuousNavigation(true);
      final partial = jsonEncode([
        {'text': 'склад', 'start': .1, 'end': .4},
      ]);
      await mic.event('partial_nav', partial, 0);
      await mic.event('partial_nav', partial, 0);
      await tester.pump();
      expect(opens, 0);
      await mic.event('commit_nav', partial, 1);
      await mic.event('final', 'Склад 2 F выбрать все места хранения', 1);
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(result, {
        42: {3},
      });
    },
  );
  for (final (command, phrase) in [
    (Command.order, 'Новый заказ'),
    (Command.transfer, 'Новое перемещение'),
    (Command.inventory, 'Новая инвента'),
    (Command.inventory, 'Новая инвентаризация'),
  ]) {
    testWidgets('exact new operation: $phrase', (tester) async {
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            floatingActionButton: WarehouseStart(
              newAction: command,
              open: ([request]) async {
                opens++;
              },
              child: const SizedBox(),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await mic.event('final', '$phrase завтра', 1);
      expect(opens, 0);
      await mic.event('final', phrase, 2);
      expect(opens, 1);
    });
  }
}
