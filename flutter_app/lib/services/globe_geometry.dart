/// The Explore globe's maths, kept apart from every widget.
///
/// Four parts of the globe have to agree on where a place sits on the disc:
/// the shader that samples the Earth texture, the painter that draws the spot
/// dots over it, the tap handler that finds the dot under a finger, and the
/// controller that turns a drag into a new centre. If any one of them carries
/// its own copy of the rotation, the dots drift off their towns as the globe
/// turns. So the rotation lives here once, as plain functions of plain values,
/// and this file imports only dart:math, dart:typed_data and dart:ui: no
/// widgets, no config, nothing that needs a binding, so every case is a fast
/// unit test.
///
/// Conventions, shared with `shaders/globe.frag`:
/// - world(lat φ, lon λ) = (cos φ sin λ, sin φ, cos φ cos λ): y through the
///   North Pole, z through (0°, 0°), x through (0°, 90°E).
/// - view: x right, y up, z towards the viewer; the visible hemisphere is
///   view z > 0. Screen y runs down, so screen = disc + radius·(vx, −vy).
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// The smallest view z (the cosine of the angle from the centre) a place
/// needs before it is drawn.
///
/// Not 0: a dot on the very limb is squashed to a sliver, unreadable, and
/// during a spin it flickers in and out every frame as z crosses zero. 0.02
/// (about 88.9° from the centre) drops it a moment before it would vanish
/// anyway, which reads as the dot going round the edge.
const double kFarSideZ = 0.02;

const double _deg = math.pi / 180;

/// Where the globe looks and how big it is on screen.
class GlobeCamera {
  const GlobeCamera({
    required this.lat,
    required this.lon,
    required this.radius,
    required this.disc,
    this.roll = 0,
  });

  /// Degrees: the place at the disc centre.
  final double lat;

  /// Degrees, in [-180, 180).
  final double lon;

  /// Logical px.
  final double radius;

  /// The disc centre, in the globe widget's own coordinates.
  final Offset disc;

  /// Radians: north turned CLOCKWISE on screen by this much; 0 = north up.
  ///
  /// Clockwise because that is how a rotated flat map reads: the globe takes
  /// over from a map the user may have twisted, and has to start out twisted
  /// the same way before it settles north-up.
  final double roll;

  GlobeCamera copyWith({
    double? lat,
    double? lon,
    double? radius,
    Offset? disc,
    double? roll,
  }) => GlobeCamera(
    lat: lat ?? this.lat,
    lon: lon ?? this.lon,
    radius: radius ?? this.radius,
    disc: disc ?? this.disc,
    roll: roll ?? this.roll,
  );
}

/// Row-major 3×3, view → world: Ry(lon)·Rx(−lat)·Rz(roll).
///
/// Rz is the standard counter-clockwise matrix [[c,−s,0],[s,c,0],[0,0,1]];
/// Ry(b) = [[cos b,0,sin b],[0,1,0],[−sin b,0,cos b]];
/// Rx(a) = [[1,0,0],[0,cos a,−sin a],[0,sin a,cos a]].
///
/// Read by columns it says what the screen axes are on the Earth: the third
/// column is the centre place itself, and at roll 0 the first is local east
/// and the second local north, which is why north comes out up and east
/// right. Rolling turns the view, so the screen axes are east and north
/// turned counter-clockwise, and a place's view coordinates turn clockwise:
/// north goes clockwise on screen, as [GlobeCamera.roll] promises.
///
/// The matrix is orthonormal, so its transpose is world → view; the shader
/// gets it column-major (the painter copies it) and uses it as it stands.
Float64List viewToWorld(double latDeg, double lonDeg, double roll) {
  final sp = math.sin(latDeg * _deg), cp = math.cos(latDeg * _deg);
  final sl = math.sin(lonDeg * _deg), cl = math.cos(lonDeg * _deg);
  final s = math.sin(roll), c = math.cos(roll);
  // Ry(lon)·Rx(−lat), multiplied out: its columns are east, north and out.
  final ex = cl, ey = 0.0, ez = -sl;
  final nx = -sl * sp, ny = cp, nz = -cl * sp;
  final ox = sl * cp, oy = sp, oz = cl * cp;
  // ·Rz(roll): the first two columns turn by roll; the third stays.
  return Float64List.fromList([
    c * ex + s * nx, -s * ex + c * nx, ox, //
    c * ey + s * ny, -s * ey + c * ny, oy, //
    c * ez + s * nz, -s * ez + c * nz, oz, //
  ]);
}

