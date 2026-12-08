/// Explore's Earth below the floor zoom: OpenStreetMap's tiles on a mesh that
/// is the flat map at zoom 4 and curls into the globe by zoom 3.
///
/// The mesh is rings of constant distance round the place at the centre, and
/// spokes out from it; each vertex is a place, drawn where [earthScreen]
/// puts it, with that place's pixel of the tile picture ([EarthTiles]). At
/// t = 0 both the screen position and the picture position are Web Mercator,
/// so every triangle maps the picture onto the screen exactly as the map's
/// own tiles are laid: the swap at the floor shows nothing. As t grows the
/// positions curl towards the globe and the picture rides along.
///
/// The outer rings are drawn first and the centre last, so where the surface
/// tucks under itself near the limb the nearer layer ends on top, as a depth
/// buffer would leave it.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app_theme.dart';
import '../services/earth_projection.dart';
import '../services/earth_tiles.dart';

/// "Deep dark": the brand's abyss taken most of the way to black, so the
/// globe's ocean still reads against it.
final Color kEarthBackdrop = Color.lerp(GoYo.abyss, Colors.black, 0.55)!;

const double _deg = math.pi / 180;

/// sin of the map's top edge: past it the picture's edge row is stretched.
final double _sinMax = math.sin(kMercatorMaxLat * _deg);

/// One frame's mesh: [vertexCount] vertices, drawn with [indices].
class EarthMesh {
  EarthMesh._(
    this.camera,
    this.reach,
    this.positions,
    this.texCoords,
    this.colors,
  );

  /// Directions round the centre: 128 keeps the globe's outline round to
  /// well under a pixel at the largest globe a tablet shows.
  static const int spokes = 128;

  /// Distances out from the centre.
  static const int rings = 48;

  static const int vertexCount = 1 + rings * (spokes + 1);

  /// Outer rings first, the centre's fan last. The seam spoke is duplicated
  /// (spoke 0 and spoke [spokes] are the same direction), so the picture's
  /// longitude can run on unbroken round each ring.
  ///
  /// Spoke 0 points at the nearer pole. A ring that goes round the pole
  /// gains a whole turn of longitude on the way round; with the seam on the
  /// spoke through the pole, that turn falls between the two copies of the
  /// seam vertex, where the repeating picture can't show it.
  static final Uint16List indices = _buildIndices();

  final EarthCamera camera;

  /// How far out the rings go, in radians of arc from the centre.
  final double reach;

  /// Screen px, x then y, per vertex.
  final Float32List positions;

  /// Pixels of the tile picture, per vertex.
  final Float32List texCoords;

  /// The globe's shading as vertex colours, modulating the picture; null on
  /// the flat map, which is the picture unshaded.
  final Int32List? colors;

  /// The place vertex [v] stands for.
  ({double lat, double lon}) placeOf(int v) {
    if (v == 0) return (lat: camera.lat, lon: camera.lon);
    final i = (v - 1) ~/ (spokes + 1) + 1, j = (v - 1) % (spokes + 1);
    final rho = reach * i / rings;
    final a = 2 * math.pi * j / spokes + (camera.lat < 0 ? math.pi : 0);
    final sp0 = math.sin(camera.lat * _deg), cp0 = math.cos(camera.lat * _deg);
    final s = (sp0 * math.cos(rho) + cp0 * math.sin(rho) * math.cos(a)).clamp(
      -1.0,
      1.0,
    );
    final dLon = math.atan2(
      math.sin(a) * math.sin(rho) * cp0,
      math.cos(rho) - sp0 * s,
    );
    final lon = camera.lon + dLon / _deg;
    return (lat: math.asin(s) / _deg, lon: (lon + 180) % 360 - 180);
  }

