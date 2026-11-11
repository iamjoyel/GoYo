import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../app_theme.dart';
import 'soft.dart';

/// The route's real shape, small: no tiles and no network, so the card
/// paints the moment the trailheads arrive. A trailhead with no route gets
/// the straight line from it to the spot.
class TrailThumbnail extends StatelessWidget {
  const TrailThumbnail({super.key, required this.path, this.onTap});

  /// From the trailhead to the spot. Two points or more.
  final List<LatLng> path;
  final VoidCallback? onTap;

  static const Size size = Size(96, 80);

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
