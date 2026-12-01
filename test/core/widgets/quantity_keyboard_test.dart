import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';

void main() {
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
              QuantityKeyboard(
                controller: controller,
                onChanged: () {},
              ),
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
              QuantityKeyboard(
                controller: controller,
                onChanged: () {},
              ),
            ],
          ),
        ),
      ),
    );

    controller.selection = const TextSelection(
      baseOffset: 1,
      extentOffset: 4,
    );
    await tester.tap(find.widgetWithText(FilledButton, '9'));
    await tester.pump();

    expect(controller.text, '195');
    expect(controller.selection.baseOffset, 2);
  });
}