  static Uint16List _buildIndices() {
    final out = <int>[];
    for (var i = rings - 1; i >= 1; i--) {
      final a = 1 + (i - 1) * (spokes + 1), b = 1 + i * (spokes + 1);
      for (var j = 0; j < spokes; j++) {
        out
          ..add(a + j)
          ..add(b + j)
          ..add(b + j + 1)
          ..add(a + j)
          ..add(b + j + 1)
          ..add(a + j + 1);
      }
    }
    for (var j = 0; j < spokes; j++) {
      out
        ..add(0)
        ..add(1 + j)
        ..add(2 + j);
    }
    return Uint16List.fromList(out);
  }
}

final List<double> _sinA = List.generate(
  EarthMesh.spokes + 1,
  (j) =>
      j == EarthMesh.spokes ? 0 : math.sin(2 * math.pi * j / EarthMesh.spokes),
);
final List<double> _cosA = List.generate(
  EarthMesh.spokes + 1,
  (j) =>
      j == EarthMesh.spokes ? 1 : math.cos(2 * math.pi * j / EarthMesh.spokes),
);

/// Points sampled per screen side to find how far out the mesh must reach.
const int _reachSamples = 4;

/// Headroom on the reach: the rings are polygons, a little inside the
/// circles they stand for.
const double _reachPad = 1.06;

/// How far out from the centre the mesh must reach, in radians of arc, to
/// cover every place on screen; at most 90°, the horizon.
///
/// On the whole globe that is the screen's corners on the sphere, or the
/// horizon when the disc fits on screen. Before then it is the farthest
/// place under the screen's edges ([placeAt]), and the horizon once any of
/// them is space.
double meshReach(EarthCamera cam) {
  if (!cam.isFinite) return 0;
  // The corner farthest from the centre, which need not be mid-screen.
  final c = cam.centre, s = cam.size;
  final halfDiag = [
    Offset.zero,
    s.topRight(Offset.zero),
    s.bottomLeft(Offset.zero),
    s.bottomRight(Offset.zero),
  ].map((p) => (p - c).distance).reduce(math.max);
  if (!(cam.t < 1)) {
    if (halfDiag >= cam.radius) return math.pi / 2;
    return math.min(math.pi / 2, math.asin(halfDiag / cam.radius) * _reachPad);
  }
  final sp0 = math.sin(cam.lat * _deg), cp0 = math.cos(cam.lat * _deg);
  final w = cam.size.width, h = cam.size.height;
  var far = 0.0;
  for (var k = 0; k < _reachSamples; k++) {
    final f = k / _reachSamples;
    for (final p in [
      Offset(w * f, 0),
      Offset(w, h * f),
      Offset(w * (1 - f), h),
      Offset(0, h * (1 - f)),
    ]) {
      final place = placeAt(p, cam);
      if (place == null) return math.pi / 2;
      final phi = place.lat * _deg;
      final cosD =
          sp0 * math.sin(phi) +
          cp0 * math.cos(phi) * math.cos((place.lon - cam.lon) * _deg);
      far = math.max(far, math.acos(cosD.clamp(-1.0, 1.0)));
    }
  }
  return math.min(math.pi / 2, far * _reachPad);
}

