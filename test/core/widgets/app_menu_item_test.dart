import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';
import 'package:lerua_zakup/core/widgets/app_menu_item.dart';

void main() {
  testWidgets('menu levels share one surface and permit wrapping', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              AppMenuItem(
                title: 'Прочие действия',
                fontSize: 20,
                alignment: Alignment.center,
                onTap: () => tapped = true,
              ),
              AppMenuItem(
                title: 'Актуальные товары МойСклад',
                subtitle: 'Список товаров и настройка актуальности',
                fontSize: 16,
                icon: Icons.inventory_2_outlined,
                onTap: () => tapped = true,
              ),
            ],
          ),
        ),
      ),
    );

    final titles = tester.widgetList<Text>(
      find.descendant(
        of: find.byType(AppMenuItem),
        matching: find.byType(Text),
      ),
    );
    expect(titles.first.maxLines, isNull);
    expect(titles.first.softWrap, isTrue);
    final secondaryTitle = titles.elementAt(1);
    expect(secondaryTitle.maxLines, isNull);
    expect(secondaryTitle.softWrap, isTrue);
    expect(titles.first.style!.fontSize, 20);
    expect(secondaryTitle.style!.fontSize, 16);

    final items = find.byType(AppMenuItem);
    final firstInk = tester.widget<Ink>(
      find.descendant(of: items.at(0), matching: find.byType(Ink)),
    );
    final secondInk = tester.widget<Ink>(
      find.descendant(of: items.at(1), matching: find.byType(Ink)),
    );
    expect(firstInk.decoration, secondInk.decoration);

    await tester.tap(find.text('Прочие действия'));
    expect(tapped, isTrue);
  });

  testWidgets('scales all secondary menu titles using the longest label', (
    tester,
  ) async {
    late double narrowSize;
    late double wideSize;
    late double primaryNarrowSize;
    late double primaryWideSize;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) {
            const titles = [
              'Актуальные товары МойСклад',
              'Товары в минусе',
              'Организации и способы оплаты',
            ];
            narrowSize = AppMenuItem.fitFontSize(
              context,
              availableWidth: 150,
              titles: titles,
              baseFontSize: 16,
            );
            wideSize = AppMenuItem.fitFontSize(
              context,
              availableWidth: 600,
              titles: titles,
              baseFontSize: 16,
            );
            const primaryTitles = [
              'Закупка',
              'Заказ',
              'Перемещение',
              'Инвентаризация',
              'Прочие действия',
              'Настройки',
            ];
            primaryNarrowSize = AppMenuItem.fitFontSize(
              context,
              availableWidth: 140,
              titles: primaryTitles,
              baseFontSize: AppTheme.mainMenuFontSize,
              minimumFontSize: 16,
            );
            primaryWideSize = AppMenuItem.fitFontSize(
              context,
              availableWidth: 400,
              titles: primaryTitles,
              baseFontSize: AppTheme.mainMenuFontSize,
              minimumFontSize: 16,
            );
            return const Scaffold(body: SizedBox.shrink());
          },
        ),
      ),
    );

    expect(narrowSize, lessThan(16));
    expect(narrowSize, greaterThanOrEqualTo(12));
    expect(wideSize, greaterThan(narrowSize));
    expect(wideSize, lessThanOrEqualTo(16));
    expect(primaryNarrowSize, lessThan(AppTheme.mainMenuFontSize));
    expect(primaryNarrowSize, greaterThanOrEqualTo(16));
    expect(primaryWideSize, AppTheme.mainMenuFontSize);
  });

  testWidgets(
    'long menu title wraps instead of truncating on a narrow screen',
    (tester) async {
      tester.view.physicalSize = const Size(280, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(8),
              child: AppMenuItem(
                title: 'Актуальные товары МойСклад',
                fontSize: 16,
                onTap: null,
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(
        find.text('Актуальные товары МойСклад'),
      );
      expect(title.maxLines, isNull);
      expect(title.softWrap, isTrue);
      expect(title.overflow, isNull);
      expect(
        tester.getSize(find.text('Актуальные товары МойСклад')).height,
        greaterThan(24),
      );
    },
  );
}
