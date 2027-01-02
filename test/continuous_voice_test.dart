import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/core/voice.dart';

import 'mock_voice.dart';

String words(List<(String, double, double)> list) => jsonEncode([
  for (final (text, start, end) in list)
    {'text': text, 'start': start, 'end': end},
]);

void main() {
  testWidgets(
    'experimental navigation is off, then deduplicates stable partials and final',
    (tester) async {
      var moves = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: VoiceTarget(
            actions: {
              Command.next: () async {
                moves++;
              },
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      final first = words([
        ('ну', 0.1, 0.2),
        ('далее', 0.4, 0.75),
        ('сейчас', 0.9, 1.1),
      ]);
      await mic.event('partial_nav', first, 0);
      await mic.event('partial_nav', first, 0);
      await tester.pump();
      expect(moves, 0);
      expect(voice.continuousNavigation, isFalse);
      await voice.setContinuousNavigation(true);
      await mic.event('partial_nav', first, 0);
      await tester.pump();
      expect(moves, 0);
      await mic.event('partial_nav', first, 0);
      await tester.pump();
      expect(moves, 1);
      await mic.event('partial_nav', first, 0);
      await tester.pump();
      expect(moves, 1);
      final second = words([
        ('ну', 0.1, 0.2),
        ('далее', 0.4, 0.75),
        ('сейчас', 0.9, 1.1),
        ('далее', 1.25, 1.58),
      ]);
      await mic.event('partial_nav', second, 0);
      await mic.event('partial_nav', second, 0);
      await tester.pump();
      expect(moves, 2);
      await mic.event('commit_nav', second, 1);
      await mic.event('final', 'далее', 1);
      await tester.pump();
      expect(moves, 2);
      final bad = words([
        ('последалее', 2, 2.4),
        ('не', 2.5, 2.6),
        ('далее', 2.7, 3.0),
        ('да', 3.3, 3.45),
      ]);
      await mic.event('partial_nav', bad, 0);
      await mic.event('partial_nav', bad, 0);
      await mic.event('commit_nav', bad, 2);
      await tester.pump();
      expect(moves, 2);
      final two = words([('далее', 8.0, 8.35), ('далее', 8.4, 8.7)]);
      await mic.event('commit_nav', two, 3);
      await mic.event('final', 'далее далее', 3);
      await tester.pumpAndSettle();
      expect(moves, 4);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(voice.continuousNavigation, isFalse);
      await mic.event('partial_nav', words([('далее', 12, 12.4)]), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await mic.event('commit_nav', words([('далее', 12, 12.4)]), 4);
      await tester.pump();
      expect(moves, 4);
      await mic.event('final', 'далее', 5);
      await tester.pump();
      expect(moves, 5);
      await voice.stop();
      expect(voice.continuousNavigation, isFalse);
    },
  );

  testWidgets(
    'continuous previous only commits exact standalone aliases and never pops',
    (tester) async {
      var index = 2;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, change) => VoiceTarget(
              actions: {
                Command.previous: index > 0
                    ? () => change(() => index--)
                    : null,
              },
              child: Text('Товар $index'),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setContinuousNavigation(true);
      final casual = words([('вернуть', 0.1, 0.5), ('товар', 0.6, 1.0)]);
      await mic.event('partial_nav', casual, 0);
      await mic.event('partial_nav', casual, 0);
      await mic.event('commit_nav', casual, 1);
      await mic.event('final', 'вернуть товар', 1);
      await tester.pump();
      expect(index, 2);
      final first = words([('верни', 2.0, 2.4)]);
      await mic.event('partial_nav', first, 0);
      await mic.event('partial_nav', first, 0);
      await tester.pump();
      expect(index, 2);
      await mic.event('commit_nav', first, 2);
      await mic.event('final', 'верни', 2);
      await tester.pumpAndSettle();
      expect(index, 1);
      final second = words([('верните', 3.0, 3.4)]);
      await mic.event('commit_nav', second, 3);
      await mic.event('final', 'верните', 3);
      await tester.pumpAndSettle();
      expect(index, 0);
      await mic.event('commit_nav', words([('вернуть', 4, 4.4)]), 4);
      await mic.event('final', 'вернуть', 4);
      await tester.pumpAndSettle();
      expect(index, 0);
      await voice.stop();
    },
  );

  testWidgets('ambiguous previous plus back speech never pops a screen', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        navigatorObservers: [VoiceRoutes()],
        home: const Scaffold(body: Text('Главная')),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Товар')),
      ),
    );
    await tester.pumpAndSettle();
    final mic = MockVoice();
    await mic.start();
    await voice.setContinuousNavigation(true);
    final tentative = words([('назад', 1.4, 1.8)]);
    await mic.event('partial_nav', tentative, 0);
    await mic.event('partial_nav', tentative, 0);
    await mic.event('settled_nav', tentative, 0);
    await tester.pumpAndSettle();
    expect(find.text('Товар'), findsOneWidget);
    final mixed = words([('верни', 1, 1.3), ('назад', 1.4, 1.8)]);
    await mic.event('partial_nav', mixed, 0);
    await mic.event('partial_nav', mixed, 0);
    await mic.event('commit_nav', mixed, 1);
    await mic.event('final', 'верни назад', 1);
    await tester.pumpAndSettle();
    expect(find.text('Товар'), findsOneWidget);
    final back = words([('назад', 2, 2.4)]);
    await mic.event('commit_nav', back, 2);
    await mic.event('final', 'назад', 2);
    await tester.pumpAndSettle();
    expect(find.text('Главная'), findsOneWidget);
    await voice.stop();
  });

  testWidgets(
    'a settled full-context standalone next is fast but never repeats at final',
    (tester) async {
      var moves = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: {
              Command.next: () async {
                moves++;
              },
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      final next = words([('далее', 0.1, 0.45)]);
      await mic.event('settled_nav', next, 0);
      await tester.pump();
      expect(moves, 0);
      await voice.setContinuousNavigation(true);
      await mic.event('partial_nav', next, 0);
      await tester.pump();
      expect(moves, 0);
      await mic.event('settled_nav', next, 0);
      await tester.pump();
      expect(moves, 1);
      await mic.event('settled_nav', next, 0);
      await mic.event('commit_nav', next, 1);
      await mic.event('final', 'далее', 1);
      await tester.pump();
      expect(moves, 1);
      final bad = words([('не', 1.0, 1.2), ('далее', 1.3, 1.6)]);
      await mic.event('settled_nav', bad, 0);
      await tester.pump();
      expect(moves, 1);
      await mic.event('settled_nav', words([('далее', 2.0, 2.3)]), 0);
      await tester.pump();
      expect(moves, 2);
      await mic.event('settled_nav', words([('наза', 3.0, 3.3)]), 0);
      await tester.pump();
      expect(moves, 2);
    },
  );

  testWidgets(
    'experimental warehouse trigger waits for full names and exact final yes',
    (tester) async {
      Set<int>? selected, approved;
      final mic = MockVoice();
      await mic.start();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AlertDialog(
                    title: WarehouseTitle(
                      title: 'Склады',
                      rows: const [
                        {'id': 42, 'name': 'Линейная 2Ф'},
                        {'id': 43, 'name': 'Линейная 2К2'},
                      ],
                      multiple: true,
                      select: (ids) {
                        selected = ids;
                        return true;
                      },
                      confirm: (ids) => approved = ids,
                    ),
                  ),
                ),
                child: const Text('Выбор'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Выбор'));
      await tester.pumpAndSettle();
      await voice.setContinuousNavigation(true);
      final trigger = words([
        ('пожалуй', 0.1, 0.3),
        ('открыть', 0.5, 0.8),
        ('склад', 0.9, 1.1),
      ]);
      await mic.event('partial_nav', trigger, 0);
      await mic.event('partial_nav', trigger, 0);
      await tester.pumpAndSettle();
      expect(find.text('Назовите склад'), findsOneWidget);
      expect(selected, isNull);
      final names = words([
        ('два', 1.5, 1.7),
        ('эф', 1.8, 2.0),
        ('и', 2.05, 2.15),
        ('два', 2.2, 2.4),
        ('ка', 2.5, 2.7),
        ('два', 2.8, 3.0),
      ]);
      await mic.event('partial_nav', names, 0);
      await mic.event('partial_nav', names, 0);
      expect(selected, isNull);
      await mic.event('commit_nav', names, 1);
      await mic.event('final', 'два эф и два ка два', 1);
      await tester.pumpAndSettle();
      expect(selected, {42, 43});
      expect(approved, isNull);
      await mic.event('partial_nav', words([('да', 3.2, 3.4)]), 0);
      await mic.event('partial_nav', words([('да', 3.2, 3.4)]), 0);
      expect(approved, isNull);
      await mic.event('final', 'да', 2);
      await tester.pumpAndSettle();
      expect(approved, {42, 43});
    },
  );

  testWidgets(
    'manual context cancels queued continuous item navigation on same route',
    (tester) async {
      final gate = Completer<void>();
      var moves = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: {
              Command.next: () async {
                if (moves == 0) await gate.future;
                moves++;
              },
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setContinuousNavigation(true);
      final two = words([('далее', 1, 1.3), ('далее', 1.4, 1.8)]);
      await mic.event('commit_nav', two, 1);
      await mic.event('final', 'далее далее', 1);
      await tester.pump();
      expect(moves, 0);
      voice.resetContext();
      gate.complete();
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      expect(moves, 1);
      await mic.event('commit_nav', words([('далее', 3, 3.4)]), 2);
      await mic.event('final', 'далее', 2);
      await tester.pumpAndSettle();
      expect(moves, 2);
      await voice.stop();
    },
  );

  testWidgets('shortened back waits for commit and final cannot pop twice', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              child: const Text('first'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (ctx) => Scaffold(
                    body: TextButton(
                      child: const Text('second'),
                      onPressed: () => Navigator.of(ctx).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(body: Text('third')),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('second'));
    await tester.pumpAndSettle();
    final mic = MockVoice();
    await mic.start();
    await voice.setContinuousNavigation(true);
    final cut = words([('наза', 0.1, 0.5)]);
    await mic.event('partial_nav', cut, 0);
    await mic.event('partial_nav', cut, 0);
    await tester.pumpAndSettle();
    expect(find.text('third'), findsOneWidget);
    await mic.event('commit_nav', cut, 1);
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    await mic.event('final', 'наза', 1);
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    expect(find.text('first'), findsNothing);
  });
  testWidgets('last entry never submits from experimental next', (
    tester,
  ) async {
    var finish = 0;
    var next = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Scaffold(
          body: VoiceNextButton(
            disabled: false,
            last: true,
            next: () async {
              next++;
            },
            finish: () => finish++,
            child: const Text('Завершить'),
          ),
        ),
      ),
    );
    final mic = MockVoice();
    await mic.start();
    await voice.setContinuousNavigation(true);
    final data = words([('далее', 0.1, 0.5)]);
    await mic.event('partial_nav', data, 0);
    await mic.event('partial_nav', data, 0);
    await mic.event('commit_nav', data, 1);
    await mic.event('final', 'далее', 1);
    await tester.pumpAndSettle();
    expect(next, 0);
    expect(finish, 0);
  });
  testWidgets(
    'unified user voice starts once and exposes diagnostics not modes',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => VoiceBanner(child: child!),
          home: const Scaffold(body: Text('fixture')),
        ),
      );
      final mic = MockVoice();
      await mic.start(enable: () => voice.start());
      await tester.pump();
      expect(voice.dataEntryEnabled, isTrue);
      expect(voice.continuousNavigation, isFalse);
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pumpAndSettle();
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byIcon(Icons.copy), findsOneWidget);
      expect(tester.takeException(), isNull);
      await voice.stop();
      expect(voice.dataEntryEnabled, isFalse);
    },
  );
}