/// The mesh for [cam], with texture coordinates in [window]'s picture. Null
/// for a camera that can't be drawn. [positions], [texCoords] and [colors]
/// are reused when given (the painter's, per frame; `Vertices` copies them).
EarthMesh? buildEarthMesh(
  EarthCamera cam,
  AtlasWindow window, {
  Float32List? positions,
  Float32List? texCoords,
  Int32List? colors,
}) {
  if (!cam.isFinite) return null;
  const n = EarthMesh.vertexCount;
  final pos = positions ?? Float32List(n * 2);
  final tex = texCoords ?? Float32List(n * 2);
  final t = cam.t;
  final shade = t > 0 ? (colors ?? Int32List(n)) : null;
  final reach = meshReach(cam);

  final sp0 = math.sin(cam.lat * _deg), cp0 = math.cos(cam.lat * _deg);
  final my0 = mercatorY(cam.lat);
  final perRad = cam.perRad, radius = cam.radius;
  final cb = math.cos(cam.bearing * _deg), sb = math.sin(cam.bearing * _deg);
  final cx = cam.centre.dx, cy = cam.centre.dy;

  // The picture: world px at its zoom, less its window's corner. A window
  // short of the whole width takes the world copy nearest its middle.
  final worldW = 256.0 * window.tilesAcross;
  final texPerRad = worldW / (2 * math.pi);
  final lon0 = cam.lon * _deg;
  final xc = (lon0 + math.pi) * texPerRad;
  var uShift = -window.x0 * 256.0;
  if (!window.wholeWidth) {
    final mid = (window.x0 + window.cols / 2) * 256.0;
    uShift += worldW * ((mid - xc) / worldW).roundToDouble();
  }
  final vShift = -window.y0 * 256.0;

  // The light, fixed to the screen: up and to the left.
  const lx = -0.35, ly = -0.45, lz = 0.82;
  final ln = math.sqrt(lx * lx + ly * ly + lz * lz);

  void put(
    int v,
    double sinR,
    double cosR,
    double sinA,
    double cosA,
    double s,
    double dLon,
    double texLon,
  ) {
    final te = curlAt(cam, s, dLon);
    final sc = s < -_sinMax ? -_sinMax : (s > _sinMax ? _sinMax : s);
    final merc = 0.5 * math.log((1 + sc) / (1 - sc));
    final mx = dLon * perRad, my = -(merc - my0) * perRad;
    final ox = radius * sinR * sinA, oy = -radius * sinR * cosA;
    final x = mx + (ox - mx) * te, y = my + (oy - my) * te;
    pos[v * 2] = cx + x * cb - y * sb;
    pos[v * 2 + 1] = cy + x * sb + y * cb;
    tex[v * 2] = (lon0 + texLon + math.pi) * texPerRad + uShift;
    tex[v * 2 + 1] = (math.pi - merc) * texPerRad + vShift;
    if (shade != null) {
      // The globe's normal on screen: the place's direction, turned.
      final nx = sinR * sinA, ny = -sinR * cosA;
      final sx = nx * cb - ny * sb, sy = nx * sb + ny * cb;
      final dot = (sx * lx + sy * ly + cosR * lz) / ln;
      final diffuse = 0.62 + 0.38 * (dot > 0 ? dot : 0);
      final limb = 1 - 0.45 * (1 - cosR) * (1 - cosR);
      final g = ((1 + (diffuse * limb - 1) * t) * 255).round().clamp(0, 255);
      shade[v] = 0xFF000000 | (g << 16) | (g << 8) | g;
    }
  }

  put(0, 0, 1, 0, 1, sp0, 0, 0);
  // Spoke 0 points at the nearer pole (see [EarthMesh.indices]).
  final flip = cam.lat < 0 ? -1.0 : 1.0;
  const away = EarthMesh.spokes ~/ 2;
  final ringS = _ringS, ringRaw = _ringRaw, ringTex = _ringTex;
  var inside = 0.0;
  for (var i = 1; i <= EarthMesh.rings; i++) {
    final rho = reach * i / EarthMesh.rings;
    final sinR = math.sin(rho), cosR = math.cos(rho);
    var prevRaw = 0.0, texLon = 0.0;
    for (var j = 0; j <= EarthMesh.spokes; j++) {
      var s = sp0 * cosR + cp0 * sinR * flip * _cosA[j];
      s = s < -1 ? -1 : (s > 1 ? 1 : s);
      var raw = math.atan2(flip * _sinA[j] * sinR * cp0, cosR - sp0 * s);
      // [earthScreen]'s convention: −π included, π not.
      if (raw >= math.pi) raw -= 2 * math.pi;
      if (j == 0) {
        texLon = raw;
      } else {
        var d = raw - prevRaw;
        if (d > math.pi) d -= 2 * math.pi;
        if (d < -math.pi) d += 2 * math.pi;
        texLon += d;
      }
      prevRaw = raw;
      ringS[j] = s;
      ringRaw[j] = raw;
      ringTex[j] = texLon;
    }
    // The picture's longitude carries on from the ring inside, matched on
    // the spoke facing away from the pole, which no ring crosses the pole
    // on. Matched anywhere else, a ring that has just gone round the pole
    // would sit a whole world from the ring inside for half its length.
    final shift =
        2 * math.pi * ((inside - ringTex[away]) / (2 * math.pi)).round();
    inside = ringTex[away] + shift;
    for (var j = 0; j <= EarthMesh.spokes; j++) {
      put(
        1 + (i - 1) * (EarthMesh.spokes + 1) + j,
        sinR,
        cosR,
        flip * _sinA[j],
        flip * _cosA[j],
        ringS[j],
        ringRaw[j],
        ringTex[j] + shift,
      );
    }
  }
  return EarthMesh._(cam, reach, pos, tex, shade);
}

