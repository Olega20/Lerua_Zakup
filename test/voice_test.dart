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
  testWidgets('partial, duplicate, debounce, stopped and last row', (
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
    await mic.event('final', 'далее', 2);
    expect(index, 1);
    await mic.event('off');
    expect(voice.enabled, isFalse);
    await show(true);
    await mic.start();
    await mic.event('final', 'далее');
    expect(index, 1);
    expect(finished, 0);
    await tester.tap(find.text('go'));
    expect(finished, 1);
  });
  testWidgets('permission denial and unavailable offline assets', (
    tester,
  ) async {
    final mic = MockVoice();
    for (final failure in ['denied', 'model']) {
      await mic.start(ready: false);
      await mic.event(failure);
      expect(voice.enabled, isFalse);
      expect(voice.error, isNotEmpty);
    }
  });
}
