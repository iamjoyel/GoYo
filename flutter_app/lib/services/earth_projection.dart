/// Explore's one Earth: where a place lands on screen, from the flat map to
/// the globe and every frame between.
///
/// Above zoom 4 flutter_map draws the map. Below it, the Earth surface draws
/// instead, and it has to start out as exactly the picture the map last
/// showed, or the swap at the floor shows as a jump. So every place has two
/// screen positions here:
/// - M, the flat Mercator one: flutter_map's own projection, to the
///   hundredth of a pixel;
/// - O, the orthographic globe one, at the radius that shows the centre at
///   the map's scale.
///
/// The surface sits a fraction t of the way from M to O, and t follows the
/// zoom. Both maps put the centre in the same place at the same scale and the
/// same bearing, so the middle of the screen stays put while the edges curl
/// away.
///
/// Like `globe_geometry.dart`, this file imports only dart:math and dart:ui:
/// every case is a fast unit test, and the painter, the pins, the hit test and
/// the gestures all read the same positions from it.
library;

import 'dart:math' as math;
import 'dart:ui';

const double _deg = math.pi / 180;

/// flutter_map's `SphericalMercator.maxLatitude`: the map's edge, where the
/// square world of Web Mercator ends. A test holds the two equal.
const double kMercatorMaxLat = 85.0511287798;

/// Where the Earth is looked at from, in flutter_map's terms.
class EarthCamera {
  EarthCamera({
    required this.lat,
    required this.lon,
    required this.zoom,
    this.bearing = 0,
    required this.size,
  });

  /// Degrees: the place at the viewport centre.
  final double lat;

  /// Degrees.
  final double lon;

  /// flutter_map's zoom: the world is 256·2^zoom px wide.
  final double zoom;

  /// Degrees, flutter_map's `rotation`: north turned clockwise on screen.
  final double bearing;

  /// The viewport, unrotated; the centre place lands at its middle.
  final Size size;

  Offset get centre => size.center(Offset.zero);

  /// Whether every number here can be drawn with. A NaN zoom, or one so big
  /// that 2^zoom overflows, would poison every position it touches.
  late final bool isFinite =
      lat.isFinite &&
      lon.isFinite &&
      bearing.isFinite &&
      perRad.isFinite &&
      perRad > 0 &&
      size.width.isFinite &&
      size.height.isFinite;

  /// Screen px per radian of longitude on the flat map: 256·2^zoom / 2π.
  late final double perRad = 256 * math.pow(2, zoom) / (2 * math.pi);

  late final double _cosB = math.cos(bearing * _deg);
  late final double _sinB = math.sin(bearing * _deg);
  late final double _merc0 = mercatorY(lat);
}

/// Web Mercator's y for [latDeg], in radians of the unit sphere: atanh(sin φ),
/// with φ held inside ±[kMercatorMaxLat] as flutter_map holds it.
double mercatorY(double latDeg) {
  final l = math.max(-kMercatorMaxLat, math.min(kMercatorMaxLat, latDeg));
  final s = math.sin(l * _deg);
  return 0.5 * math.log((1 + s) / (1 - s));
}

/// Turns an offset from the centre by the camera's bearing and puts it on
/// screen. flutter_map turns with `Matrix4.rotateZ`, which in y-down screen
/// space turns clockwise, so north goes clockwise as the bearing grows.
Offset? _place(EarthCamera cam, double x, double y) {
  final sx = cam.centre.dx + x * cam._cosB - y * cam._sinB;
  final sy = cam.centre.dy + x * cam._sinB + y * cam._cosB;
  if (!sx.isFinite || !sy.isFinite) return null;
  return Offset(sx, sy);
}

/// Where flutter_map draws a place: `MapCamera.latLngToScreenOffset`.
///
/// The longitude difference is not wrapped, as flutter_map's isn't: the
/// Explore map never shows across the antimeridian (its `contain` constraint
/// stops it short), so the one world copy is the right one.
///
/// Null for a NaN or infinite place or camera, where flutter_map would throw.
Offset? mercatorScreen(double latDeg, double lonDeg, EarthCamera cam) {
  if (!latDeg.isFinite || !lonDeg.isFinite || !cam.isFinite) return null;
  final x = (lonDeg - cam.lon) * _deg * cam.perRad;
  final y = -(mercatorY(latDeg) - cam._merc0) * cam.perRad;
  return _place(cam, x, y);
}
