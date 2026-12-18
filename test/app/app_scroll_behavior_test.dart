import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_scroll_behavior.dart';

void main() {
  group('AppScrollBehavior', () {
    testWidgets('uses clamping physics instead of stretch overscroll', (
      tester,
    ) async {
      late ScrollPhysics physics;
      late Widget child;
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: const AppScrollBehavior(),
          home: Builder(
            builder: (context) {
              final behavior = ScrollConfiguration.of(context);
              physics = behavior.getScrollPhysics(context);
              child = const SizedBox(key: ValueKey('scroll-child'));
              return behavior.buildOverscrollIndicator(
                context,
                child,
                const ScrollableDetails(direction: AxisDirection.down),
              );
            },
          ),
        ),
      );

      expect(physics, isA<ClampingScrollPhysics>());
      expect(find.byKey(const ValueKey('scroll-child')), findsOneWidget);
      expect(
        tester.widget(find.byKey(const ValueKey('scroll-child'))),
        same(child),
      );
    });
  });
}
