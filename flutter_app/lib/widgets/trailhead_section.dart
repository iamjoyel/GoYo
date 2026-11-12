import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../app_theme.dart';
import '../models/place_model.dart';
import '../models/trailhead.dart';
import '../services/plurals.dart';
import 'action_popover.dart';
import 'soft.dart';

/// The Trailhead card on the spot sheet, as the owner's mock-up draws it:
/// where the walk starts, how far and how long it is, a hand-off to Maps for
/// getting there, and the route map. No difficulty label (dropped by the
/// owner). The sheet owns the selection; this only draws it.
class TrailheadSection extends StatefulWidget {
  const TrailheadSection({
    super.key,
    required this.place,
    required this.trailheads,
    required this.selected,
    required this.onSelect,
    required this.onNavigate,
    required this.onViewRoutes,
    this.navigateKey,
  });

  final PlaceModel place;

  /// Never empty: the sheet leaves the section out instead.
  final List<Trailhead> trailheads;
  final Trailhead selected;
  final ValueChanged<Trailhead> onSelect;
  final ValueChanged<Trailhead> onNavigate;
  final ValueChanged<Trailhead> onViewRoutes;

  /// Put on the Navigate button, so the sheet's maps chooser can unfold
  /// out of it.
  final GlobalKey? navigateKey;

  @override
  State<TrailheadSection> createState() => _TrailheadSectionState();
}

class _TrailheadSectionState extends State<TrailheadSection> {
  /// The popover grows out of the row that opened it.
  final _seeAllKey = GlobalKey();

  static const _navigateLabel = 'Navigate to Trailhead';
  static const _routesLabel = 'View Routes';

  LatLng get _spot => LatLng(widget.place.latitude, widget.place.longitude);

  /// The card's wash: the accent, faint, so the section reads as one group
  /// without another raised slab on a sheet that already has several.
  Color get _tint => Color.alphaBlend(GoYo.verdigris.withValues(alpha: 0.08), GoYo.ground);

