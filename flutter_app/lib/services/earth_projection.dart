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
    Offset? anchor,
  }) : centre = anchor ?? size.center(Offset.zero);

  /// Degrees: the place at the viewport centre.
  final double lat;

  /// Degrees.
  final double lon;

  /// flutter_map's zoom: the world is 256·2^zoom px wide.
  final double zoom;

  /// Degrees, flutter_map's `rotation`: north turned clockwise on screen.
  final double bearing;

  /// The viewport, unrotated.
  final Size size;

  /// Where the centre place lands: the viewport's middle unless an anchor is
  /// given. It must be the middle wherever the flat map could be on screen
  /// (zoom 3 and up), since flutter_map always centres there; the whole-Earth
  /// globe may sit elsewhere, in the band the search bar and the list leave.
  final Offset centre;

  /// Whether every number here can be drawn with. A NaN zoom, or one so big
  /// that 2^zoom overflows, would poison every position it touches.
  late final bool isFinite =
      lat.isFinite &&
      lon.isFinite &&
      bearing.isFinite &&
      centre.isFinite &&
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

  late final double _sinLat = math.sin(lat * _deg);
  late final double _cosLat = math.cos(lat * _deg);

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

/// The surface's offset from the centre, at a bearing of 0, for a place at
/// [lat] (radians) and [dLon] radians of longitude from the centre: the
/// forward map without its far-side cut, for the solver.
(double, double) _offset(EarthCamera cam, double lat, double dLon) {
  final sp = math.sin(lat), cp = math.cos(lat);
  final sl = math.sin(dLon), cl = math.cos(dLon);
  final te = curlAt(cam, sp, dLon);
  final mx = dLon * cam.perRad;
  final my = -(mercatorY(lat / _deg) - cam._merc0) * cam.perRad;
  final ox = cam.radius * cp * sl;
  final oy = -cam.radius * (cam._cosLat * sp - cam._sinLat * cp * cl);
  return (mx + (ox - mx) * te, my + (oy - my) * te);
}

/// Most steps the solver takes. From the flat or the round answer it lands
/// in two to four, now and then up to seven; a point it can't settle in this
/// many is a fold or the edge of the surface, and gets no answer rather than
/// a guess.
const int _maxSteps = 8;

/// The place under [point] on the Earth surface, or null where there is only
/// space (past the flat map's top or bottom edge, off the globe, beyond the
/// horizon while it curls) or for NaN or infinite input.
///
/// Flat (t = 0) and round (t = 1) have closed forms: flutter_map's inverse
/// and the globe's. In between there is none, so Newton's method solves the
/// two equations "the surface puts this place at this point", starting from
/// both closed forms and keeping the answer nearest the centre: where the
/// surface tucks under itself near the limb, that is the layer on top. A
/// pinch's focal point and a drag go through this, so the place under the
/// fingers stays under them while the surface curls.
({double lat, double lon})? placeAt(Offset point, EarthCamera cam) {
  if (!point.dx.isFinite || !point.dy.isFinite || !cam.isFinite) return null;
  // Into the frame at a bearing of 0: turn back by the bearing.
  final rx = point.dx - cam.centre.dx, ry = point.dy - cam.centre.dy;
  final x = rx * cam._cosB + ry * cam._sinB;
  final y = -rx * cam._sinB + ry * cam._cosB;
  final flat = _flatAt(cam, x, y);
  final t = cam.t;
  if (!(t > 0)) return flat == null ? null : _degrees(flat.$1, flat.$2, cam);
  final round = _roundAt(cam, x, y);
  if (!(t < 1)) {
    return round == null ? null : _degrees(round.$1, round.$2, cam);
  }
  (double, double)? best;
  var bestZ = -2.0;
  for (final start in [flat, round]) {
    if (start == null) continue;
    final found = _solve(cam, x, y, start.$1, start.$2);
    if (found == null) continue;
    // View z is cos of the distance from the centre: larger is nearer.
    final z = cam._sinLat * math.sin(found.$1) +
        cam._cosLat * math.cos(found.$1) * math.cos(found.$2);
    if (!(z >= 0)) continue; // beyond the horizon: not drawn
    if (z > bestZ) {
      best = found;
      bestZ = z;
    }
  }
  return best == null ? null : _degrees(best.$1, best.$2, cam);
}

({double lat, double lon}) _degrees(double lat, double dLon, EarthCamera cam) =>
    (lat: lat / _deg, lon: wrapLon(cam.lon + dLon / _deg));

/// The flat map's inverse, as flutter_map's: (lat, dLon) in radians, or null
/// past the map's top or bottom edge.
(double, double)? _flatAt(EarthCamera cam, double x, double y) {
  final merc = cam._merc0 - y / cam.perRad;
  if (!(merc.abs() <= _mercMax)) return null;
  final lat = math.atan(_sinh(merc));
  final dLon = x / cam.perRad;
  return (lat, dLon - 2 * math.pi * ((dLon + math.pi) / (2 * math.pi)).floor());
}

/// The globe's inverse: (lat, dLon) in radians, or null off the disc.
(double, double)? _roundAt(EarthCamera cam, double x, double y) {
  final px = x / cam.radius, py = -y / cam.radius;
  final d2 = px * px + py * py;
  if (!(d2 <= 1)) return null;
  final pz = math.sqrt(1 - d2);
  // View → world about the centre's own meridian (dLon measured from it).
  final sp = cam._cosLat * py + cam._sinLat * pz;
  final lat = math.asin(math.max(-1.0, math.min(1.0, sp)));
  final dLon = math.atan2(px, cam._cosLat * pz - cam._sinLat * py);
  return (lat, dLon);
}

