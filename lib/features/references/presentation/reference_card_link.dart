import 'package:material_ui/material_ui.dart';

class ReferenceCardLink extends StatelessWidget {
  const ReferenceCardLink(
    this.label, {
    super.key,
    required this.onTap,
    this.style,
    this.textAlign,
  });

  final String label;
  final VoidCallback? onTap;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final text = Text(label, style: style, textAlign: textAlign);
    if (onTap == null) return text;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: text,
    );
  }
}
