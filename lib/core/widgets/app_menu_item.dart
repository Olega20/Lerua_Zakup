import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';

/// A shared framed surface for primary and secondary navigation items.
///
/// Both menu levels use the same shape, border and surface treatment. Their
/// only typographic difference is the [fontSize] supplied by the caller.
class AppMenuItem extends StatelessWidget {
  const AppMenuItem({
    super.key,
    required this.title,
    required this.onTap,
    this.fontSize = AppTheme.secondaryMenuFontSize,
    this.secondary = false,
    this.icon,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppTheme.cardHorizontalPadding,
      vertical: AppTheme.cardVerticalPadding,
    ),
    this.alignment = Alignment.centerLeft,
  });

  final String title;
  final VoidCallback? onTap;
  final double fontSize;
  final bool secondary;
  final IconData? icon;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final AlignmentGeometry alignment;

  /// Calculates one common title size for an entire menu group.
  ///
  /// The longest title determines the scale, so short labels never become
  /// larger than their neighbours when the screen gets wider.
  static double fitFontSize(
    BuildContext context, {
    required double availableWidth,
    required Iterable<String> titles,
    required double baseFontSize,
    double minimumFontSize = 12,
  }) {
    final style =
        Theme.of(context).textTheme.titleMedium
            ?.copyWith(fontSize: baseFontSize, fontWeight: FontWeight.w600) ??
        TextStyle(fontSize: baseFontSize, fontWeight: FontWeight.w600);
    var widestTitle = 0.0;
    for (final title in titles) {
      final painter = TextPainter(
        text: TextSpan(text: title, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      if (painter.width > widestTitle) widestTitle = painter.width;
      painter.dispose();
    }
    if (widestTitle <= 0 || widestTitle <= availableWidth) {
      return baseFontSize;
    }
    return (baseFontSize * availableWidth / widestTitle).clamp(
      minimumFontSize,
      baseFontSize,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = AppTheme.controlBorderRadius;
    final titleStyle = Theme.of(context).textTheme.titleMedium?.copyWith(
      color: secondary ? colors.onSurfaceVariant : colors.primary,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Ink(
          decoration: secondary
              ? BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: radius,
                  border: Border.all(color: colors.outlineVariant),
                )
              : AppTheme.controlDecoration(colors),
          child: Padding(
            padding: padding,
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, color: colors.primary),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: subtitle == null
                      ? Align(
                          alignment: alignment,
                          child: Text(
                            title,
                            softWrap: true,
                            textAlign:
                                icon == null && alignment == Alignment.center
                                ? TextAlign.center
                                : TextAlign.start,
                            style: titleStyle,
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, softWrap: true, style: titleStyle),
                            const SizedBox(height: 3),
                            Text(
                              subtitle!,
                              softWrap: true,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.onSurfaceVariant),
                            ),
                          ],
                        ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 8),
                  trailing!,
                ] else if (icon != null) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.chevron_right, color: colors.primary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
