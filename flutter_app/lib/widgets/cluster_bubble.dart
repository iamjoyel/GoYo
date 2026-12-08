/// The numbered bubble Explore draws for a group of spots: a navy disc in
/// the pin head's white ring and drop shadow, with the count in white, so a
/// group reads as the same family as the pins round it.
///
/// It is painted rather than built from widgets because the globe draws it
/// too. Below zoom 4 the surface takes over from the map and paints the same
/// clusters onto one canvas, where a widget each would be a layout each, a
/// frame. One function, [paintClusterBubble], draws for both, so the two put
/// down the same pixels and the swap at the floor can't be seen.
/// [ClusterBubble] is the map's widget round it: the press, the tap, and what
/// a screen reader hears.
library;

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// The bubble's `Marker` box on the map: the largest disc, 52, with a little
/// room round it, and above the 44 px a thumb needs.
const double kClusterMarkerBox = 56;

/// How far a group of filtered-out spots is faded: the map's dimmed pin, so
/// a faded bubble and a faded pin read as one thing.
const double kClusterDimmedOpacity = 0.3;

/// The count as the bubble shows it: the number up to 999, then thousands,
/// with one decimal below 10k ("1.2k") and none from there ("12k").
///
/// Truncated, never rounded: a bubble of 1,049 spots must not promise
/// 1,100. A count below 2 is not a cluster, but it still gets its number
/// rather than an error.
String clusterLabel(int count) {
  if (count < 1000) return '$count';
  if (count < 10000) {
    final tenths = count ~/ 100;
    final whole = tenths ~/ 10, tenth = tenths % 10;
    return tenth == 0 ? '${whole}k' : '$whole.${tenth}k';
  }
  return '${count ~/ 1000}k';
}

/// How wide the disc is for [count] spots.
///
/// It steps as the label gets longer (one digit, two, three, then
/// thousands), so the count always fits inside the ring, up to the largest
/// text size [clusterLabelScaler] lets it reach.
double clusterDiameter(int count) {
  if (count < 10) return 36;
  if (count < 100) return 42;
  if (count < 1000) return 48;
  return 52;
}

/// The count's text. Tabular figures, so "111" is as wide as "999" and a
/// label never shifts sideways as its count changes.
TextSpan clusterLabelSpan(int count) => TextSpan(
  text: clusterLabel(count),
  style: GoYoType.strongSmall.copyWith(
    color: Colors.white,
    fontFeatures: const [FontFeature.tabularFigures()],
  ),
);

/// The label follows the traveller's text size, up to a point: past 1.3 a
/// count no longer fits its disc.
TextScaler clusterLabelScaler(TextScaler scaler) =>
    scaler.clamp(maxScaleFactor: 1.3);

// dart format off
/// The pin head's drop onto the tiles, unchanged, so a bubble sits on the
/// map exactly as a pin does. Left unformatted: the house check wants the
/// reason on the same line as the shadow, and the formatter moves it off.
final BoxShadow _drop = BoxShadow( // ignore: soft-depth -- map art: the bubble's drop onto tiles
  color: GoYo.abyss.withValues(alpha: 0.35),
  blurRadius: 6,
  offset: const Offset(0, 3),
);
// dart format on
final Paint _dropPaint = _drop.toPaint();
final Paint _white = Paint()..color = Colors.white;
final Paint _abyss = Paint()..color = GoYo.abyss;

/// The pin head's white ring.
const double _ring = 2.5;

/// The saved dot: a small accent disc in a fine white ring.
const double _dotRadius = 8, _dotRing = 1.5;

/// Along each axis, this much of the radius puts the saved dot's centre on
/// the ring itself, up and to the right: the bubble's shoulder.
const double _shoulder = 0.72;

/// The saved dot's bookmark. One glyph at one size on every bubble, map and
/// globe alike, so it is laid out once.
final TextPainter _bookmark = TextPainter(
  text: TextSpan(
    text: String.fromCharCode(Icons.bookmark_rounded.codePoint),
    style: TextStyle(
      fontSize: 10,
      height: 1,
      color: Colors.white,
      fontFamily: Icons.bookmark_rounded.fontFamily,
      package: Icons.bookmark_rounded.fontPackage,
    ),
  ),
  textDirection: TextDirection.ltr,
)..layout();

