import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/features/home/presentation/home_screen.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';

void main() {
  for (final size in [
    const Size(280, 520),
    const Size(320, 568),
    const Size(412, 800),
  ]) {
    Future<void> show(WidgetTester tester, Widget screen) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: screen,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'menu remains readable and settings reachable at $size with 160% text',
      (tester) async {
        var opened = false;
        await show(
          tester,
          Scaffold(
            body: HomeScreen(
              now: DateTime(2026, 12, 23),
              onOpenCalendar: () {},
              onOpenSettings: () => opened = true,
              onShowPlaceholder: (_) {},
            ),
          ),
        );
        for (final title in [
          'Инвентаризация',
          'Прочие действия',
          'Настройки',
        ]) {
          final finder = find.text(title);
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          final paragraph = tester.renderObject<RenderParagraph>(finder);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(tester.getRect(finder).right, lessThanOrEqualTo(size.width));
        }
        await tester.tap(find.text('Настройки'));
        expect(opened, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets('receipt fields, keypad and actions at $size with 160% text', (
      tester,
    ) async {
      const product = 'Молоко ультрапастеризованное для приготовления капучино';
      await show(
        tester,
        ReceiveGoodsScreen(
          lines: const [
            {
              'id': 1,
              'supplier_name_snapshot': 'Поставщик продуктов для кофейни',
              'product_name_snapshot': product,
              'warehouse_name_snapshot': 'Склад на первом этаже',
              'warehouse_moysklad_id_snapshot': 'w',
              'quantity': 120,
              'calendar_quantity': 120,
              'conversion_factor_snapshot': 1,
              'calendar_uom_name_snapshot': 'упаковка',
              'uom_name_snapshot': 'шт',
              'purchase_price_snapshot': 123456.78,
              'operation_type': 'purchase',
            },
          ],
          onConfirm: ({required items}) async => {'status': 'accepted'},
        ),
      );
      for (final label in [product, 'Количество', 'Общая сумма']) {
        final finder = find.text(label);
        await tester.scrollUntilVisible(
          finder,
          64,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(
          tester.renderObject<RenderParagraph>(finder).didExceedMaxLines,
          isFalse,
        );
      }
      final keyboard = tester.getRect(find.byType(QuantityKeyboard));
      for (final step in [('Далее', 'Общая сумма'), ('Назад', 'Количество')]) {
        await tester.tap(find.text(step.$1));
        await tester.pumpAndSettle();
        final labelRect = tester.getRect(find.text(step.$2));
        expect(labelRect.bottom, lessThanOrEqualTo(keyboard.top));
        expect(
          labelRect.top,
          greaterThanOrEqualTo(tester.getRect(find.byType(ListView)).top),
        );
      }
      final confirm = tester.getRect(find.text('Принять'));
      expect(confirm.top, greaterThanOrEqualTo(keyboard.bottom));
      expect(confirm.bottom, lessThanOrEqualTo(size.height));
      await tester.tap(find.byTooltip('Открыть калькулятор'));
      await tester.pumpAndSettle();
      expect(find.text('='), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
