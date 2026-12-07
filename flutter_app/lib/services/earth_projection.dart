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
/// Like `globe_geometry.dart`, whose rotation it reuses, this file imports
/// only dart:math, dart:typed_data and dart:ui: every case is a fast unit
/// test, and the painter, the pins, the hit test and the gestures all read the
/// same positions from it.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'globe_geometry.dart'
    show kFarSideZ, radiusForZoom, viewToWorld, wrapLon;

const double _deg = math.pi / 180;

/// flutter_map's `SphericalMercator.maxLatitude`: the map's edge, where the
/// square world of Web Mercator ends. A test holds the two equal.
const double kMercatorMaxLat = 85.0511287798;

/// The zoom where the surface is the flat map exactly: Explore's minZoom,
/// `GlobeConfig.floorZoom` (a test holds them equal). Above it flutter_map
/// draws; at and below it the Earth surface does.
const double kEarthBandTop = 4.0;

/// The zoom by which the surface has curled all the way into the globe.
///
/// One zoom step: a pinch that halves the spread carries the map from flat to
/// round, the same travel a zoom step takes on the map.
const double kEarthBandBottom = 3.0;

/// How far the surface has curled at [zoom]: 0 flat at [kEarthBandTop], 1
/// round at [kEarthBandBottom], smoothstep between.
///
/// Smoothstep, not linear, so the curl starts and ends at rest: no kink in
/// the motion where the flat map hands over, nor where the globe settles. NaN
/// answers 0, the flat map that is already on screen.
double morphT(double zoom) {
  final x = (kEarthBandTop - zoom) / (kEarthBandTop - kEarthBandBottom);
  if (!(x > 0)) return 0;
  if (!(x < 1)) return 1;
  return x * x * (3 - 2 * x);
}

double _smooth(double x) {
  if (!(x > 0)) return 0;
  if (!(x < 1)) return 1;
  return x * x * (3 - 2 * x);
}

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

  /// The globe's radius in px: the map's scale at the centre latitude
  /// (`radiusForZoom`), so the centre shows the same size either way.
  ///
  /// It grows as the centre turns towards a pole, as the map's scale does.
  /// The whole-Earth globe keeps its size while it turns because its camera
  /// moves the zoom down as the latitude rises, not because the radius
  /// ignores latitude: a radius that left the 1/cos φ out anywhere in the band
  /// would make the picture outrun the fingers in a pinch.
  late final double radius = radiusForZoom(zoom, lat);

  /// View → world at a bearing of 0; the bearing is turned on screen after.
  late final Float64List _toWorld = viewToWorld(lat, lon, 0);

  /// How far the surface has curled: [morphT] of the zoom.
  late final double t = morphT(zoom);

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

/// A place's view coordinates on the unit sphere: x right, y up, z towards
/// the viewer, at a bearing of 0. Mᵀ·world, as `globe_geometry.project`.
({double x, double y, double z}) _view(
  EarthCamera cam,
  double latDeg,
  double lonDeg,
) {
  final m = cam._toWorld;
  final cp = math.cos(latDeg * _deg);
  final wx = cp * math.sin(lonDeg * _deg);
  final wy = math.sin(latDeg * _deg);
  final wz = cp * math.cos(lonDeg * _deg);
  return (
    x: m[0] * wx + m[3] * wy + m[6] * wz,
    y: m[1] * wx + m[4] * wy + m[7] * wz,
    z: m[2] * wx + m[5] * wy + m[8] * wz,
  );
}

/// Where the whole globe draws a place: orthographic, at [EarthCamera.radius]
/// round the viewport centre, turned by the bearing.
///
/// Null on the far side, past the same limb cut ([kFarSideZ]) as the globe
/// it replaces, and for NaN or infinite input (the z gate is written so NaN
/// fails it).
Offset? orthoScreen(double latDeg, double lonDeg, EarthCamera cam) {
  if (!latDeg.isFinite || !lonDeg.isFinite || !cam.isFinite) return null;
  final v = _view(cam, latDeg, lonDeg);
  if (!(v.z >= kFarSideZ)) return null;
  return _place(cam, cam.radius * v.x, -cam.radius * v.y);
}

