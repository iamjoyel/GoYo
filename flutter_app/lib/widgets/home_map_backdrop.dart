import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// The soft map that the top of Home sits on: a coastline, lakes and
/// islands, parkland, a street network, a main road and a "you are here"
/// dot, faded into the page so the logo, greeting and search on top of it
/// stay readable.
///
/// Drawn, not loaded. It is decoration: the same for everyone, no tiles to
/// download and no location asked for. The real map is one tap away on
/// Explore, so this never pretends to show where the traveller actually is.
class HomeMapBackdrop extends StatelessWidget {
  const HomeMapBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    Theme.of(context); // repaint on a theme flip
    return ExcludeSemantics(
      child: CustomPaint(
        painter: _MapPainter(dark: GoYo.dark, ground: GoYo.ground),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter({required this.dark, required this.ground});

  final bool dark;
  final Color ground;

  // Map art, not interface colour: an OpenStreetMap-like light map, and a
  // deep blue-green night map for the dark theme.
  Color get _water => dark ? const Color(0xFF0F2536) : const Color(0xFFBFDDF1);
  Color get _land => dark ? const Color(0xFF16302B) : const Color(0xFFDDEEDB);
  Color get _park => dark ? const Color(0xFF1B3B31) : const Color(0xFFBFE2BC);
  Color get _road => dark ? const Color(0xFF6E6438) : const Color(0xFFF1D98A);
  Color get _street =>
      dark ? Colors.white.withValues(alpha: 0.08) : Colors.white.withValues(alpha: 0.9);
  static const _dot = Color(0xFF2F80ED);

  /// A closed, softly irregular outline round [c]: the shape of a lake, an
  /// island or a wood rather than an ellipse. [seed] makes each one differ.
  static Path _blob(Offset c, double rx, double ry, double seed) {
    const n = 32;
    final pts = <Offset>[
      for (var i = 0; i < n; i++)
        () {
          final a = i / n * 2 * math.pi;
          final k = 1 +
              0.16 * math.sin(a * 3 + seed) +
              0.07 * math.sin(a * 7 + seed * 2.3) +
              0.03 * math.sin(a * 13 + seed * 0.7);
          return Offset(c.dx + math.cos(a) * rx * k, c.dy + math.sin(a) * ry * k);
        }(),
    ];
    Offset mid(Offset a, Offset b) => Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    final path = Path()..moveTo(mid(pts.last, pts.first).dx, mid(pts.last, pts.first).dy);
    for (var i = 0; i < n; i++) {
      final m = mid(pts[i], pts[(i + 1) % n]);
      path.quadraticBezierTo(pts[i].dx, pts[i].dy, m.dx, m.dy);
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    Offset p(double x, double y) => Offset(x * w, y * h);

    canvas.drawRect(Offset.zero & size, Paint()..color = _water);

    // The mainland: an irregular coastline running down the middle, land to
    // the right of it.
    const steps = 60;
    final land = Path()..moveTo(w, 0);
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final x = w *
          (0.42 +
              0.10 * math.sin(t * 3.2 + 0.4) +
              0.045 * math.sin(t * 11.0 + 1.3) +
              0.018 * math.sin(t * 27.0 + 2.1));
      land.lineTo(x, t * h);
    }
    land
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(land, Paint()..color = _land);

    // Parkland and woods on the land.
    final park = Paint()..color = _park;
    for (final (c, rx, ry, seed) in [
      (p(0.62, 0.20), 0.07, 0.12, 1.0),
      (p(0.94, 0.50), 0.09, 0.16, 2.2),
      (p(0.58, 0.72), 0.06, 0.10, 3.4),
      (p(0.86, 0.90), 0.08, 0.10, 4.1),
      (p(0.99, 0.12), 0.06, 0.10, 5.3),
    ]) {
      canvas.drawPath(_blob(c, rx * w, ry * h, seed), park);
    }

    // Lakes inland, islands offshore.
    final water = Paint()..color = _water;
    for (final (c, rx, ry, seed) in [
      (p(0.80, 0.24), 0.075, 0.17, 0.6),
      (p(0.70, 0.64), 0.035, 0.07, 1.9),
      (p(0.93, 0.74), 0.03, 0.05, 2.8),
    ]) {
      canvas.drawPath(_blob(c, rx * w, ry * h, seed), water);
    }
    final landPaint = Paint()..color = _land;
    for (final (c, rx, ry, seed) in [
      (p(0.16, 0.62), 0.07, 0.09, 0.9),
      (p(0.27, 0.84), 0.03, 0.04, 2.5),
      (p(0.07, 0.24), 0.025, 0.05, 3.7),
    ]) {
      canvas.drawPath(_blob(c, rx * w, ry * h, seed), landPaint);
    }

    // A network of minor streets across the land.
    final street = Paint()
      ..color = _street
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round;
    for (final (a, b, c) in [
      (p(0.52, 0.08), p(0.66, 0.12), p(0.74, 0.02)),
      (p(0.56, 0.46), p(0.70, 0.40), p(0.86, 0.46)),
      (p(0.60, 0.58), p(0.78, 0.54), p(1.0, 0.60)),
      (p(0.66, 0.86), p(0.76, 0.78), p(0.84, 1.0)),
      (p(0.88, 0.02), p(0.94, 0.22), p(1.0, 0.34)),
      (p(0.72, 0.36), p(0.74, 0.50), p(0.70, 0.62)),
      (p(0.54, 0.90), p(0.64, 0.96), p(0.74, 0.92)),
      (p(0.90, 0.40), p(0.92, 0.60), p(0.98, 0.80)),
    ]) {
      canvas.drawPath(
          Path()
            ..moveTo(a.dx, a.dy)
            ..quadraticBezierTo(b.dx, b.dy, c.dx, c.dy),
          street);
    }

    // The main road winding through.
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.60, 0)
        ..cubicTo(w * 0.54, h * 0.20, w * 0.68, h * 0.36, w * 0.64, h * 0.56)
        ..cubicTo(w * 0.61, h * 0.72, w * 0.84, h * 0.80, w * 0.92, h),
      Paint()
        ..color = _road
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );

    // "You are here": a soft halo, a white ring and the dot — below and to
    // the left of the bell, clear of it.
    final here = p(0.70, 0.40);
    canvas.drawCircle(here, 54, Paint()..color = _dot.withValues(alpha: 0.10));
    canvas.drawCircle(here, 30, Paint()..color = _dot.withValues(alpha: 0.16));
    canvas.drawCircle(here, 10.5, Paint()..color = Colors.white);
    canvas.drawCircle(here, 7.5, Paint()..color = _dot);

    // Fade into the page: strongly on the left, where the logo and greeting
    // sit, and at the bottom, where the search bar meets the page.
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            ground.withValues(alpha: 0.92),
            ground.withValues(alpha: 0.66),
            ground.withValues(alpha: 0.18),
          ],
          stops: const [0.0, 0.5, 0.86],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [ground.withValues(alpha: 0), ground],
          stops: const [0.6, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_MapPainter old) => old.dark != dark || old.ground != ground;
}
