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
}