/// Within this of a pole the surface is the globe's alone once the curl is
/// under way, and the globe's share fades out over the next [_poleRamp].
const double _poleCore = 8 * _deg;
const double _poleRamp = 40 * _deg;

/// Towards the meridian behind the centre the globe's share rises from
/// [_seamFrom] of longitude away to all of it [_seamRamp] further on.
const double _seamFrom = 100 * _deg;
const double _seamRamp = 70 * _deg;

/// sin(90° − core − ramp): below this |sin φ| the pole weight is 0, so most
/// points skip its asin.
final double _poleSinFloor = math.sin(math.pi / 2 - _poleCore - _poleRamp);

/// The curl at one point of the surface: how far that point has gone from
/// its flat position to its globe position. [sinLat] is the sine of its
/// latitude and [dLon] its longitude from the centre in radians, wrapped
/// into ±π.
///
/// It is the camera's t, except near the poles and behind the pole. The flat
/// map has no pole: Web Mercator stretches each pole into its top or bottom
/// edge, and its longitude wraps, so the meridian behind the centre sits at
/// both the left and the right edge of the world at once. Any share of the
/// flat position there would tear the surface open along that meridian, and
/// stretch the pole into a lid. So near a pole, and towards that meridian,
/// the surface takes the globe's position, through two smooth ramps that
/// follow the parallels and meridians (ramps by distance from the centre put
/// kinks across every meridian).
///
/// The weight comes in over the first fifth of the curl, so the flat map at
/// t = 0 is untouched, as the swap at the floor needs. Where it still makes
/// the surface tuck under itself, near the limb, the painter draws the outer
/// rings first, so the nearer surface covers the tuck, as a depth buffer
/// would.
double curlAt(EarthCamera cam, double sinLat, double dLon) {
  final t = cam.t;
  if (!(t < 1)) return t;
  if (!(t > 0)) return 0;
  var w = _smooth((dLon.abs() - _seamFrom) / _seamRamp);
  final absSin = sinLat.abs();
  if (w < 1 && absSin > _poleSinFloor) {
    final toPole = math.pi / 2 - math.asin(math.min(1.0, absSin));
    w = math.max(w, 1 - _smooth((toPole - _poleCore) / _poleRamp));
  }
  return t + (1 - t) * w * math.min(1.0, t / 0.2);
}

/// Where the Earth surface draws a place at the camera's zoom: its curl
/// ([curlAt]) of the way from its flat-map position to its globe position.
///
/// The flat part takes the longitude difference the short way round, as the
/// surface's mesh does, so a place across the antimeridian lands next to its
/// neighbours, not a world away.
///
/// Null when the place is not on the drawn surface: the far side of the
/// globe, cut at [kFarSideZ] as the curl completes (a place on the limb is a
/// sliver), and anything over the horizon (90°) while it curls. Also null
/// for NaN or infinite input.
Offset? earthScreen(double latDeg, double lonDeg, EarthCamera cam) {
  if (!latDeg.isFinite || !lonDeg.isFinite || !cam.isFinite) return null;
  final v = _view(cam, latDeg, lonDeg);
  final dLon = wrapLon(lonDeg - cam.lon) * _deg;
  final te = curlAt(cam, math.sin(latDeg * _deg), dLon);
  if (!(v.z >= kFarSideZ * te)) return null;
  final mx = dLon * cam.perRad;
  final my = -(mercatorY(latDeg) - cam._merc0) * cam.perRad;
  final ox = cam.radius * v.x, oy = -cam.radius * v.y;
  return _place(cam, mx + (ox - mx) * te, my + (oy - my) * te);
}
