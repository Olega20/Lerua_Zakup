import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/core/voice.dart';

import 'mock_voice.dart';

void main() {
  testWidgets('only current picker warehouse names reach native context', (
    tester,
  ) async {
    final mic = MockVoice();
    await mic.start();
    final rows = ValueNotifier<List<Map<String, Object?>>>([
      {'id': 42, 'name': 'Парус 7Б'},
      {'id': 57, 'name': 'Орион'},
    ]);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [VoiceRoutes()],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (dialog) => ValueListenableBuilder(
                  valueListenable: rows,
                  builder: (_, available, _) => AlertDialog(
                    title: WarehouseTitle(
                      title: 'choose warehouse',
                      rows: available,
                      select: (_) => true,
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => showDialog<void>(
                          context: dialog,
                          builder: (_) =>
                              const AlertDialog(title: Text('other route')),
                        ),
                        child: const Text('cover'),
                      ),
                    ],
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
    expect(mic.bias.last, contains('парус 7б'));
    expect(mic.bias.last, contains('парус семь бэ'));
    expect(mic.bias.last, contains('орион'));
    rows.value = [
      {'id': 42, 'name': 'Кварц 8Д'},
      {'id': 99, 'name': 'Вега'},
    ];
    await tester.pumpAndSettle();
    expect(mic.bias.last, contains('кварц восемь дэ'));
    expect(mic.bias.last, contains('вега'));
    expect(mic.bias.last, isNot(contains('парус')));
    expect(mic.bias.last, isNot(contains('орион')));
    await tester.tap(find.text('cover'));
    await tester.pumpAndSettle();
    expect(mic.bias.last, isEmpty);
    await mic.event('final', 'назад');
    await tester.pumpAndSettle();
    expect(mic.bias.last, contains('вега'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(mic.bias.last, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(mic.bias.last, contains('вега'));
    await voice.stop();
    expect(mic.bias.last, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('generic spoken warehouse codes match complete unique IDs', () {
    final rows = <Map<String, Object?>>[
      {'id': 42, 'name': 'Парус 7Б'},
      {'id': 57, 'name': 'Орион 8Д'},
    ];
    expect(resolveWarehouses('парус семь бэ', rows), {42});
    expect(resolveWarehouses('орион восемь дэ', rows), {57});
    // The pinned Russian model also emitted Latin 8D for Cyrillic 8Д.
    expect(resolveWarehouses('орион 8D', rows), {57});
    expect(
      resolveWarehouses('орион 8D', [
        ...rows,
        {'id': 112, 'name': 'Орион 8D'},
      ]),
      isNull,
    );
    expect(resolveWarehouses('парус семь', rows), isNull);
    expect(
      resolveWarehouses('парус семь бэ', [
        ...rows,
        {'id': 99, 'name': 'Парус семь бэ'},
      ]),
      isNull,
    );
  });
}
