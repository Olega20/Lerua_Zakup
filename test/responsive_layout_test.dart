import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/features/home/presentation/home_screen.dart';
import 'package:lerua_zakup/features/calendar/presentation/full_calendar_screen.dart';
import 'package:lerua_zakup/core/widgets/quantity_keyboard.dart';

void main() {
  for (final size in [const Size(320, 568), const Size(360, 640)]) {
    testWidgets('standard receipt shows fields and navigation at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.resetPadding);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      // Ahem is monospace; the Roboto fixture separately validates the full long name at 320dp.
      final product = size.width == 320
          ? 'Молоко для капучино'
          : 'Молоко ультрапастеризованное для приготовления капучино';
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: ReceiveGoodsScreen(
            lines: [
              {
                'id': 1,
                'supplier_name_snapshot': 'Поставщик продуктов для кофейни',
                'product_name_snapshot': product,
                'warehouse_name_snapshot': 'Линейная 2К2',
                'warehouse_moysklad_id_snapshot': 'w',
                'quantity': 120,
                'calendar_quantity': 120,
                'conversion_factor_snapshot': 1,
                'calendar_uom_name_snapshot': 'упаковка',
                'uom_name_snapshot': 'шт',
                'purchase_price_snapshot': size.width == 320
                    ? 12.34
                    : 123456.78,
                'operation_type': 'purchase',
              },
            ],
            onConfirm: ({required items}) async => {'status': 'accepted'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keyboard = tester.getRect(find.byType(QuantityKeyboard));
      for (final label in [
        product,
        'Количество',
        '120 · упаковка',
        'Общая сумма',
        size.width == 320 ? '1\u00a0480,80 ₽' : '14\u00a0814\u00a0813,60 ₽',
      ]) {
        final rect = tester.getRect(find.text(label));
        expect(
          rect.top,
          greaterThanOrEqualTo(tester.getRect(find.byType(ListView)).top),
        );
        expect(rect.bottom, lessThanOrEqualTo(keyboard.top));
      }
      final back = tester.getRect(find.text('Назад'));
      final next = tester.getRect(find.text('Далее'));
      final confirm = tester.getRect(
        find.widgetWithText(FilledButton, 'Принять запись'),
      );
      expect(confirm.height, greaterThanOrEqualTo(48));
      expect(back.center.dy, closeTo(next.center.dy, 1));
      expect(back.center.dy, closeTo(confirm.center.dy, 4));
      expect(confirm.top, greaterThanOrEqualTo(keyboard.bottom));
      await tester.scrollUntilVisible(
        find.text('1 позиция • 1 склад'),
        -64,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('1 позиция • 1 склад'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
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
        final compactAction = find.byTooltip(step.$1);
        final action = compactAction.evaluate().isNotEmpty
            ? compactAction
            : find.text(step.$1);
        expect(action.hitTestable(), findsOneWidget);
        await tester.tap(action);
        await tester.pumpAndSettle();
        final labelRect = tester.getRect(find.text(step.$2));
        expect(labelRect.bottom, lessThanOrEqualTo(keyboard.top));
        expect(
          labelRect.top,
          greaterThanOrEqualTo(tester.getRect(find.byType(ListView)).top),
        );
      }
      final confirm = tester.getRect(find.text('Принять запись'));
      expect(confirm.top, greaterThanOrEqualTo(keyboard.bottom));
      expect(confirm.bottom, lessThanOrEqualTo(size.height));
      await tester.tap(find.byTooltip('Открыть калькулятор'));
      await tester.pumpAndSettle();
      expect(find.text('='), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
