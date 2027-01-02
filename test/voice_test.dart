import 'dart:async';

import 'package:lerua_zakup/features/references/data/reference_data_repository.dart';
import 'package:lerua_zakup/features/references/presentation/product_inventory_screens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice.dart';
import 'package:lerua_zakup/features/home/presentation/home_screen.dart';

import 'mock_voice.dart';

class _Catalog extends Fake implements ReferenceDataRepository {
  @override
  Future<List<Map<String, Object?>>> productStorageAssignments(
    int productId,
  ) async => [];
  @override
  Future<List<Map<String, Object?>>> productWarehouseOverview(
    Iterable<int> productIds,
  ) async => [];
  @override
  Future<Map<String, Object?>?> productSupplier(int productId) async => null;
}

void main() {
  test('Android 77 final and exact menu equivalents', () {
    expect(parseCommand('Открыть закупку.'), Command.purchase);
    expect(parseCommand('Наза.'), Command.back);
    expect(parseCommand('назадание'), isNull);
    expect(parseCommand('наза дом'), isNull);
    for (final alias in ['вернуть', 'Верни.', 'верните']) {
      expect(parseCommand(alias), Command.previous);
    }
    expect(parseCommand('вернуть товар'), isNull);
    expect(parseCommand('верни назад'), isNull);
    expect(parseCommand('дал'), isNull);
    expect(parseCommand('да'), isNull);
    for (final (expected, forms) in [
      (Command.purchase, 'закупка закупку закупки закупок'),
      (Command.order, 'заказ заказы заказа заказов'),
      (Command.transfer, 'перемещение перемещения перемещений'),
      (
        Command.inventory,
        'инвентаризация инвентаризацию инвентаризации инвентаризаций',
      ),
    ]) {
      for (final noun in forms.split(' ')) {
        for (final prefix in ['', 'Открой ', 'Открыть ', 'Откройте ']) {
          final words = '$prefix$noun';
          expect(
            parseCommand('«${words.toUpperCase()}!»'),
            expected,
            reason: words,
          );
          expect(parseCommand('надо $words'), isNull);
          expect(parseCommand('$words завтра'), isNull);
        }
      }
    }
    for (final phrase in [
      'открой',
      'открыть',
      'откройте',
      'не открывай закупку',
      'не открывать заказ',
      'открой склад',
      'закупка или заказ',
      'пожалуйста, откройте перемещение завтра',
    ]) {
      expect(parseCommand(phrase), isNull, reason: phrase);
    }
    expect(parseCommand('открыть далее'), isNull);
  });
  testWidgets(
    'PCM, speech and final diagnostics never copy words or retain them on stop',
    (tester) async {
      final mic = MockVoice();
      await mic.start();
      await mic.event('meter', '5432', 15);
      await mic.event('partial');
      expect(voice.stage, contains('есть речь'));
      await mic.event('eou');
      await mic.event('timing', '1820', 1);
      await mic.event('timing_detail', '1320,500', 1);
      await mic.event('final', 'частная фраза', 1);
      expect(voice.report, contains('1820 мс'));
      expect(voice.report, contains('1320 мс'));
      expect(voice.report, contains('500 мс'));
      expect(voice.phrase, 'частная фраза');
      expect(voice.report, contains('5432'));
      expect(voice.report, contains('Не команда'));
      expect(voice.report, isNot(contains('частная')));
      await mic.event('final', 'Открой закупку.', 2);
      expect(voice.result, 'Недоступно на экране');
      await voice.stop();
      expect(voice.phrase, isEmpty);
      expect(voice.maxPeak, 0);
    },
  );
  testWidgets(
    'diagnostics distinguish no native final, stale, replay and handled data without content',
    (tester) async {
      var writes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: const {},
            dataReady: true,
            onData: (_, valid) async {
              if (valid()) writes++;
              return 'Записано: приватный товар';
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      final before = mic.revision;
      await voice.setDataEntry(true);
      await mic.event('partial', 'слышно приватное', 1);
      await mic.event('partial', 'слышно приватное', 1);
      await mic.event('eou', '', 1);
      expect(voice.report, contains('partial 2 · EOU 1 · финалов 0/0'));
      await mic.event('stale', '', 1);
      await mic.event('final', 'приватный товар 1 кг', 1, before);
      await mic.event('final', 'приватный товар 1 кг', 2);
      await mic.event('final', 'приватный товар 1 кг', 2);
      for (var i = 0; i < 3; i++) {
        await tester.pump();
      }
      expect(writes, 1);
      expect(voice.report, contains('финалов 1/3 · устарело 2 · повторы 1'));
      expect(voice.report, contains('данных принято 1, обработано 1'));
      expect(voice.report, isNot(contains('приватн')));
      await voice.stop();
      expect(voice.report, contains('финалов 0/0'));
    },
  );

  testWidgets(
    'delayed continuous acknowledgement cannot enable both speech modes',
    (tester) async {
      final mic = MockVoice();
      await mic.start();
      final pending = Completer<bool>();
      mic.messenger.setMockMethodCallHandler(VoiceController.channel, (
        call,
      ) async {
        if (call.method == 'continuous') return pending.future;
        return null;
      });
      final changing = voice.setContinuousNavigation(true);
      await tester.pump();
      expect(voice.modeChanging, isTrue);
      await voice.setDataEntry(true);
      pending.complete(true);
      await changing;
      expect(voice.continuousNavigation, isTrue);
      expect(voice.dataEntryEnabled, isFalse);
      await voice.stop();
    },
  );

  testWidgets(
    'stale final recognition revision cannot enter another route or cross opt-in',
    (tester) async {
      final nav = GlobalKey<NavigatorState>();
      int writesA = 0, writesB = 0;
      Widget target(bool second) => VoiceTarget(
        actions: const {},
        dataReady: true,
        onData: (_, valid) async {
          if (valid()) {
            if (second)
              writesB++;
            else
              writesA++;
          }
          return 'Записано';
        },
        child: const SizedBox(),
      );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          navigatorObservers: [VoiceRoutes()],
          home: target(false),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      final beforeOptIn = mic.revision;
      await voice.setDataEntry(true);
      await tester.pump();
      await mic.event('final', 'товар 1 кг', 1, beforeOptIn);
      expect(writesA, 0);
      final old = mic.revision;
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => target(true)),
      );
      await tester.pumpAndSettle();
      expect(mic.revision, greaterThan(old));
      await mic.event('final', 'товар 2 кг', 2, old);
      expect(writesB, 0);
      await mic.event('final', 'товар 2 кг', 3);
      await tester.pump();
      expect(writesB, 1);
      await voice.stop();
    },
  );
  testWidgets(
    'ready and foreground resynchronize context after rejected boundary',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: {Command.next: () => calls++},
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start(ready: false);
      var nativeRevision = 0;
      var accept = false;
      mic.messenger.setMockMethodCallHandler(VoiceController.channel, (
        call,
      ) async {
        if (call.method == 'context' && accept)
          nativeRevision = (call.arguments as List)[2] as int;
        return null;
      });
      voice.resetContext();
      await tester.pump();
      expect(nativeRevision, 0);
      accept = true;
      await mic.event('ready');
      await tester.pump();
      expect(nativeRevision, greaterThan(0));
      await mic.event('final', 'далее', 1, nativeRevision);
      await tester.pump();
      expect(calls, 1);
      final old = nativeRevision;
      accept = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(nativeRevision, old);
      accept = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(nativeRevision, greaterThan(old));
      await mic.event('final', 'далее', 2, old);
      await tester.pump();
      expect(calls, 1);
      await mic.event('final', 'далее', 3, nativeRevision);
      await tester.pump();
      expect(calls, 2);
      await voice.stop();
    },
  );
  testWidgets(
    'draft data mode stops microphone and rejects late background data',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: const {},
            dataReady: true,
            onData: (_, valid) async {
              if (valid()) calls++;
              return 'Записано: приватный товар 25 кг';
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setDataEntry(true);
      await mic.event('final', 'товар 25 кг', 1);
      await tester.pump();
      expect(calls, 1);
      expect(voice.report, contains('Ввод данных'));
      expect(voice.report, isNot(contains('приватный')));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(voice.enabled, isFalse);
      expect(voice.dataEntryEnabled, isFalse);
      await mic.event('final', 'товар 20 кг', 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(calls, 1);
    },
  );
  testWidgets(
    'background speech never navigates, even on resume or a late callback',
    (tester) async {
      int calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: {
              Command.next: () {
                calls++;
              },
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await mic.event('final', 'Далее', 1);
      expect(voice.enabled, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await mic.event('final', 'Далее', 1);
      expect(calls, 0);
      await mic.event('final', 'Далее', 2);
      expect(calls, 1);
      await mic.event('off');
      expect(voice.enabled, isFalse);
      final old = MockVoice()..id = mic.id;
      await mic.start();
      await old.event('final', 'Далее', 3);
      await old.event('off');
      expect(calls, 1);
      expect(voice.enabled, isTrue);
      await voice.stop();
      expect(voice.enabled, isFalse);
    },
  );
  testWidgets('catalog next stays on last item', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProductSequenceScreen(
          repository: _Catalog(),
          index: 0,
          items: const [
            {'id': 1, 'name': 'Alpha'},
            {'id': 2, 'name': 'Beta'},
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha'), findsOneWidget);
    await speakNext();
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    await speakNext();
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
  });
  test('only complete phrases', () {
    expect(parseCommand(' «ОТКРОЙ,   закупку!» '), Command.purchase);
    expect(parseCommand('ДАЛЕЕ…'), Command.next);
    for (final phrase in [
      'потом далее',
      'далее 2',
      'да лее',
      'открой заказ пожалуйста',
      'отправь',
      'открой заказ. далее',
      '',
    ]) {
      expect(parseCommand(phrase), isNull);
    }
  });
  testWidgets('menu actions match taps offline', (tester) async {
    final called = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(
            now: DateTime(2026),
            onOpenCalendar: () {},
            onOpenSettings: () {},
            onShowPlaceholder: (_) {},
            onOpenPurchase: () => called.add('Закупка'),
            onOpenOrder: () => called.add('Заказ'),
            onOpenTransfer: () => called.add('Перемещение'),
            onOpenInventory: () => called.add('Инвентаризация'),
          ),
        ),
      ),
    );
    final mic = MockVoice();
    await mic.start();
    int seq = 0;
    for (final pair in [
      ('Закупка', 'закупку'),
      ('Заказ', 'заказ'),
      ('Перемещение', 'перемещение'),
      ('Инвентаризация', 'инвентаризацию'),
    ]) {
      await tester.tap(find.text(pair.$1));
      await mic.event('final', 'Открой ${pair.$2}', ++seq);
      await tester.pump();
      expect(called, [pair.$1, pair.$1]);
      called.clear();
    }
    await mic.event('final', 'далее', ++seq);
    expect(called, isEmpty);
  });
  testWidgets(
    'independent finalized data phrases are serialized, not discarded during a save',
    (tester) async {
      final writes = <String>[];
      final gate = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceTarget(
            actions: const {},
            dataReady: true,
            onData: (raw, valid) async {
              if (raw == 'черри 3 пака' && writes.isEmpty) await gate.future;
              if (valid()) writes.add(raw);
              return 'Записано';
            },
            child: const SizedBox(),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setDataEntry(true);
      await mic.event('final', 'черри 3 пака', 1);
      await mic.event('partial', 'помидор 2 кг', 2);
      await mic.event('final', 'помидор 2 кг', 2);
      await mic.event('final', 'помидор 2 кг', 2); // replay
      await mic.event(
        'final',
        'помидор 2 кг',
        3,
      ); // distinctly spoken same quantity
      expect(writes, isEmpty);
      gate.complete();
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
      expect(writes, ['черри 3 пака', 'помидор 2 кг', 'помидор 2 кг']);
      await tester.pump(const Duration(seconds: 3));
      await mic.event('final', 'черри 4 пака', 4);
      await tester.pump();
      expect(writes.last, 'черри 4 пака');
      expect(voice.dataEntryEnabled, isTrue);
      await voice.stop();
    },
  );

  testWidgets('pending data utterances cannot survive manual context change', (
    tester,
  ) async {
    final writes = <String>[];
    final gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: VoiceTarget(
          actions: const {},
          dataReady: true,
          onData: (raw, valid) async {
            if (raw == 'старый 1 кг') await gate.future;
            if (valid()) writes.add(raw);
            return 'Записано';
          },
          child: const SizedBox(),
        ),
      ),
    );
    final mic = MockVoice();
    await mic.start();
    await voice.setDataEntry(true);
    await mic.event('final', 'старый 1 кг', 1);
    await mic.event('final', 'старый 2 кг', 2);
    voice.resetContext();
    gate.complete();
    await tester.pump();
    await mic.event('final', 'новый 3 кг', 3);
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(writes, ['новый 3 кг']);
    await voice.stop();
  });

  testWidgets(
    'data, previous and next share one ordered lane with no route pop',
    (tester) async {
      final actions = <String>[];
      final gate = Completer<void>();
      var index = 1;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: StatefulBuilder(
            builder: (context, update) => VoiceTarget(
              actions: {
                Command.previous: index > 0
                    ? () async {
                        update(() => index--);
                        actions.add('previous');
                      }
                    : null,
                Command.next: index < 2
                    ? () async {
                        update(() => index++);
                        actions.add('next');
                      }
                    : null,
              },
              dataReady: true,
              onData: (raw, valid) async {
                if (raw == 'черри 1 кг') await gate.future;
                if (valid()) actions.add('$raw@${index}');
                return 'Записано';
              },
              child: Text('Товар $index'),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await voice.setDataEntry(true);
      await mic.event('final', 'черри 1 кг', 1);
      await mic.event('final', 'верни', 2);
      await mic.event('final', 'вернуть', 3); // boundary after previous
      await mic.event('final', 'далее', 4);
      await mic.event('final', 'помидор 2 кг', 5);
      expect(actions, isEmpty);
      gate.complete();
      for (var i = 0; i < 9; i++) {
        await tester.pump();
      }
      expect(actions, ['черри 1 кг@1', 'previous', 'next', 'помидор 2 кг@1']);
      expect(index, 1);
      expect(find.text('Товар 1'), findsOneWidget);
      expect(voice.report, contains('данных принято 2'));
      expect(voice.report, isNot(contains('помидор')));
      await voice.stop();
    },
  );

  testWidgets(
    'previous aliases work on repeated ordinary finals with boundary and replay protection',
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
      await mic.event('final', 'верни', 1);
      await mic.event('final', 'верни', 1);
      await mic.event('final', 'верните', 2);
      await mic.event('final', 'вернуть', 3);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      expect(index, 0);
      expect(find.text('Товар 0'), findsOneWidget);
      await voice.stop();
    },
  );

  testWidgets(
    'distinct identical finals advance successive items, replay does not',
    (tester) async {
      var index = 0;
      var finished = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, change) => Scaffold(
              body: Column(
                children: [
                  Text('Товар ${index + 1}'),
                  VoiceNextButton(
                    disabled: false,
                    last: index == 3,
                    next: () async {
                      change(() => index++);
                    },
                    finish: () => finished++,
                    child: const Text('Далее'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      for (final seq in [1, 2, 3]) {
        await mic.event('final', 'далее', seq);
        await mic.event('final', 'далее', seq);
        await tester.pump();
        expect(index, seq);
        expect(find.text('Товар ${seq + 1}'), findsOneWidget);
      }
      await mic.event('final', 'далее', 4);
      await tester.pump();
      expect(index, 3);
      expect(finished, 0);
    },
  );

  testWidgets(
    'ordinary final made of repeated next words advances only available rows',
    (tester) async {
      var index = 0;
      var finished = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, change) => Scaffold(
              body: VoiceNextButton(
                disabled: false,
                last: index == 2,
                next: () async {
                  change(() => index++);
                },
                finish: () => finished++,
                child: const Text('Далее'),
              ),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await mic.event('final', 'далее по тексту далее', 1);
      expect(index, 0);
      await mic.event('final', 'далее далее далее', 2);
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(index, 2);
      expect(finished, 0);
    },
  );

  for (final cancel in ['none', 'manual', 'background']) {
    testWidgets('distinct next during async save waits, cancel=$cancel', (
      tester,
    ) async {
      var index = 0;
      final gate = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, change) => Scaffold(
              body: VoiceNextButton(
                disabled: false,
                last: index == 2,
                next: () async {
                  if (index == 0) await gate.future;
                  change(() => index++);
                },
                finish: () => fail('Voice may never finish a document'),
                child: const Text('Далее'),
              ),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start();
      await mic.event('final', 'далее', 1);
      await mic.event('final', 'далее', 2);
      expect(index, 0);
      if (cancel == 'manual') voice.resetContext();
      if (cancel == 'background') {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      gate.complete();
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      expect(index, cancel == 'none' ? 2 : 1);
    });
  }

  testWidgets('partial, duplicate, distinct final, stopped and last row', (
    tester,
  ) async {
    int index = 0, finished = 0;
    Future<void> show(bool last) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VoiceNextButton(
            disabled: false,
            last: last,
            next: () async {
              index++;
            },
            finish: () => finished++,
            child: const Text('go'),
          ),
        ),
      ),
    );
    await show(false);
    final mic = MockVoice();
    await mic.start();
    await mic.event('partial', 'далее');
    expect(index, 0);
    await mic.event('final', 'далее');
    await mic.event('final', 'далее');
    await tester.pump();
    await mic.event('final', 'далее', 2);
    expect(index, 2);
    await mic.event('off');
    expect(voice.enabled, isFalse);
    await show(true);
    await mic.start();
    await mic.event('final', 'далее');
    expect(index, 2);
    expect(finished, 0);
    await tester.tap(find.text('go'));
    expect(finished, 1);
  });
  testWidgets('permission denial and unavailable offline assets', (
    tester,
  ) async {
    final mic = MockVoice();
    for (final failure in ['denied', 'notifications', 'model', 'microphone']) {
      await mic.start(ready: false);
      await mic.event(failure);
      expect(voice.enabled, isFalse);
      expect(voice.error, isNotEmpty);
    }
  });
  testWidgets('unified initialization cannot activate after real background', (
    tester,
  ) async {
    final mic = MockVoice();
    await mic.start(unified: true, ready: false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(voice.enabled, isTrue); // Android audio permission dialog.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(voice.enabled, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await mic.event('ready');
    expect(voice.enabled, isFalse);
    expect(voice.dataEntryEnabled, isFalse);
  });
  testWidgets(
    'permission focus interruption resumes explicitly requested voice',
    (tester) async {
      final mic = MockVoice();
      await mic.start(unified: true, ready: false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(voice.enabled, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await mic.event('ready');
      expect(voice.enabled, isTrue);
      expect(voice.dataEntryEnabled, isTrue);
      await voice.stop();
      expect(voice.enabled, isFalse);
    },
  );
}
