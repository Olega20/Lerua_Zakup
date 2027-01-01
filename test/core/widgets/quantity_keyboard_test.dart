import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';

void main() {
  for (final size in [const Size(320, 568), const Size(412, 800)]) {
    testWidgets('compact keypad preserves touch targets at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                QuantityKeyboard(controller: controller, onChanged: () {}),
              ],
            ),
          ),
        ),
      );
      final keypad = find.byType(QuantityKeyboard);
      expect(tester.getSize(keypad).height, lessThanOrEqualTo(208));
      for (final digit in ['7', '0', ',']) {
        final rect = tester.getRect(find.widgetWithText(FilledButton, digit));
        expect(rect.height, greaterThanOrEqualTo(48));
        expect(rect.width, greaterThanOrEqualTo(48));
      }
      final mode = find.byTooltip('Открыть калькулятор');
      expect(tester.getSize(mode).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(mode).height, greaterThanOrEqualTo(48));
      await tester.tap(find.widgetWithText(FilledButton, '7'));
      expect(controller.text, '7');
      final deletion = find.byIcon(Icons.backspace_outlined);
      expect(
        tester
            .widget<Tooltip>(
              find.ancestor(of: deletion, matching: find.byType(Tooltip)),
            )
            .message,
        'Удалить символ',
      );
      expect(tester.widget<Icon>(deletion).semanticLabel, 'Удалить символ');
      await tester.tap(deletion);
      expect(controller.text, isEmpty);
      await tester.tap(find.byIcon(Icons.calculate_outlined));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(keypad).height,
        lessThanOrEqualTo(size.width >= 360 ? 208 : 240),
      );
      for (final key in ['7', '0', '=']) {
        final rect = tester.getRect(find.widgetWithText(FilledButton, key));
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(rect.width, greaterThanOrEqualTo(44));
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('inserts decimal separator at the cursor in a later operand', (
    tester,
  ) async {
    final controller = TextEditingController(text: '98.6-14');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: controller, readOnly: true),
              QuantityKeyboard(controller: controller, onChanged: () {}),
            ],
          ),
        ),
      ),
    );

    controller.selection = const TextSelection.collapsed(offset: 6);
    await tester.tap(find.widgetWithText(FilledButton, ','));
    await tester.pump();

    expect(controller.text, '98.6-1,4');
    expect(controller.selection.baseOffset, 7);
  });

  testWidgets('replaces selected text when a keypad digit is pressed', (
    tester,
  ) async {
    final controller = TextEditingController(text: '12345');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: controller, readOnly: true),
              QuantityKeyboard(controller: controller, onChanged: () {}),
            ],
          ),
        ),
      ),
    );

    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 4);
    await tester.tap(find.widgetWithText(FilledButton, '9'));
    await tester.pump();

    expect(controller.text, '195');
    expect(controller.selection.baseOffset, 2);
  });
  testWidgets(
    'hide keypad to view full form and restore it without changing input',
    (tester) async {
      final controller = TextEditingController(text: '123');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                QuantityKeyboard(controller: controller, onChanged: () {}),
              ],
            ),
          ),
        ),
      );
      final full = tester.getSize(find.byType(QuantityKeyboard)).height;
      await tester.tap(find.byTooltip('Скрыть клавиатуру'));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(QuantityKeyboard)).height,
        lessThan(full),
      );
      expect(find.widgetWithText(FilledButton, '7'), findsNothing);
      expect(controller.text, '123');
      await tester.tap(find.byTooltip('Показать клавиатуру'));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(QuantityKeyboard)).height, full);
      expect(find.widgetWithText(FilledButton, '7'), findsOneWidget);
      expect(controller.text, '123');
    },
  );
}
