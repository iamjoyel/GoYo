import 'package:flutter/material.dart';

import '../app_theme.dart';

/// What lies behind a [DraggableScrollableSheet], painted only where the
/// sheet leaves it in view.
///
/// Explore's list opens over a live map. The map kept being drawn underneath
/// it, pins, tiles and chips, on every frame of a scroll: on a OnePlus Nord
/// the list moved at 15 frames a second with the map out of sight below it.
/// A clip costs nothing to look at, since the sheet already hides what it
/// removes, and the engine skips everything outside it.
class UnderSheet extends StatelessWidget {
  const UnderSheet({
    super.key,
    required this.sheet,
    required this.slide,
    required this.child,
  });

  final DraggableScrollableController sheet;

  /// The sheet's entrance: 0 is wholly below the screen, 1 is in place.
  final Animation<double> slide;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
        clipper: _AboveSheet(sheet, slide),
        // Its own layer, so moving the sheet moves the clip and repaints none
        // of what is behind it.
        child: RepaintBoundary(child: child),
      );
}

class _AboveSheet extends CustomClipper<Rect> {
  _AboveSheet(this.sheet, this.slide)
      : super(reclip: Listenable.merge([sheet, slide]));

  final DraggableScrollableController sheet;
  final Animation<double> slide;

  @override
  Rect getClip(Size size) {
    if (!sheet.isAttached) return Offset.zero & size;
    final top = size.height * (2 - sheet.size - slide.value);
    // The page shows through the sheet's rounded corners.
    final bottom = (top + GoYoRadius.sheet + 1).clamp(0.0, size.height);
    return Rect.fromLTRB(0, 0, size.width, bottom);
  }

  @override
  bool shouldReclip(_AboveSheet old) => old.sheet != sheet || old.slide != slide;
}