// One-entry memo for [project] and [unproject]. The painter projects every
// spot against the same camera object each frame, so the six trig calls and
// the allocation are paid once per frame instead of once per spot. Keyed by
// identity: a camera is immutable, and a new one (a new frame, a drag) is a
// new object. The memo's list never leaves this file, so no caller can
// mutate it.
GlobeCamera? _memoCam;
Float64List _memoMatrix = Float64List(9);

Float64List _matrixFor(GlobeCamera cam) {
  if (!identical(cam, _memoCam)) {
    _memoMatrix = viewToWorld(cam.lat, cam.lon, cam.roll);
    _memoCam = cam;
  }
  return _memoMatrix;
}

/// Where a place lands on screen, or null when it is on the far side.
///
/// view = Mᵀ·world; null when view z < [kFarSideZ]. A NaN anywhere fails the
/// z gate (written so NaN refuses), and a non-finite result is refused too,
/// so a returned offset is always drawable and always safe to bucket.
Offset? project(GlobeCamera cam, double latDeg, double lonDeg) {
  final m = _matrixFor(cam);
  final cp = math.cos(latDeg * _deg);
  final wx = cp * math.sin(lonDeg * _deg);
  final wy = math.sin(latDeg * _deg);
  final wz = cp * math.cos(lonDeg * _deg);
  final vz = m[2] * wx + m[5] * wy + m[8] * wz;
  if (!(vz >= kFarSideZ)) return null;
  final vx = m[0] * wx + m[3] * wy + m[6] * wz;
  final vy = m[1] * wx + m[4] * wy + m[7] * wz;
  final x = cam.disc.dx + cam.radius * vx;
  final y = cam.disc.dy - cam.radius * vy;
  if (!x.isFinite || !y.isFinite) return null;
  return Offset(x, y);
}

/// The place under a screen point, or null when the point is off the disc.
///
/// A point between the limb and the [kFarSideZ] cut still answers: it is on
/// the globe, just too close to the edge for a dot.
({double lat, double lon})? unproject(GlobeCamera cam, Offset point) {
  if (!(cam.radius > 0)) return null;
  final px = (point.dx - cam.disc.dx) / cam.radius;
  final py = -(point.dy - cam.disc.dy) / cam.radius;
  final d2 = px * px + py * py;
  if (!(d2 <= 1)) return null;
  final pz = math.sqrt(1 - d2);
  final m = _matrixFor(cam);
  final wx = m[0] * px + m[1] * py + m[2] * pz;
  final wy = m[3] * px + m[4] * py + m[5] * pz;
  final wz = m[6] * px + m[7] * py + m[8] * pz;
  final lat = math.asin(math.max(-1.0, math.min(1.0, wy))) / _deg;
  final lon = wrapLon(math.atan2(wx, wz) / _deg);
  return (lat: lat, lon: lon);
}

/// Longitude into [-180, 180).
///
/// Dart's `%` is already non-negative for a positive divisor; the extra step
/// is for a tiny negative input, whose remainder rounds up to exactly 360 and
/// would come out as +180, outside the range.
double wrapLon(double lonDeg) {
  final w = (lonDeg + 180) % 360 - 180;
  return w >= 180 ? w - 360 : w;
}