final Float64List _ringS = Float64List(EarthMesh.spokes + 1);
final Float64List _ringRaw = Float64List(EarthMesh.spokes + 1);
final Float64List _ringTex = Float64List(EarthMesh.spokes + 1);

final Float64List _identity = Float64List.fromList([
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
]);

final Float32List _scratchPos = Float32List(EarthMesh.vertexCount * 2);
final Float32List _scratchTex = Float32List(EarthMesh.vertexCount * 2);
final Int32List _scratchColors = Int32List(EarthMesh.vertexCount);
final Int32List _scratchSea = Int32List(EarthMesh.vertexCount);

/// The sea per vertex, into [out]: [kOsmSea] times the globe's grey
/// [shade], or the sea itself on the flat map, where there is no shade.
Int32List seaShade(Int32List? shade, Int32List out) {
  final sea = kOsmSea.toARGB32();
  final r = (sea >> 16) & 0xFF, g = (sea >> 8) & 0xFF, b = sea & 0xFF;
  for (var v = 0; v < out.length; v++) {
    final k = shade == null ? 255 : shade[v] & 0xFF;
    out[v] = 0xFF000000 |
        ((r * k + 127) ~/ 255) << 16 |
        ((g * k + 127) ~/ 255) << 8 |
        (b * k + 127) ~/ 255;
  }
  return out;
}

