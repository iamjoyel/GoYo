import 'dart:math' as math;

import 'package:flutter/material.dart';

/// WCAG 2.1 relative-luminance contrast, shared by every test that checks a
/// colour pair.
///
/// It lives here because it was about to exist twice: once in
/// `palette_contrast_test`, which checks the tokens against each other, and
/// once in `slide_to_complete_test`, which checks what one widget actually
/// paints. Two copies of the same arithmetic is how one of them quietly stops
/// matching the other.
double _channel(double v) =>
    v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

double luminance(Color c) =>
    0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

/// The ratio between two colours, 1:1 (identical) to 21:1 (black on white).
///
/// Both colours must be opaque — an alpha value here would be measured as if
/// it were solid, which is not what the eye sees. Composite first with
/// [over] if one of them is translucent.
double contrast(Color a, Color b) {
  final la = luminance(a), lb = luminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// [top] composited over the opaque [bottom], so a translucent foreground can
/// be measured as the eye actually receives it.
Color over(Color top, Color bottom) => Color.from(
      alpha: 1.0,
      red: top.r * top.a + bottom.r * (1 - top.a),
      green: top.g * top.a + bottom.g * (1 - top.a),
      blue: top.b * top.a + bottom.b * (1 - top.a),
    );
