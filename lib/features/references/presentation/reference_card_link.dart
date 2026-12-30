import 'package:material_ui/material_ui.dart';

class ReferenceCardLink extends StatelessWidget {
  const ReferenceCardLink(
    this.label, {
    super.key,
    required this.onTap,
    this.style,
    this.textAlign,
    this.maxLines,
  });

  final String label;
  final VoidCallback? onTap;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
    if (onTap == null) return text;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: text,
    );
  }
}
