import 'package:material_ui/material_ui.dart';

abstract final class AppTheme {
  static const Color defaultSeedColor = Color(0xFF2E7D32);
  static const double borderOpacity = 0.58;
  static const double surfaceOpacity = 0.10;
  static const double controlRadius = 13;
  static const double borderWidth = 1;
  static const double mainMenuFontSize = 20;
  static const double secondaryMenuFontSize = 16;
  static const double actionFontSize = 14;
  static const double keypadKeyFontSize = 22;
  static const double keypadOperatorFontSize = 18;

  static BorderRadius get controlBorderRadius =>
      BorderRadius.circular(controlRadius);

  static BorderSide controlBorderSide(ColorScheme colors) => BorderSide(
    color: colors.primary.withOpacity(borderOpacity),
    width: borderWidth,
  );

  static Color controlSurfaceColor(ColorScheme colors) =>
      colors.primary.withOpacity(surfaceOpacity);

  static RoundedRectangleBorder controlShape(ColorScheme colors) =>
      RoundedRectangleBorder(
        borderRadius: controlBorderRadius,
        side: controlBorderSide(colors),
      );

  static BoxDecoration controlDecoration(ColorScheme colors) => BoxDecoration(
    color: controlSurfaceColor(colors),
    borderRadius: controlBorderRadius,
    border: Border.fromBorderSide(controlBorderSide(colors)),
  );

  static ThemeData light({Color seedColor = defaultSeedColor}) =>
      _build(seedColor: seedColor, brightness: Brightness.light);

  static ThemeData dark({Color seedColor = defaultSeedColor}) =>
      _build(seedColor: seedColor, brightness: Brightness.dark);