/// Latitude held within ±[limit] (80 by default).
///
/// 80, not 90: at the pole "east" has no direction, so a drag there would
/// spin the globe on the spot; 80 still shows the Arctic towns. Written with
/// math.min/max, not num.clamp: clamp orders NaN above everything and would
/// hand back 80, a made-up value; min/max keep NaN visible to the isFinite
/// checks downstream.
double clampLat(double latDeg, {double limit = 80}) =>
    math.max(-limit, math.min(limit, latDeg));

/// The smallest cos φ the scale match will divide by.
///
/// Mercator's stretch is 1/cos φ, which goes infinite at the poles, and an
/// infinite radius poisons every lerp it touches. 0.05 is about 87.1°: beyond
/// both the map's own edge (85.05°) and the globe's latitude limit (80°), so
/// it only ever bites on bad input, and then it bites with a finite number.
const double _minCos = 0.05;

/// The globe radius, in logical px, that shows a place at the size a flat
/// map at [zoom] shows it, at [latDeg].
///
/// The map is 256·2^z px wide for 2π radians of longitude and stretched by
/// 1/cos φ, so one radian of ground near the centre is 256·2^z / (2π·cos φ)
/// px; a globe of radius R shows one radian at its centre as R px. Setting
/// them equal is what makes the hand-over seamless: the globe's first frame
/// draws the centre place exactly as big as the map's last frame did.
double radiusForZoom(double zoom, double latDeg) =>
    256 *
    math.pow(2, zoom) /
    (2 * math.pi * math.max(math.cos(latDeg * _deg), _minCos));

/// The map zoom whose scale at [latDeg] matches a globe of [radius]: the
/// inverse of [radiusForZoom], used when the globe hands back to the map.
double zoomForRadius(double radius, double latDeg) =>
    math.log(
      radius * 2 * math.pi * math.max(math.cos(latDeg * _deg), _minCos) / 256,
    ) /
    math.ln2;

/// The radius [t] of the way from [from] to [to], interpolated in log space;
/// [t] is clamped to 0..1 and the ends are returned exactly.
///
/// Log space because zoom is logarithmic: a map zoom step doubles the scale,
/// and a pinch multiplies it. A plain lerp from a city-scale 3,000 px down to
/// a 160 px globe spends the first half of the finger's travel on less than
/// one zoom step and crams the other four into the second half; log-linear
/// makes equal finger travel feel like equal zoom steps.
///
/// A NaN [t] answers [from]: the morph holds still rather than hand a NaN
/// radius to the painter. A radius of zero (a layout before the first size
/// arrives) has no logarithm, so that case falls back to a plain lerp.
double morphRadius(double t, double from, double to) {
  if (!(t > 0)) return from;
  if (!(t < 1)) return to;
  if (!(from > 0) || !(to > 0)) return from + (to - from) * t;
  return from * math.pow(to / from, t);
}

/// The camera after a one-finger drag of [delta] logical px.
///
/// The surface follows the finger: a drag right brings the places to the west
/// into the centre (lon −= dx/r), a drag down the places to the north
/// (lat += dy/r), each turned by its arc length in radians. Longitude turns
/// about the polar axis by dx/r, not dx/(r·cos φ): that keeps the finger
/// exactly on the surface only at the equator, but dividing by cos φ would
/// spin the globe almost six times as fast at 80°, and the poles would whip
/// round under the finger. It also assumes north up, which a shown globe
/// always is (roll is only non-zero during the hand-over, when there is no
/// drag).
///
/// A non-finite delta, or a camera with no radius to divide by, returns [cam]
/// itself: a NaN here would become the camera and blank the globe on every
/// later frame (the recurring "NaN passes every gate" bug).
GlobeCamera dragBy(GlobeCamera cam, Offset delta) {
  if (!delta.dx.isFinite || !delta.dy.isFinite) return cam;
  if (!(cam.radius > 0)) return cam;
  return cam.copyWith(
    lat: clampLat(cam.lat + delta.dy / cam.radius / _deg),
    lon: wrapLon(cam.lon - delta.dx / cam.radius / _deg),
  );
}