  void _openList() {
    ActionPopover.show(
      context: context,
      anchorKey: _seeAllKey,
      actions: [
        for (final th in widget.trailheads)
          PopoverAction(
            icon: th.id == widget.selected.id ? Icons.check_rounded : Icons.place_rounded,
            label: th.name,
            onSelected: () => widget.onSelect(th),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final th = widget.selected;
    final route = th.primaryRoute;
    final walk = trailheadWalkText(th);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.hiking_rounded, size: GoYoIconSize.large, color: GoYo.accent),
            const SizedBox(width: GoYoSpace.sm),
            Text('Trailhead', style: GoYoType.heading),
          ],
        ),
        const SizedBox(height: GoYoSpace.md),
        SoftSurface(
          color: _tint,
          padding: const EdgeInsets.all(GoYoSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (th.isRecommended) ...[
                          // Scaled down rather than overflowing beside the
                          // thumbnail on a 320 dp phone.
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: const SoftPill(label: 'Recommended Trailhead', tone: SoftTone.accent),
                          ),
                          const SizedBox(height: GoYoSpace.sm),
                        ],
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.location_on_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
                            const SizedBox(width: GoYoSpace.sm),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(th.name,
                                      style: GoYoType.strong, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  if (th.description != null)
                                    Text(th.description!,
                                        style: GoYoType.subtle, maxLines: 2, overflow: TextOverflow.ellipsis),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: GoYoSpace.md),
                  TrailThumbnail(
                    path: route?.path ?? [th.point, _spot],
                    onTap: () => widget.onViewRoutes(th),
                  ),
                ],
              ),
              const SizedBox(height: GoYoSpace.md),
              Semantics(
                label: trailheadDistanceLine(th, _spot),
                child: ExcludeSemantics(
                  child: Row(
                    children: [
                      _metric(Icons.timeline_rounded, trailheadDistanceText(th, _spot)),
                      if (walk != null) ...[
                        Container(
                          width: 1,
                          height: GoYoIconSize.small,
                          margin: const EdgeInsets.symmetric(horizontal: GoYoSpace.md),
                          color: GoYo.lineStrong,
                        ),
                        _metric(Icons.directions_walk_rounded, walk),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: GoYoSpace.md),
              _actions(th),
            ],
          ),
        ),
        if (widget.trailheads.length > 1) ...[
          const SizedBox(height: GoYoSpace.md),
          SoftPressable(
            key: _seeAllKey,
            semanticLabel: '${countLabel(widget.trailheads.length, 'trailhead')} available. See all trailheads',
            onTap: _openList,
            builder: (context, s) => SoftSurface(
              color: _tint,
              radius: GoYoRadius.control,
              pressed: s.pressed,
              padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
              // Two halves that each wrap rather than overflow: on a 320 dp
              // phone the labels take two lines instead of an ellipsis.
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.signpost_outlined, size: GoYoIconSize.regular, color: GoYo.accent),
                        const SizedBox(width: GoYoSpace.sm),
                        Flexible(
                          child: Text(
                            '${countLabel(widget.trailheads.length, 'trailhead')} available',
                            style: GoYoType.subtle.copyWith(color: GoYo.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: GoYoSpace.sm),
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            'See all trailheads',
                            textAlign: TextAlign.end,
                            style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, size: GoYoIconSize.small, color: GoYo.accent),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _metric(IconData icon, String text) => Flexible(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
            const SizedBox(width: GoYoSpace.xs + 2),
            Flexible(child: Text(text, style: GoYoType.subtle.copyWith(color: GoYo.ink))),
          ],
        ),
      );

  /// Navigate and View Routes, side by side as in the mock-up when both
  /// labels fit whole, stacked when they would not. Decided by measuring the
  /// labels at the traveller's text size rather than by a screen-width
  /// guess: at 360 dp a fixed rule left "Navigate to Tra…" on one phone
  /// and wasted a line on the next.
  Widget _actions(Trailhead th) {
    final navigate = SoftButton.primary(
      key: widget.navigateKey,
      label: _navigateLabel,
      icon: Icons.near_me_outlined,
      compact: true,
      expand: true,
      onPressed: () => widget.onNavigate(th),
    );
    final routes = SoftButton.secondary(
      label: _routesLabel,
      icon: Icons.route_rounded,
      compact: true,
      expand: true,
      onPressed: () => widget.onViewRoutes(th),
    );
    return LayoutBuilder(builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      double labelWidth(String s) {
        final painter = TextPainter(
          text: TextSpan(text: s, style: GoYoType.strongSmall),
          textScaler: scaler,
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout();
        final w = painter.width;
        painter.dispose();
        return w;
      }

      // A compact SoftButton's padding, icon and icon gap round its label.
      const chrome = GoYoSpace.lg * 2 + GoYoIconSize.small + GoYoSpace.sm;
      final navW = labelWidth(_navigateLabel) + chrome;
      final routesW = labelWidth(_routesLabel) + chrome;
      if (navW + routesW + GoYoSpace.sm > constraints.maxWidth) {
        return Column(
          children: [navigate, const SizedBox(height: GoYoSpace.sm), routes],
        );
      }
      return Row(
        children: [
          Expanded(flex: navW.round(), child: navigate),
          const SizedBox(width: GoYoSpace.sm),
          Expanded(flex: routesW.round(), child: routes),
        ],
      );
    });
  }
}

/// The route's real shape, small: no tiles and no network, so the card
/// paints the moment the trailheads arrive. A trailhead with no route gets
/// the straight line from it to the spot.
class TrailThumbnail extends StatelessWidget {
  const TrailThumbnail({super.key, required this.path, this.onTap});

  /// From the trailhead to the spot. Two points or more.
  final List<LatLng> path;
  final VoidCallback? onTap;

  // 72 x 60, the same shape as the first 96 x 80: at that size the card's
  // name column was ~2 dp short of "Holyrood Park Main Entrance" on a
  // 411 dp phone, and it wrapped onto two lines.
  static const Size size = Size(72, 60);

  /// Room round the line for the pin's head above the end point.
  static const double _padding = GoYoSpace.md + 2;

  /// [points] fitted into [box] less [padding], keeping their shape on the
  /// ground: a degree of longitude is cos(latitude) of a degree of latitude,
  /// so without that scaling a path in Edinburgh comes out nearly twice as
  /// wide as it is. Centred on the axis with room to spare; north is up. A
  /// path with no extent at all lands in the middle.
  static List<Offset> fit(List<LatLng> points, Size box, {double padding = _padding}) {
    if (points.isEmpty) return const [];
    var s = points.first.latitude, n = s;
    var w = points.first.longitude, e = w;
    for (final p in points) {
      s = math.min(s, p.latitude);
      n = math.max(n, p.latitude);
      w = math.min(w, p.longitude);
      e = math.max(e, p.longitude);
    }
    final k = math.cos((s + n) / 2 * math.pi / 180);
    final spanX = (e - w) * k, spanY = n - s;
    final innerW = box.width - padding * 2, innerH = box.height - padding * 2;
    final scale = spanX <= 0 && spanY <= 0
        ? 0.0
        : math.min(
            spanX > 0 ? innerW / spanX : double.infinity,
            spanY > 0 ? innerH / spanY : double.infinity,
          );
    final offX = (box.width - spanX * scale) / 2;
    final offY = (box.height - spanY * scale) / 2;
    return [
      for (final p in points)
        Offset(
          offX + (p.longitude - w) * k * scale,
          offY + (n - p.latitude) * scale,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tile = SizedBox.fromSize(
      size: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        child: CustomPaint(
          painter: _TrailPainter(
            points: fit(path, size),
            line: GoYo.accent,
            fill: Color.alphaBlend(GoYo.verdigris.withValues(alpha: 0.16), GoYo.ground),
          ),
        ),
      ),
    );
    if (onTap == null) {
      return Semantics(image: true, label: 'Route map', child: tile);
    }
    return SoftPressable(
      semanticLabel: 'Route map',
      onTap: onTap,
      builder: (context, s) => tile,
    );
  }
}

class _TrailPainter extends CustomPainter {
  _TrailPainter({required this.points, required this.line, required this.fill});

  final List<Offset> points;
  final Color line;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = fill);
    if (points.length < 2) return;

    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    final stroke = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    const dash = 5.0, gap = 4.0;
    for (final PathMetric m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += dash + gap) {
        canvas.drawPath(m.extractPath(d, math.min(d + dash, m.length)), stroke);
      }
    }

    // The start: a ring, so it reads as "from here" and not as a second pin.
    final start = points.first;
    canvas.drawCircle(start, 3.5, Paint()..color = fill);
    canvas.drawCircle(
        start,
        3.5,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);

    // The spot: a pin whose tip is the end of the line.
    final end = points.last;
    const head = 6.0, lift = 9.0;
    final centre = end.translate(0, -lift);
    final pin = Path()
      ..moveTo(end.dx, end.dy)
      ..lineTo(centre.dx - head * 0.8, centre.dy + head * 0.6)
      ..arcToPoint(Offset(centre.dx + head * 0.8, centre.dy + head * 0.6),
          radius: const Radius.circular(head), largeArc: true)
      ..close();
    canvas.drawPath(pin, Paint()..color = line);
    canvas.drawCircle(centre, 2.4, Paint()..color = fill);
  }

  @override
  bool shouldRepaint(_TrailPainter old) =>
      old.line != line || old.fill != fill || !_same(old.points, points);

  static bool _same(List<Offset> a, List<Offset> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
