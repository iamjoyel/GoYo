import 'package:flutter/material.dart';

/// The Google "G" brand mark, drawn from its published vector outlines.
///
/// Rendering it as a path keeps it crisp at any size and avoids both an image
/// asset and an SVG dependency. Google's brand guidelines require the mark to
/// be reproduced exactly, so do not recolour or restyle it.
class GoogleMark extends StatelessWidget {
  final double size;

  const GoogleMark({super.key, this.size = 20});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: const CustomPaint(painter: _GoogleMarkPainter()),
      );
}

// The official Google "G", transcribed from the 48x48 brand artwork so it is
// pixel-accurate at any size — no image asset and no `flutter_svg` dependency.
// The four paths are the exact bezier outlines Google publishes; the centre is
// left unpainted so the white button shows through the ring.
class _GoogleMarkPainter extends CustomPainter {
  const _GoogleMarkPainter();

  static const Color _blue = Color(0xFF4285F4);
  static const Color _red = Color(0xFFEA4335);
  static const Color _yellow = Color(0xFFFBBC05);
  static const Color _green = Color(0xFF34A853);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    // The artwork is authored on a 48x48 grid; scale it to whatever we're given.
    canvas.scale(size.width / 48.0, size.height / 48.0);

    void fill(Color color, void Function(Path p) build) {
      final path = Path();
      build(path);
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
    }

    // Blue — the right-hand arc plus the horizontal bar into the centre.
    fill(_blue, (p) {
      p.moveTo(46.98, 24.55);
      p.cubicTo(46.98, 22.98, 46.83, 21.46, 46.6, 20.0);
      p.lineTo(24.0, 20.0);
      p.lineTo(24.0, 29.02);
      p.lineTo(36.94, 29.02);
      p.cubicTo(36.36, 31.98, 34.68, 34.5, 32.16, 36.2);
      p.lineTo(39.89, 42.2);
      p.cubicTo(44.4, 38.02, 46.98, 31.84, 46.98, 24.55);
      p.close();
    });

    // Green — the bottom arc.
    fill(_green, (p) {
      p.moveTo(24.0, 48.0);
      p.cubicTo(30.48, 48.0, 35.93, 45.87, 39.89, 42.19);
      p.lineTo(32.16, 36.19);
      p.cubicTo(30.01, 37.64, 27.24, 38.49, 24.0, 38.49);
      p.cubicTo(17.74, 38.49, 12.43, 34.27, 10.53, 28.58);
      p.lineTo(2.55, 34.77);
      p.cubicTo(6.51, 42.62, 14.62, 48.0, 24.0, 48.0);
      p.close();
    });

    // Yellow — the left arc.
    fill(_yellow, (p) {
      p.moveTo(10.53, 28.59);
      p.cubicTo(10.05, 27.14, 9.77, 25.6, 9.77, 24.0);
      // 's' in the source path: first control point mirrors the previous one.
      p.cubicTo(9.77, 22.4, 10.04, 20.86, 10.53, 19.41);
      p.lineTo(2.55, 13.22);
      p.cubicTo(0.92, 16.46, 0.0, 20.12, 0.0, 24.0);
      p.cubicTo(0.0, 27.88, 0.92, 31.54, 2.56, 34.78);
      p.lineTo(10.53, 28.59);
      p.close();
    });

    // Red — the top arc.
    fill(_red, (p) {
      p.moveTo(24.0, 9.5);
      p.cubicTo(27.54, 9.5, 30.71, 10.72, 33.21, 13.1);
      p.lineTo(40.06, 6.25);
      p.cubicTo(35.9, 2.38, 30.47, 0.0, 24.0, 0.0);
      p.cubicTo(14.62, 0.0, 6.51, 5.38, 2.56, 13.22);
      p.lineTo(10.54, 19.41);
      p.cubicTo(12.43, 13.72, 17.74, 9.5, 24.0, 9.5);
      p.close();
    });

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
