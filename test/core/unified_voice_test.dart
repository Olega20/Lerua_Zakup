import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice.dart';

import '../mock_voice.dart';

void main() {
  const menu = {
    Command.purchase,
    Command.order,
    Command.transfer,
    Command.inventory,
    Command.calendar,
    Command.settings,
    Command.catalog,
    Command.supplierLinks,
    Command.organizations,
    Command.warehouseLog,
  };

  test('explicit menu opener with harmless surrounding words', () {
    expect(
      parseUnifiedMenuCommand('Ну, пожалуйста, открой закупку', menu),
      Command.purchase,
    );
    expect(
      parseUnifiedMenuCommand(
        'Можешь открыть организации и способы оплаты пожалуйста',
        menu,
      ),
      Command.organizations,
    );
    expect(
      parseUnifiedMenuCommand('Откройте товары и поставщики', menu),
      Command.supplierLinks,
    );
    expect(
      parseUnifiedMenuCommand('Так, давай открой журнал склада сейчас', menu),
      Command.warehouseLog,
    );
    expect(
      parseUnifiedMenuCommand('открыть инвентаризацию', menu),
      Command.inventory,
    );
    expect(
      parseUnifiedMenuCommand('Пожалуйста, открой календарь!', menu),
      Command.calendar,
    );
  });

  test('reject alternatives, negation, embedded ordinary speech and malformed tails', () {
    for (final phrase in [
      'закупку',
      'вчера открыл закупку',
      'не открой закупку',
      'открой закупку или заказ',
      'открой закупку либо заказ',
      'открой закупку и заказ',
      'открой закупку, открой заказ',
      'открой закупку, пожалуйста, не заказ',
      'открой закупку вместо заказа',
      'открой закупку завтра',
      'открой закупку склад 2Ф черри 3 кг',
      'открой закупку, отправь',
      'переоткрой закупку',
      'открой закуп',
      'откройте',
      'я вчера сказал открой закупку',
    ]) {
      expect(parseUnifiedMenuCommand(phrase, menu), isNull, reason: phrase);
    }
  });

  test('only one allowed menu section, never item movement or route exit', () {
    expect(parseUnifiedMenuCommand('открой закупку', {Command.order}), isNull);
    expect(
      parseUnifiedMenuCommand('открой товары и поставщики', {Command.catalog}),
      isNull,
    );
    expect(
      parseUnifiedMenuCommand('открой закупку или заказ', {Command.purchase}),
      isNull,
    );
    expect(parseUnifiedMenuCommand('открой закупку', {}), isNull);
    for (final phrase in [
      'назад',
      'верни',
      'далее',
      'открой назад',
      'открой далее',
    ]) {
      expect(
        parseUnifiedMenuCommand(phrase, {
          Command.back,
          Command.previous,
          Command.next,
        }),
        isNull,
      );
    }
  });

  testWidgets('unified menu fallback runs exactly once after complete final', (
    tester,
  ) async {
    final opened = <Command>[];
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Scaffold(
          body: VoiceTarget(
            actions: {
              Command.purchase: () => opened.add(Command.purchase),
              Command.order: () => opened.add(Command.order),
            },
            child: const Text('Menu'),
          ),
        ),
      ),
    );
    final mic = MockVoice();
    await mic.start(unified: true);
    expect(voice.dataEntryEnabled, isTrue);
    final partial = jsonEncode([
      {'text': 'открой', 'start': .1, 'end': .4},
      {'text': 'закупку', 'start': .5, 'end': .9},
    ]);
    await mic.event('partial_nav', partial, 0);
    await mic.event('partial_nav', partial, 0);
    await mic.event('commit_nav', partial, 1);
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    await mic.event('final', 'Ну, пожалуйста, открой закупку', 1);
    await mic.event('final', 'Ну, пожалуйста, открой закупку', 1);
    await tester.pumpAndSettle();
    expect(opened, [Command.purchase]);
    await mic.event('final', 'Открой закупку или заказ', 2);
    await mic.event('final', 'Открой закупку склад 2Ф черри 3 кг', 3);
    await mic.event('final', 'Не открой закупку', 4);
    await tester.pumpAndSettle();
    expect(opened, [Command.purchase]);
    await mic.event('final', 'Открой заказ', 5);
    await tester.pumpAndSettle();
    expect(opened, [Command.purchase, Command.order]);
  });

  for (final kind in ['draft', 'picker', 'operation start']) {
    testWidgets('courteous menu fallback cannot escape $kind context', (
      tester,
    ) async {
      var menuOpens = 0;
      var dataFinals = 0;
      var pickerFinals = 0;
      var starts = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [VoiceRoutes()],
          home: Scaffold(
            body: VoiceTarget(
              actions: {Command.purchase: () => menuOpens++},
              child: VoiceTarget(
                actions: const {},
                onData: kind == 'draft'
                    ? (text, stillValid) async {
                        if (stillValid()) dataFinals++;
                        return 'Не распознаны данные';
                      }
                    : null,
                dataReady: kind == 'draft',
                warehouseRows: kind == 'picker'
                    ? const [
                        {'id': 42, 'name': '2Ф'},
                      ]
                    : null,
                onWords: kind == 'picker'
                    ? (words) {
                        pickerFinals++;
                        return false;
                      }
                    : null,
                startCommand: kind == 'operation start'
                    ? Command.inventory
                    : null,
                onStart: kind == 'operation start'
                    ? (_) async {
                        starts++;
                      }
                    : null,
                child: Text(kind),
              ),
            ),
          ),
        ),
      );
      final mic = MockVoice();
      await mic.start(unified: true);
      final partial = jsonEncode([
        {'text': 'открой', 'start': .1, 'end': .4},
        {'text': 'закупку', 'start': .5, 'end': .9},
      ]);
      await mic.event('partial_nav', partial, 0);
      await mic.event('commit_nav', partial, 1);
      await tester.pumpAndSettle();
      expect(menuOpens + dataFinals + pickerFinals + starts, 0);
      await mic.event('final', 'Пожалуйста, открой закупку', 1);
      await mic.event('final', 'Пожалуйста, открой закупку', 1);
      await tester.pumpAndSettle();
      expect(menuOpens, 0);
      expect(starts, 0);
      expect(dataFinals, kind == 'draft' ? 1 : 0);
      expect(pickerFinals, kind == 'picker' ? 1 : 0);
    });
  }
}
