import 'package:material_ui/material_ui.dart';

/// Keeps every scrollable's content moving as one surface at its boundaries.
/// Flutter's default Android stretch indicator can visually distort children
/// at the edge, making some controls appear to lag behind nearby text.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics();
}
