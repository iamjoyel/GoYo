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
