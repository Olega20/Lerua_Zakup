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
    this.fontSize = 16,
    this.icon,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    this.alignment = Alignment.centerLeft,
  });

  final String title;
  final VoidCallback? onTap;
  final double fontSize;
  final IconData? icon;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppTheme.controlRadius);
    final titleStyle = Theme.of(context).textTheme.titleMedium?.copyWith(
      color: colors.primary,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Ink(
          decoration: BoxDecoration(
            color: colors.primary.withOpacity(AppTheme.surfaceOpacity),
            borderRadius: radius,
            border: Border.all(
              color: colors.primary.withOpacity(AppTheme.borderOpacity),
              width: AppTheme.borderWidth,
            ),
          ),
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
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            textAlign: icon == null && alignment == Alignment.center
                                ? TextAlign.center
                                : TextAlign.start,
                            style: titleStyle,
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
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