/// Newton's method on the forward map from (lat, dLon), with a numeric
/// Jacobian and the step halved while it makes things worse.
(double, double)? _solve(
  EarthCamera cam,
  double x,
  double y,
  double lat,
  double dLon,
) {
  const h = 1e-7;
  const limit = math.pi / 2 - 1e-9;
  var (fx, fy) = _offset(cam, lat, dLon);
  fx -= x;
  fy -= y;
  var err = fx * fx + fy * fy;
  for (var step = 0; step < _maxSteps; step++) {
    if (err < 1e-14) return (lat, dLon);
    final (ax, ay) = _offset(cam, lat + h, dLon);
    final (bx, by) = _offset(cam, lat - h, dLon);
    final (cx, cy) = _offset(cam, lat, dLon + h);
    final (dx, dy) = _offset(cam, lat, dLon - h);
    final j11 = (ax - bx) / (2 * h), j21 = (ay - by) / (2 * h);
    final j12 = (cx - dx) / (2 * h), j22 = (cy - dy) / (2 * h);
    final det = j11 * j22 - j12 * j21;
    if (!(det.abs() > 1e-12)) return null;
    var sLat = -(j22 * fx - j12 * fy) / det;
    var sLon = -(-j21 * fx + j11 * fy) / det;
    var accepted = false;
    for (var halve = 0; halve < 5; halve++) {
      final nLat = math.max(-limit, math.min(limit, lat + sLat));
      final nLon = dLon + sLon;
      var (gx, gy) = _offset(cam, nLat, nLon);
      gx -= x;
      gy -= y;
      final nErr = gx * gx + gy * gy;
      if (nErr < err) {
        lat = nLat;
        dLon = nLon;
        fx = gx;
        fy = gy;
        err = nErr;
        accepted = true;
        break;
      }
      sLat /= 2;
      sLon /= 2;
    }
    if (!accepted) return null;
  }
  return err < 1e-14 ? (lat, dLon) : null;
}

final double _mercMax = mercatorY(kMercatorMaxLat);

double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;

/// Whether space shows anywhere along the line [y] px down the viewport:
/// some point on it, sampled across the width, has no place under it. The
/// status bar's icons turn light once it does, over the dark backdrop.
bool showsSpaceAlong(EarthCamera cam, double y, {int samples = 9}) {
  if (!cam.isFinite || !y.isFinite) return false;
  final w = cam.size.width;
  for (var i = 0; i < samples; i++) {
    final x = samples == 1 ? w / 2 : w * i / (samples - 1);
    if (placeAt(Offset(x, y), cam) == null) return true;
  }
  return false;
}

/// The latitude edge of Explore's `CameraConstraint.contain`
/// (explore_page.dart): the map is kept inside ±85.05° and ±180°.
const double kFloorBoundLat = 85.05;

/// How far north or south, and east or west, the centre of the map at the
/// floor zoom can sit before Explore's `contain` constraint moves it, for a
/// viewport of [size] turned by [bearing] degrees. Null when the viewport is
/// too big for the world at that zoom (the constraint then refuses every
/// move) or for NaN or infinite input.
///
/// The constraint keeps the whole viewport, turned (flutter_map measures the
/// box round the turned viewport), inside the world. So the centre stays half
/// that box's height below the top edge and half its width inside the
/// antimeridian. A globe turned towards the Arctic, or across the
/// antimeridian, eases its centre into this range before the map takes over,
/// or the map would snap it on the first frame.
({double lat, double lon})? floorCentreLimits(Size size, {double bearing = 0}) {
  if (!size.width.isFinite || !size.height.isFinite || !bearing.isFinite) {
    return null;
  }
  final c = math.cos(bearing * _deg).abs(), s = math.sin(bearing * _deg).abs();
  final w = size.width * c + size.height * s;
  final h = size.height * c + size.width * s;
  final perRad = 256 * math.pow(2, kEarthBandTop) / (2 * math.pi);
  // A millionth of a pixel inside, so rounding can't put the centre a hair
  // past the edge, where the constraint would nudge it.
  const inset = 1e-6;
  final mercLimit = mercatorY(kFloorBoundLat) - (h / 2 + inset) / perRad;
  final lonLimit = math.pi - (w / 2 + inset) / perRad;
  if (!(mercLimit >= 0) || !(lonLimit >= 0)) return null;
  return (lat: math.atan(_sinh(mercLimit)) / _deg, lon: lonLimit / _deg);
}

/// The centre nearest ([latDeg], [lonDeg]) that Explore's map accepts at the
/// floor zoom: see [floorCentreLimits]. A centre already in range comes back
/// unchanged, to the bit.
({double lat, double lon})? centreAtFloor(
  double latDeg,
  double lonDeg,
  Size size, {
  double bearing = 0,
}) {
  if (!latDeg.isFinite || !lonDeg.isFinite) return null;
  final limits = floorCentreLimits(size, bearing: bearing);
  if (limits == null) return null;
  final lon = lonDeg >= -180 && lonDeg < 180 ? lonDeg : wrapLon(lonDeg);
  return (
    lat: math.max(-limits.lat, math.min(limits.lat, latDeg)),
    lon: math.max(-limits.lon, math.min(limits.lon, lon)),
  );
}