/// Paints the Earth for [cam] with [atlas]'s picture: the deep-dark
/// backdrop, the rim glow as the globe forms, the mesh, and the outline.
/// Paints nothing, and answers false, without a picture or for a camera that
/// can't be drawn.
bool paintEarth(Canvas canvas, EarthCamera cam, EarthAtlas? atlas) {
  if (atlas == null || !cam.isFinite) return false;
  final mesh = buildEarthMesh(
    cam,
    atlas.window,
    positions: _scratchPos,
    texCoords: _scratchTex,
    colors: _scratchColors,
  );
  if (mesh == null) return false;
  final t = cam.t;
  final centre = cam.centre;
  canvas.drawRect(Offset.zero & cam.size, Paint()..color = kEarthBackdrop);
  // Each shader made here is let go once drawn: the recording keeps what it
  // needs, and one left to the garbage collector holds its picture's texture
  // (17 MB at the floor) until it is collected, long after the picture went.
  if (t > 0) {
    final glow = ui.Gradient.radial(
      centre,
      cam.radius * 1.25,
      [
        GoYo.verdigris.withValues(alpha: 0.55 * t),
        GoYo.verdigris.withValues(alpha: 0),
      ],
      const [0.8, 1.0],
    );
    canvas.drawCircle(centre, cam.radius * 1.25, Paint()..shader = glow);
    glow.dispose();
  }
  final vertices = ui.Vertices.raw(
    ui.VertexMode.triangles,
    mesh.positions,
    textureCoordinates: mesh.texCoords,
    colors: mesh.colors,
    indices: EarthMesh.indices,
  );
  // Past the picture's window (a camera gone on ahead of its tiles, as − at
  // the floor goes round the whole Earth at once) the sea shows, as it does
  // for a tile that can't come. Clamped, the window's edge was smeared over
  // the rest of the globe. An axis the window spans in full keeps its edge:
  // past 85° the map has no tiles, and the poles take their edge rows.
  // The sea's colour rides in its vertices, shaded as the picture is: where
  // the vertices carry colours the paint's colour is left out, on the phone
  // as in tests, so a sea-coloured paint came out the shading's white.
  final w = atlas.window;
  final fullHeight = w.rows >= w.tilesAcross;
  if (!w.wholeWidth || !fullHeight) {
    final sea = ui.Vertices.raw(
      ui.VertexMode.triangles,
      mesh.positions,
      colors: seaShade(mesh.colors, _scratchSea),
      indices: EarthMesh.indices,
    );
    canvas.drawVertices(
      sea,
      BlendMode.modulate,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    sea.dispose();
  }
  final picture = ImageShader(
    atlas.image,
    w.wholeWidth ? TileMode.repeated : TileMode.decal,
    fullHeight ? TileMode.clamp : TileMode.decal,
    _identity,
    filterQuality: FilterQuality.low,
  );
  canvas.drawVertices(vertices, BlendMode.modulate, Paint()..shader = picture);
  picture.dispose();
  vertices.dispose();
  // The triangles' edges are not anti-aliased where there is no MSAA: a
  // soft line over the globe's outline hides the steps.
  final edge = _smooth((t - 0.85) / 0.15);
  if (edge > 0 && mesh.reach >= math.pi / 2) {
    canvas.drawCircle(
      centre,
      cam.radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = GoYo.verdigris.withValues(alpha: 0.35 * edge),
    );
  }
  return true;
}

double _smooth(double x) {
  if (!(x > 0)) return 0;
  if (!(x < 1)) return 1;
  return x * x * (3 - 2 * x);
}

/// The Earth surface as a widget: [camera] asked for at paint time, with the
/// size the surface was laid out at, and repainted when [repaint] or the tile
/// picture changes.
///
/// A paint that throws draws nothing and reports through [onFailed] once,
/// after the frame, so Explore can hand back to the map.
class EarthSurface extends StatefulWidget {
  const EarthSurface({
    super.key,
    required this.tiles,
    required this.camera,
    this.repaint,
    this.onFailed,
  });

  final EarthTiles tiles;
  final EarthCamera Function(Size size) camera;
  final Listenable? repaint;
  final void Function(String detail)? onFailed;

  /// Thrown from inside the paint when set, so a test can reach the
  /// fallback a real paint failure takes. Checked in an assert, so a
  /// release build never looks at it.
  @visibleForTesting
  static Object? debugPaintFailure;

  @override
  State<EarthSurface> createState() => _EarthSurfaceState();
}

class _EarthSurfaceState extends State<EarthSurface> {
  bool _failed = false;

  void _paintFailed(String detail) {
    if (_failed) return;
    _failed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFailed?.call(detail);
    });
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _EarthPainter(
          tiles: widget.tiles,
          camera: widget.camera,
          repaint: widget.repaint,
          onFailed: _paintFailed,
        ),
      ),
    );
  }
}

class _EarthPainter extends CustomPainter {
  _EarthPainter({
    required this.tiles,
    required this.camera,
    required Listenable? repaint,
    required this.onFailed,
  }) : super(
         repaint: repaint == null ? tiles : Listenable.merge([repaint, tiles]),
       );

  final EarthTiles tiles;
  final EarthCamera Function(Size size) camera;
  final void Function(String detail) onFailed;

  @override
  void paint(Canvas canvas, Size size) {
    try {
      final cam = camera(size);
      assert(() {
        final failure = EarthSurface.debugPaintFailure;
        if (failure != null && tiles.atlas != null) throw failure;
        return true;
      }());
      paintEarth(canvas, cam, tiles.atlas);
    } catch (e) {
      final line = e.toString().split('\n').first;
      onFailed('paint: ${line.length > 200 ? line.substring(0, 200) : line}');
    }
  }

  // A new painter comes only with a rebuild; camera moves arrive through
  // [repaint].
  @override
  bool shouldRepaint(_EarthPainter old) => true;
}
