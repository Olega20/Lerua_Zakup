import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/widgets/app_segmented_button.dart';

void main() {
  testWidgets('keeps segmented labels on one line with a shared font size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(280, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(8),
            child: AppSegmentedButton<String>(
              options: const [
                AppSegmentOption(value: 'actual', label: 'Актуально'),
                AppSegmentOption(value: 'not_actual', label: 'Не актуально'),
                AppSegmentOption(value: 'unassigned', label: 'Не распределено'),
              ],
              selected: const {'actual'},
              onSelectionChanged: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final labels = tester.widgetList<Text>(
      find.descendant(
        of: find.byType(AppSegmentedButton<String>),
        matching: find.byType(Text),
      ),
    );
    expect(labels.length, 3);
    final fontSizes = labels.map((label) => label.style!.fontSize).toSet();
    expect(fontSizes.length, 1);
    for (final label in labels) {
      expect(label.maxLines, 1);
      expect(label.softWrap, isFalse);
      expect(label.overflow, TextOverflow.ellipsis);
    }
  });

  testWidgets('uses the normal shared font when all labels fit', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(440, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: AppSegmentedButton<String>(
            options: const [
              AppSegmentOption(value: 'one', label: 'Актуально'),
              AppSegmentOption(value: 'two', label: 'Не актуально'),
              AppSegmentOption(value: 'three', label: 'Не распределено'),
            ],
            selected: const {'one'},
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );

    final labels = tester.widgetList<Text>(
      find.descendant(
        of: find.byType(AppSegmentedButton<String>),
        matching: find.byType(Text),
      ),
    );
    expect(labels.map((label) => label.style!.fontSize).toSet(), {14.0});
  });
}