  static ThemeData _build({
    required Color seedColor,
    required Brightness brightness,
  }) {
    final colors = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    // One shared visual language for every interactive surface.
    final outline = colors.primary.withOpacity(borderOpacity);
    final subtleFill = controlSurfaceColor(colors);
    final radius = controlBorderRadius;
    final roundedShape = controlShape(colors);

    return ThemeData(
      brightness: brightness,
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
      splashColor: colors.primary.withOpacity(0.12),
      highlightColor: colors.primary.withOpacity(0.07),
      hoverColor: colors.primary.withOpacity(0.06),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        surfaceTintColor: colors.primary.withOpacity(0.04),
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: colors.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: colors.surfaceContainerLow,
        surfaceTintColor: colors.surface,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: roundedShape,
      ),
      expansionTileTheme: ExpansionTileThemeData(
        backgroundColor: subtleFill,
        collapsedBackgroundColor: subtleFill,
        iconColor: colors.primary,
        collapsedIconColor: colors.primary,
        textColor: colors.onSurface,
        collapsedTextColor: colors.onSurface,
        shape: roundedShape,
        collapsedShape: roundedShape,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceContainer,
        surfaceTintColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: outline, width: borderWidth),
        ),
        textStyle: TextStyle(color: colors.onSurface),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(controlRadius),
          ),
          side: controlBorderSide(colors),
        ),
      ),
      listTileTheme: ListTileThemeData(
        tileColor: subtleFill,
        selectedTileColor: colors.primary.withOpacity(0.12),
        iconColor: colors.primary,
        selectedColor: colors.primary,
        textColor: colors.onSurface,
        shape: roundedShape,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        minVerticalPadding: 8,
        dense: false,
        horizontalTitleGap: 12,
        minLeadingWidth: 28,
        titleTextStyle: TextStyle(
          color: colors.primary,
          fontSize: secondaryMenuFontSize,
          fontWeight: FontWeight.w600,
        ),
        subtitleTextStyle: TextStyle(
          color: colors.onSurfaceVariant,
          fontSize: 12,
          height: 1.25,
        ),
        leadingAndTrailingTextStyle: TextStyle(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: colors.onPrimary,
          disabledBackgroundColor: colors.surfaceContainerHighest,
          disabledForegroundColor: colors.onSurface.withOpacity(0.38),
          minimumSize: const Size(48, 46),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: roundedShape,
          side: controlBorderSide(colors),
          textStyle: const TextStyle(
            fontSize: actionFontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.primary,
          side: controlBorderSide(colors),
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: roundedShape,
          textStyle: const TextStyle(
            fontSize: actionFontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colors.primary,
          backgroundColor: subtleFill,
          side: controlBorderSide(colors),
          minimumSize: const Size(44, 42),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: roundedShape,
          textStyle: const TextStyle(
            fontSize: actionFontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: colors.primary,
          backgroundColor: subtleFill,
          minimumSize: const Size(42, 42),
          shape: roundedShape,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: subtleFill,
        selectedColor: colors.primary.withOpacity(0.14),
        disabledColor: colors.surfaceContainerHighest,
        side: BorderSide(color: outline, width: 1),
        shape: roundedShape,
        labelStyle: TextStyle(color: colors.onSurface),
        secondaryLabelStyle: TextStyle(color: colors.primary),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.onPrimary
                : colors.primary,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.primary
                : subtleFill,
          ),
          side: WidgetStateProperty.all(controlBorderSide(colors)),
          shape: WidgetStateProperty.all(roundedShape),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        textStyle: TextStyle(color: colors.onSurface),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colors.surfaceContainer),
          surfaceTintColor: WidgetStatePropertyAll(colors.surface),
          side: WidgetStatePropertyAll(controlBorderSide(colors)),
          shape: WidgetStatePropertyAll(roundedShape),
          elevation: const WidgetStatePropertyAll(2),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: colors.primary,
        unselectedLabelColor: colors.onSurfaceVariant,
        indicatorColor: colors.primary,
        dividerColor: outline,
        indicatorSize: TabBarIndicatorSize.tab,
        overlayColor: WidgetStatePropertyAll(subtleFill),
        labelStyle: const TextStyle(fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: colors.surface,
        headerBackgroundColor: colors.primary,
        headerForegroundColor: colors.onPrimary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: outline, width: 1),
        ),
        dayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.onPrimary;
          if (states.contains(WidgetState.disabled)) {
            return colors.onSurface.withOpacity(0.35);
          }
          return colors.onSurface;
        }),
        dayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.primary;
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return subtleFill;
          }
          return Colors.transparent;
        }),
        todayForegroundColor: WidgetStatePropertyAll(colors.primary),
        todayBorder: BorderSide(color: colors.primary, width: 1),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colors.primary,
        inactiveTrackColor: outline,
        thumbColor: colors.primary,
        overlayColor: colors.primary.withOpacity(0.12),
        valueIndicatorColor: colors.primary,
        valueIndicatorTextStyle: TextStyle(color: colors.onPrimary),
        trackHeight: 4,
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(subtleFill),
        dataRowColor: WidgetStatePropertyAll(colors.surface),
        headingTextStyle: TextStyle(
          color: colors.onSurface,
          fontWeight: FontWeight.w700,
        ),
        dividerThickness: 1,
        decoration: BoxDecoration(
          border: Border.all(color: outline, width: borderWidth),
          borderRadius: radius,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: controlBorderSide(colors),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: outline, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.primary, width: 1.8),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.error, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: colors.error, width: 1.8),
        ),
        labelStyle: TextStyle(color: colors.onSurfaceVariant),
        floatingLabelStyle: TextStyle(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        side: BorderSide(color: outline, width: 1.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.primary;
          return colors.surface;
        }),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.primary;
          return colors.onSurfaceVariant;
        }),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.onPrimary;
          return colors.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.primary;
          }
          return colors.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? colors.primary : outline,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant.withOpacity(0.7),
        thickness: 1,
        space: 1,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.primary,
        linearTrackColor: subtleFill,
        circularTrackColor: outline,
        linearMinHeight: 3,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        shape: RoundedRectangleBorder(borderRadius: radius),
        elevation: 2,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
      dialogTheme: DialogThemeData(
        shape: roundedShape,
        surfaceTintColor: colors.surface,
      ),
    );
  }
}
