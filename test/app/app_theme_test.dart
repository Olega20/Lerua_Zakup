import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/app/app_theme.dart';

void main() {
  test('provides a light Material 3 theme from the selected seed', () {
    const seed = Color(0xFF1565C0);
    final theme = AppTheme.light(seedColor: seed);
    expect(theme.brightness, Brightness.light);
    expect(theme.useMaterial3, isTrue);
    expect(
      theme.colorScheme.primary,
      isNot(AppTheme.light().colorScheme.primary),
    );
  });

  test('provides a dark Material 3 theme from the same selected seed', () {
    const seed = Color(0xFF1565C0);
    final theme = AppTheme.dark(seedColor: seed);
    expect(theme.brightness, Brightness.dark);
    expect(theme.useMaterial3, isTrue);
    expect(
      theme.colorScheme.primary,
      isNot(AppTheme.dark().colorScheme.primary),
    );
  });

  test('applies the shared framed shape to interactive Material controls', () {
    final theme = AppTheme.light();
    final listShape = theme.listTileTheme.shape! as RoundedRectangleBorder;
    expect(listShape.side.width, AppTheme.borderWidth);
    expect(theme.dialogTheme.shape, isA<RoundedRectangleBorder>());
    expect(theme.datePickerTheme.shape, isA<RoundedRectangleBorder>());
    expect(theme.filledButtonTheme.style?.side, isNotNull);
    expect(theme.outlinedButtonTheme.style?.side, isNotNull);
    expect(theme.textButtonTheme.style?.side, isNotNull);
    expect(theme.iconButtonTheme.style?.shape, isNotNull);
    expect(theme.chipTheme.side, isNotNull);
    expect(theme.segmentedButtonTheme.style?.side, isNotNull);
    expect(AppTheme.borderWidth, 1);
    expect(AppTheme.pageHorizontalPadding, 12);
    expect(AppTheme.cardHorizontalPadding, 12);
    expect(AppTheme.cardVerticalPadding, 8);
    expect(AppTheme.sectionSpacing, 8);
    expect(AppTheme.itemSpacing, 6);
    expect(AppTheme.compactSpacing, 4);
    expect(
      theme.cardTheme.margin,
      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    );
    expect(
      theme.inputDecorationTheme.contentPadding,
      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
    expect(AppTheme.controlRadius, greaterThan(0));
  });

  test('selected seed color controls the shared frame and surface', () {
    final green = AppTheme.controlDecoration(AppTheme.light().colorScheme);
    final blue = AppTheme.controlDecoration(
      AppTheme.light(seedColor: const Color(0xFF1565C0)).colorScheme,
    );
    expect(green.color, isNot(blue.color));
    expect(
      (green.border! as Border).top.color,
      isNot((blue.border! as Border).top.color),
    );
  });

  test('uses green as the default seed color', () {
    expect(AppTheme.defaultSeedColor, const Color(0xFF2E7D32));
  });
  test(
    'system status bar icons stay legible on black inset in both themes',
    () {
      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        expect(
          theme.appBarTheme.systemOverlayStyle?.statusBarIconBrightness,
          Brightness.light,
        );
        expect(
          theme.appBarTheme.systemOverlayStyle?.statusBarColor,
          Colors.black,
        );
      }
    },
  );
}
