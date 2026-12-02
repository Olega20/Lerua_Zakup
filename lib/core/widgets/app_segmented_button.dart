import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';
import 'app_menu_item.dart';

class AppSegmentOption<T> {
  const AppSegmentOption({required this.value, required this.label});

  final T value;
  final String label;
}

/// Equal-width segmented control with one adaptive font size for every label.
class AppSegmentedButton<T> extends StatelessWidget {
  const AppSegmentedButton({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelectionChanged,
    this.emptySelectionAllowed = false,
    this.baseFontSize = AppTheme.actionFontSize,
    this.minimumFontSize = 10,
  });

  final List<AppSegmentOption<T>> options;
  final Set<T> selected;
  final ValueChanged<Set<T>>? onSelectionChanged;
  final bool emptySelectionAllowed;
  final double baseFontSize;
  final double minimumFontSize;

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final segmentWidth = constraints.maxWidth / options.length;
        final labelWidth = (segmentWidth - 16)
            .clamp(0.0, segmentWidth)
            .toDouble();
        final fontSize = AppMenuItem.fitFontSize(
          context,
          availableWidth: labelWidth,
          titles: options.map((option) => option.label),
          baseFontSize: baseFontSize,
          minimumFontSize: minimumFontSize,
        );
        return SegmentedButton<T>(
          emptySelectionAllowed: emptySelectionAllowed,
          showSelectedIcon: false,
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            ),
            textStyle: WidgetStatePropertyAll(
              TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
            ),
          ),
          segments: [
            for (final option in options)
              ButtonSegment<T>(
                value: option.value,
                label: SizedBox(
                  width: labelWidth,
                  child: Text(
                    option.label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
          selected: selected,
          onSelectionChanged: onSelectionChanged,
        );
      },
    );
  }
}
