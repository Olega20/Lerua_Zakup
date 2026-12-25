import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';

/// A non-interactive marker, styled as information rather than a disabled control.
class InfoTag extends StatelessWidget {
  const InfoTag(this.label, {super.key});
  final String label;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: AppTheme.controlDecoration(theme.colorScheme),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Text(
          label,
          softWrap: true,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}
