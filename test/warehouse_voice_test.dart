import 'dart:async';

import 'package:lerua_zakup/features/business_operations/presentation/operation_scope_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/core/voice.dart';

import 'mock_voice.dart';

const rows = [
  {'id': 37, 'name': 'Линейная 2Ф'},
  {'id': 12, 'name': '2К2'},
  {'id': 76, 'name': 'Буфер'},
];

void main() {
  for (final yes in [true, false]) {
    testWidgets('purchase/order picker filters locations yes=$yes', (
      tester,
    ) async {
      final mic = MockVoice();
      await mic.start();
      Map<int, Set<int>>? result;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await OperationScopePicker.showLoaded(
                    context,
                    rows,
                    {
                      37: [
                        {'id': 3, 'name': 'A'},
                        {'id': 5, 'name': 'B'},
                      ],
                      12: [
                        {'id': 4, 'name': 'C'},
                      ],
                      76: [
                        {'id': 6, 'name': 'D'},
                      ],
                    },
                    {
                      37: {3, 5},
                      12: {4},
                      76: {6},
                    },
                    null,
                  );
                },
                child: const Text('choose'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('choose'));
      await tester.pumpAndSettle();
      await mic.event('final', 'Склады два эф и два ка два');
      await tester.pumpAndSettle();
      await mic.event('final', yes ? 'да' : 'нет', 2);
      await tester.pumpAndSettle();
      if (yes) {
        expect(result, {
          37: {3, 5},
          12: {4},
        });
      } else {
        expect(result, isNull);
        expect(find.text('A'), findsOneWidget);
        await tester.tap(find.text('A'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Продолжить'));
        await tester.pumpAndSettle();
        expect(result, {
          37: {3},
        });
      }
    });
  }
  for (final (label, first, second, resultExpected) in [
    (
      'combined',
      'Склад 2 F, выбрать все места хранения',
      null,
      {
        37: {3, 5},
      },
    ),
    (
      'separate',
      'Выбрать склады 2Ф',
      'Все места хранения',
      {
        37: {3, 5},
      },
    ),
    (
      'manual select',
      'Выбрать',
      null,
      {
        37: {3, 5},
      },
    ),
    ('ambiguous select', 'Выбрать', null, null),
    ('all only ambiguous', 'Все места хранения', null, null),
    (
      'manual all single',
      'Выбрать все места хранения',
      null,
      {
        37: {3, 5},
      },
    ),
    (
      'combined plain',
      'Склад 2Ф, все места хранения',
      null,
      {
        37: {3, 5},
      },
    ),
    (
      'renamed warehouse',
      'Склад Новое имя восемь дэ, все места хранения',
      null,
      {
        37: {3, 5},
      },
    ),
    ('ambiguous', 'Склад 2Ф или 2К2 выбрать все места хранения', null, null),
    ('negated', 'Склад 2Ф не выбрать все места хранения', null, null),
    ('ordinary speech', 'Вчера выбрал все места хранения', null, null),
    ('missing name', 'Склад все места хранения', null, null),
  ]) {
    testWidgets('explicit warehouse commands: $label', (tester) async {
      final mic = MockVoice();
      await mic.start();
      Map<int, Set<int>>? result;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await OperationScopePicker.showLoaded(
                    context,
                    label == 'renamed warehouse'
                        ? [
                            {'id': 37, 'name': 'Новое имя 8Д'},
                            rows[1],
                          ]
                        : rows.take(2).toList(),
                    {
                      37: [
                        {'id': 3, 'name': 'A'},
                        {'id': 5, 'name': 'B'},
                      ],
                      12: [
                        {'id': 4, 'name': 'C'},
                      ],
                    },
                    label == 'manual all single'
                        ? {
                            37: {3},
                          }
                        : label == 'manual select'
                        ? {
                            37: {3, 5},
                          }
                        : {
                            37: {3, 5},
                            12: {4},
                          },
                    null,
                  );
                },
                child: const Text('choose explicit'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('choose explicit'));
      await tester.pumpAndSettle();
      if (label == 'missing name') {
        // Direct handler prevents a platform-channel error envelope hiding a RangeError.
        final target = tester.widget<VoiceTarget>(find.byType(VoiceTarget));
        expect(target.onWords!('склад все места хранения'), isTrue);
      } else {
        await mic.event('final', first, 1);
      }
      await tester.pumpAndSettle();
      if (second != null) {
        expect(result, isNull);
        await mic.event('final', second, 2);
        await tester.pumpAndSettle();
      }
      expect(result, resultExpected);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'separate explicit all is immediate without waiting for audio question',
    (tester) async {
      final mic = MockVoice();
      await mic.start();
      final question = Completer<bool>();
      var calls = 0;
      mic.messenger.setMockMethodCallHandler(VoiceController.channel, (
        call,
      ) async {
        if (call.method == 'context') {
          final args = call.arguments as List;
          mic.revision = args[2] as int;
        }
        if (call.method == 'question') {
          calls++;
          return question.future;
        }
        return null;
      });
      Map<int, Set<int>>? result;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await OperationScopePicker.showLoaded(
                    context,
                    rows.take(2).toList(),
                    {
                      37: [
                        {'id': 3, 'name': 'A'},
                        {'id': 5, 'name': 'B'},
                      ],
                      12: [
                        {'id': 4, 'name': 'C'},
                      ],
                    },
                    {
                      37: {3, 5},
                      12: {4},
                    },
                    null,
                  );
                },
                child: const Text('open explicit'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open explicit'));
      await tester.pumpAndSettle();
      await mic.event('final', 'Склад 2 F', 1);
      await tester.pump();
      expect(result, isNull);
      await mic.event('final', 'Выбрать все места хранения', 2);
      await tester.pumpAndSettle();
      question.complete(true);
      await tester.pump();
      expect(calls, 0);
      expect(result, {
        37: {3, 5},
      });
    },
  );

  testWidgets(
    'explicit all arriving while locations load is preserved only for that selected warehouse',
    (tester) async {
      final mic = MockVoice();
      await mic.start();
      final select = Completer<bool>();
      Set<int>? selected, approved;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Scaffold(
            appBar: AppBar(
              title: WarehouseTitle(
                title: 'Склад',
                rows: rows,
                select: (ids) {
                  selected = ids;
                  return select.future;
                },
                confirm: (ids) => approved = ids,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await mic.event('final', 'Склад 2Ф', 1);
      await tester.pump();
      expect(selected, {37});
      await mic.event('final', 'Все места хранения', 2);
      await tester.pump();
      expect(approved, isNull);
      select.complete(true);
      await tester.pumpAndSettle();
      expect(approved, {37});
    },
  );

  testWidgets(
    'a different warehouse command invalidates pending all-location confirmation',
    (tester) async {
      final mic = MockVoice();
      await mic.start();
      final load = Completer<bool>();
      Set<int>? approved;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Scaffold(
            appBar: AppBar(
              title: WarehouseTitle(
                title: 'Склад',
                rows: rows,
                select: (_) => load.future,
                confirm: (ids) => approved = ids,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await mic.event('final', 'Склад 2Ф', 1);
      await tester.pump();
      await mic.event('final', 'Все места хранения', 2);
      await mic.event('final', 'Склад 2К2', 3);
      await tester.pump();
      load.complete(true);
      await tester.pumpAndSettle();
      await mic.event('final', 'Все места хранения', 4);
      await tester.pump();
      expect(approved, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('short digits with separated Latin letters resolve only one real dynamic warehouse', () {
    final catalog = <Map<String, Object?>>[
      {'id': 42, 'name': 'Хранение Линейная 2Ф (производство)'},
      {'id': 43, 'name': 'Хранение Линейная 2К2 (производство)'},
      {'id': 44, 'name': 'Новый склад 8Д'},
    ];
    expect(resolveWarehouses('2 F', catalog), {42});
    expect(resolveWarehouses('2 K 2', catalog), {43});
    expect(resolveWarehouses('8 D', catalog), {44});
    expect(resolveWarehouses('2F или 2К2', catalog, multiple: true), isNull);
    expect(
      resolveWarehouses('2 F', [
        ...catalog,
        {'id': 45, 'name': 'Другой склад 2F'},
      ]),
      isNull,
    );
    expect(resolveWarehouses('хранение', catalog), isNull);
  });

  test('match complete unique local names and respect cardinality', () {
    expect(resolveWarehouses('2F и 2К2.', rows, multiple: true), {37, 12});
    expect(
      resolveWarehouses(
        'Линейная два эф, два ка два Буфер',
        rows,
        multiple: true,
      ),
      {37, 12, 76},
    );
    expect(resolveWarehouses('линейный 2F', rows), {37});
    expect(resolveWarehouses('в буфер', rows), {76});
    expect(resolveWarehouses('Линейная 2К2', rows), {12});
    expect(resolveWarehouses('2Ф и Буфер', rows), isNull);
    expect(
      resolveWarehouses('2Ф', [
        ...rows,
        {'id': 94, 'name': '2F'},
      ]),
      isNull,
    );
    for (final bad in [
      'любой',
      'Буф',
      '2К',
      'скоро Буфер',
      'Буфер завтра',
      'Буфер и нет',
    ]) {
      expect(resolveWarehouses(bad, rows, multiple: true), isNull);
    }
  });
  for (final mode in ['да', 'нет', 'stop', 'background', 'fallback', 'back']) {
    testWidgets('warehouse prompt $mode', (tester) async {
      final mic = MockVoice();
      await mic.start(play: mode != 'fallback');
      Set<int>? selected, approved;
      final routes = VoiceRoutes();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routes],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AlertDialog(
                    title: WarehouseTitle(
                      title: 'Склады',
                      playQuestion: true,
                      rows: rows,
                      multiple: true,
                      select: (ids) {
                        selected = ids;
                        return true;
                      },
                      confirm: (ids) => approved = ids,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await mic.event('final', 'да', 1);
      expect(approved, isNull);
      await mic.event('final', 'Склады', 2);
      await tester.pump();
      expect(find.text('Назовите склад'), findsOneWidget);
      await mic.event('final', 'два эф и Буфер', 3);
      await tester.pumpAndSettle();
      expect(selected, {37, 76});
      expect(find.textContaining('Все места хранения?'), findsOneWidget);
      if (mode == 'stop') {
        await voice.stop();
        await mic.start();
      }
      if (mode == 'background') {
        voice.resetContext();
      }
      if (mode == 'back') {
        await mic.event('final', 'назад', 4);
        await tester.pumpAndSettle();
        expect(find.text('open'), findsOneWidget);
      }
      if (mode == 'нет') {
        await mic.event('final', 'нет', 4);
      }
      await mic.event('final', 'да', 5);
      await mic.event('final', 'да', 5);
      await tester.pump();
      if (mode == 'да') {
        expect(approved, {37, 76});
      } else {
        expect(approved, isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('Back respects PopScope and never exits home', (tester) async {
    final mic = MockVoice();
    await mic.start();
    var blocked = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => PopScope<void>(
                    canPop: false,
                    onPopInvokedWithResult: (didPop, _) {
                      if (!didPop) blocked++;
                    },
                    child: const Scaffold(body: Text('draft')),
                  ),
                ),
              ),
              child: const Text('home'),
            ),
          ),
        ),
      ),
    );
    await mic.event('final', 'назад');
    expect(find.text('home'), findsOneWidget);
    await voice.stop();
    await mic.start();
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    await mic.event('final', 'вернуться назад', 1);
    await mic.event('final', 'назад', 2);
    expect(blocked, 1);
    expect(find.text('draft'), findsOneWidget);
  });
}