/// Paints one bubble centred on [centre]: the drop shadow, the white ring,
/// the navy disc, [label] in the middle, and the saved dot on its shoulder
/// when [saved]. The map's [ClusterBubble] and the globe both draw through
/// here, so the two can't drift apart.
///
/// [label] is the count laid out by the caller from [clusterLabelSpan], once
/// per count rather than once a frame; null paints the disc alone.
/// [opacity] fades the whole bubble as one, through a single layer, so the
/// ring never shows through the disc. Zero, or anything that is not a
/// number, paints nothing.
void paintClusterBubble(
  Canvas canvas,
  Offset centre,
  int count, {
  TextPainter? label,
  bool saved = false,
  double opacity = 1,
}) {
  if (!(opacity > 0)) return;
  final r = clusterDiameter(count) / 2;
  final dot = saved ? centre + Offset(r * _shoulder, -r * _shoulder) : null;
  final layer = opacity < 1;
  if (layer) {
    // Bounded to the art, its blur and the dot included, so a faded bubble
    // costs a layer its own size rather than the whole canvas's.
    var bounds = Rect.fromCircle(
      center: centre + _drop.offset,
      radius: r + _drop.blurSigma * 3,
    ).expandToInclude(Rect.fromCircle(center: centre, radius: r));
    if (dot != null) {
      bounds = bounds.expandToInclude(
        Rect.fromCircle(center: dot, radius: _dotRadius + _dotRing),
      );
    }
    canvas.saveLayer(
      bounds,
      Paint()..color = Colors.white.withValues(alpha: opacity),
    );
  }

  canvas.drawCircle(centre + _drop.offset, r, _dropPaint);
  canvas.drawCircle(centre, r, _white);
  canvas.drawCircle(centre, r - _ring, _abyss);
  if (label != null) {
    label.paint(canvas, centre - Offset(label.width / 2, label.height / 2));
  }
  if (dot != null) {
    canvas.drawCircle(dot, _dotRadius + _dotRing, _white);
    // Read at paint time: the accent's weight follows the theme.
    canvas.drawCircle(dot, _dotRadius, Paint()..color = GoYo.accent);
    _bookmark.paint(
      canvas,
      dot - Offset(_bookmark.width / 2, _bookmark.height / 2),
    );
  }

  if (layer) canvas.restore();
}

/// Pressed, the bubble shrinks to this, at once, as the finger lands.
const double _pressedScale = 0.94;

/// The map's cluster marker: [paintClusterBubble] in a [kClusterMarkerBox]
/// square, with the press feedback and the tap.
class ClusterBubble extends StatefulWidget {
  const ClusterBubble({
    super.key,
    required this.count,
    required this.semanticLabel,
    required this.onTap,
    this.saved = false,
    this.dimmed = false,
  });

  /// How many spots it holds.
  final int count;

  /// A saved spot is among them: the bookmark dot.
  final bool saved;

  /// Filtered out by the search or a category: faded to
  /// [kClusterDimmedOpacity], as a filtered-out pin is.
  final bool dimmed;

  /// What a screen reader says, "12 spots, zoom in".
  final String semanticLabel;

  /// Where the finger lifted, in global coordinates, so whatever opens from
  /// the bubble can anchor on it.
  final void Function(Offset globalPosition) onTap;

  @override
  State<ClusterBubble> createState() => _ClusterBubbleState();
}

class _ClusterBubbleState extends State<ClusterBubble> {
  bool _pressed = false;

  // The count's text, laid out once per count and text size rather than on
  // every rebuild the map's marker layer makes.
  TextPainter? _label;
  int? _labelCount;
  TextScaler? _labelScaler;

  TextPainter _labelFor(int count, TextScaler scaler) {
    final cached = _label;
    if (cached != null && count == _labelCount && scaler == _labelScaler) {
      return cached;
    }
    cached?.dispose();
    _labelCount = count;
    _labelScaler = scaler;
    return _label = TextPainter(
      text: clusterLabelSpan(count),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
  }

  void _press(bool down) {
    if (_pressed != down) setState(() => _pressed = down);
  }

  // A screen reader's double-tap has no finger position: it lands on the
  // bubble's centre, where a finger would.
  void _tapFromSemantics() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    widget.onTap(box.localToGlobal(box.size.center(Offset.zero)));
  }

  @override
  void dispose() {
    _label?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = _labelFor(
      widget.count,
      clusterLabelScaler(MediaQuery.textScalerOf(context)),
    );
    return Semantics(
      container: true,
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: _tapFromSemantics,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapDown: (_) => _press(true),
        onTapUp: (d) {
          _press(false);
          widget.onTap(d.globalPosition);
        },
        onTapCancel: () => _press(false),
        child: AnimatedScale(
          scale: _pressed ? _pressedScale : 1,
          // In at once, so the feedback is on pointer-down; back out over a
          // press, or at once when the traveller asked for less motion.
          duration: _pressed || GoYoMotion.calm(context)
              ? Duration.zero
              : GoYoMotion.press,
          curve: GoYoMotion.settleCurve,
          child: CustomPaint(
            size: const Size.square(kClusterMarkerBox),
            painter: _BubblePainter(
              count: widget.count,
              label: label,
              saved: widget.saved,
              opacity: widget.dimmed ? kClusterDimmedOpacity : 1,
            ),
          ),
        ),
      ),
    );
  }
}

class _BubblePainter extends CustomPainter {
  _BubblePainter({
    required this.count,
    required this.label,
    required this.saved,
    required this.opacity,
  }) : _accent = GoYo.accent;

  final int count;
  final TextPainter label;
  final bool saved;

  /// 1, or [kClusterDimmedOpacity] when filtered out.
  final double opacity;

  // The saved dot reads the accent as it paints; a theme switch changes its
  // weight, and has to repaint the dot even when nothing else changed.
  final Color _accent;

  @override
  void paint(Canvas canvas, Size size) => paintClusterBubble(
    canvas,
    size.center(Offset.zero),
    count,
    label: label,
    saved: saved,
    opacity: opacity,
  );

  @override
  bool shouldRepaint(_BubblePainter old) =>
      old.count != count ||
      old.saved != saved ||
      old.opacity != opacity ||
      old.label != label ||
      (saved && old._accent != _accent);
}
