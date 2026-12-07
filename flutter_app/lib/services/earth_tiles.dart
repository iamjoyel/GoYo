/// The Earth surface's imagery: OpenStreetMap's own tiles, the ones the map
/// shows, laid side by side into one picture the surface is painted with.
///
/// At the floor zoom the surface has to be the picture the map last showed,
/// so it takes the tiles the map takes there: the same zoom (flutter_map
/// rounds the zoom to pick its tiles), the same URL, the same User-Agent, the
/// same disk cache. Below the floor the surface shows more of the world than
/// one screen, so the window of tiles grows with it, and steps down a zoom
/// when it would grow past [kAtlasMaxTiles].
///
/// A tile that can't be had (offline, refused) is left the colour of
/// OpenStreetMap's sea, as the owner chose, rather than holding the picture
/// back. While a window loads, the picture already on screen stays, and
/// every new picture starts from it, so tiles on their way show what was
/// there before, never a blank.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'earth_projection.dart';
import 'globe_geometry.dart' show wrapLon;
import 'tile_cache.dart';

/// OpenStreetMap Carto's water colour: what the map shows for sea, and what
/// a tile that can't be had is painted.
const ui.Color kOsmSea = ui.Color(0xFFAAD3DF);

/// Explore's tile URL. The map's `TileLayer` reads it from here, so the
/// surface and the map can't drift apart.
const String kOsmTileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// The package name the map's `TileLayer` identifies itself with
/// (`userAgentPackageName`).
const String kMapUserAgentPackage = 'com.goyonders.goyo';

/// The User-Agent flutter_map sends for [kMapUserAgentPackage], which the
/// surface sends too: OpenStreetMap asks that an app identify itself, and one
/// app should do so one way.
const String kMapUserAgent = 'flutter_map ($kMapUserAgentPackage)';

/// The highest tile zoom the surface uses: the floor's, where the map takes
/// over (a test holds it to [kEarthBandTop]).
const int kAtlasMaxZoom = 4;

/// At and below this tile zoom the window is the whole world: 16 tiles at
/// zoom 2, a 1024 px square.
const int kAtlasWorldZoom = 2;

/// The most tiles one picture is made of: 100 tiles is a 2560 px square,
/// 26 MB. A phone at the floor needs about 50, an iPad turned 45° all 100.
const int kAtlasMaxTiles = 100;

const double _tile = 256;

/// The tile zoom for a map zoom: flutter_map's, the zoom rounded, held to
/// 0–[kAtlasMaxZoom]. Null for NaN or infinite zooms.
int? atlasZoom(double zoom) {
  if (!zoom.isFinite) return null;
  return zoom.round().clamp(0, kAtlasMaxZoom);
}

double _worldPx(int z) => _tile * (1 << z);

/// A place's pixel on the whole map at tile zoom [z]: the world is 256·2^z px
/// square, longitude −180 at the left. The longitude is taken within 180° of
/// [nearLon], so places either side of the antimeridian come out side by side
/// (x may run past the world's width or below 0).
ui.Offset worldPixel(
  double latDeg,
  double lonDeg,
  int z, {
  double nearLon = 0,
}) {
  final lon = nearLon + wrapLon(lonDeg - nearLon);
  final s = _worldPx(z);
  return ui.Offset(
    (lon / 360 + 0.5) * s,
    (0.5 - mercatorY(latDeg) / (2 * math.pi)) * s,
  );
}

/// A block of tiles at one zoom: [cols] × [rows] from column [x0], row [y0].
///
/// Columns run east from [x0] and may pass the antimeridian: column 2^z is
/// column 0 again. Rows stop at the map's top and bottom edges.
@immutable
class AtlasWindow {
  const AtlasWindow._(this.z, this.x0, this.y0, this.cols, this.rows);

  final int z;
  final int x0;
  final int y0;
  final int cols;
  final int rows;

  /// Tiles across the whole world at [z].
  int get tilesAcross => 1 << z;

  /// Whether every longitude is in: the picture then repeats east and west.
  bool get wholeWidth => cols >= tilesAcross;

  /// The picture's size in px.
  int get width => cols * _tile.toInt();
  int get height => rows * _tile.toInt();

  /// Every tile, west to east and north to south, columns not wrapped.
  Iterable<(int, int)> get tiles sync* {
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < cols; i++) {
        yield (x0 + i, y0 + j);
      }
    }
  }

  /// Whether a world pixel at [z] ([worldPixel]) is inside the window, in
  /// any of the world's east–west copies.
  bool containsPixel(ui.Offset p) {
    if (!(p.dy >= y0 * _tile && p.dy <= (y0 + rows) * _tile)) return false;
    if (!p.dx.isFinite) return false;
    if (wholeWidth) return true;
    final w = _worldPx(z);
    final mid = (x0 + cols / 2) * _tile;
    final x = p.dx - w * ((p.dx - mid) / w).roundToDouble();
    return x >= x0 * _tile && x <= (x0 + cols) * _tile;
  }

  @override
  bool operator ==(Object other) =>
      other is AtlasWindow &&
      other.z == z &&
      other.x0 == x0 &&
      other.y0 == y0 &&
      other.cols == cols &&
      other.rows == rows;

  @override
  int get hashCode => Object.hash(z, x0, y0, cols, rows);

  @override
  String toString() => 'AtlasWindow(z$z, $x0+$cols × $y0+$rows)';
}

/// The tiles at zoom [z] that cover [bounds] (world pixels at [z], as
/// [worldPixel] gives them) with one tile to spare all round, so a small
/// move needs no new picture. At [kAtlasWorldZoom] and below, and whenever
/// the columns would reach round the world, every column is in.
///
/// Null when that is more than [maxTiles] tiles, or for NaN bounds.
AtlasWindow? windowFor(int z, ui.Rect bounds, {int maxTiles = kAtlasMaxTiles}) {
  if (z < 0 || z > 24) return null;
  final n = 1 << z;
  if (z <= kAtlasWorldZoom) {
    return n * n <= maxTiles ? AtlasWindow._(z, 0, 0, n, n) : null;
  }
  if (!(bounds.left.isFinite &&
      bounds.top.isFinite &&
      bounds.right.isFinite &&
      bounds.bottom.isFinite)) {
    return null;
  }
  var c0 = (bounds.left / _tile).floor() - 1;
  var cols = (bounds.right / _tile).floor() + 1 - c0 + 1;
  if (cols >= n) {
    c0 = 0;
    cols = n;
  }
  final r0 = ((bounds.top / _tile).floor() - 1).clamp(0, n - 1);
  final r1 = ((bounds.bottom / _tile).floor() + 1).clamp(0, n - 1);
  final rows = r1 - r0 + 1;
  if (cols * rows > maxTiles) return null;
  return AtlasWindow._(z, c0 % n, r0, cols, rows);
}

/// Screen-edge points sampled per side to find the places on screen.
const int _edgeSamples = 8;

/// The window for what [cam] shows: at the camera's tile zoom ([atlasZoom])
/// when that fits in [maxTiles], else the next zoom down that does. Null for
/// a camera that can't be drawn.
///
/// The places on screen are bounded by the ones under the screen's edges,
/// sampled along each side; where an edge shows space, the surface's own
/// edge is on screen, so its horizon is sampled too. A pole on screen brings
/// in every longitude, down to the map's top or bottom edge.
AtlasWindow? cameraWindow(EarthCamera cam, {int maxTiles = kAtlasMaxTiles}) {
  final top = atlasZoom(cam.zoom);
  if (top == null || !cam.isFinite) return null;
  final b = _visibleBounds(cam);
  if (b == null) return null;
  for (var z = top; z >= 0; z--) {
    final s = _worldPx(z);
    final w = windowFor(
      z,
      ui.Rect.fromLTRB(b.left * s, b.top * s, b.right * s, b.bottom * s),
      maxTiles: maxTiles,
    );
    if (w != null) return w;
  }
  return null;
}

/// Whether [atlas] holds everything [cam] shows, at the tile zoom
/// [cameraWindow] would pick for it: the map's own tiles for every place on
/// screen, so the surface can stand in for the map without a seam.
bool atlasHolds(EarthAtlas atlas, EarthCamera cam) {
  final want = cameraWindow(cam);
  final w = atlas.window;
  if (want == null || want.z != w.z) return false;
  final b = _visibleBounds(cam);
  if (b == null) return false;
  final s = _worldPx(w.z);
  final top = math.max(0.0, b.top * s), bottom = math.min(s, b.bottom * s);
  if (top < w.y0 * _tile || bottom > (w.y0 + w.rows) * _tile) return false;
  if (w.wholeWidth) return true;
  final left = b.left * s, right = b.right * s;
  if (!(right - left <= w.cols * _tile)) return false;
  // Each end into the window's own copy of the world: both in, in order.
  final mid = (w.x0 + w.cols / 2) * _tile;
  double near(double x) => x - s * ((x - mid) / s).roundToDouble();
  final l = near(left), r = near(right);
  return l >= w.x0 * _tile && r <= (w.x0 + w.cols) * _tile && r >= l;
}

/// What [cam] shows, in fractions of the world: x from longitude (taken
/// within 180° of the centre's), y down from the map's top edge.
ui.Rect? _visibleBounds(EarthCamera cam) {
  final size = cam.size;
  var minU = double.infinity, maxU = double.negativeInfinity;
  var minV = double.infinity, maxV = double.negativeInfinity;
  void add(double lat, double lon) {
    final u = (cam.lon + wrapLon(lon - cam.lon)) / 360 + 0.5;
    final v = 0.5 - mercatorY(lat) / (2 * math.pi);
    if (!u.isFinite || !v.isFinite) return;
    minU = math.min(minU, u);
    maxU = math.max(maxU, u);
    minV = math.min(minV, v);
    maxV = math.max(maxV, v);
  }

  add(cam.lat, cam.lon);
  var space = false;
  for (var i = 0; i < _edgeSamples; i++) {
    final f = i / _edgeSamples;
    for (final p in [
      ui.Offset(size.width * f, 0),
      ui.Offset(size.width, size.height * f),
      ui.Offset(size.width * (1 - f), size.height),
      ui.Offset(0, size.height * (1 - f)),
    ]) {
      final place = placeAt(p, cam);
      if (place == null) {
        space = true;
      } else {
        add(place.lat, place.lon);
      }
    }
  }
  final screen = (ui.Offset.zero & size).inflate(1);
  if (space) {
    // The horizon, a degree inside 90°: whichever of it is on screen.
    final sinLat = math.sin(cam.lat * math.pi / 180);
    final cosLat = math.cos(cam.lat * math.pi / 180);
    const d = 89 * math.pi / 180;
    for (var k = 0; k < 36; k++) {
      final a = k * math.pi / 18;
      // The place d away from the centre in direction a (a = 0 north).
      final sLat = sinLat * math.cos(d) + cosLat * math.sin(d) * math.cos(a);
      final lat = math.asin(sLat.clamp(-1.0, 1.0));
      final dLon = math.atan2(
        math.sin(a) * math.sin(d) * cosLat,
        math.cos(d) - sinLat * sLat,
      );
      final latDeg = lat * 180 / math.pi;
      final lonDeg = cam.lon + dLon * 180 / math.pi;
      final at = earthScreen(latDeg, lonDeg, cam);
      if (at != null && screen.contains(at)) add(latDeg, lonDeg);
    }
  }
  for (final pole in const [90.0, -90.0]) {
    final at = earthScreen(pole, cam.lon, cam);
    if (at == null || !screen.contains(at)) continue;
    // Round a pole every longitude meets: the whole width, and the map's
    // edge row on that side.
    minU = math.min(minU, cam.lon / 360 + 0.5 - 0.5);
    maxU = math.max(maxU, cam.lon / 360 + 0.5 + 0.5);
    if (pole > 0) {
      minV = 0;
    } else {
      maxV = 1;
    }
  }
  if (!minU.isFinite || !maxU.isFinite) return null;
  return ui.Rect.fromLTRB(minU, minV.clamp(0, 1), maxU, maxV.clamp(0, 1));
}

/// Where tiles come from. [tile] gives the 256 px tile at zoom [z], column
/// [x] (0 ≤ x < 2^z) and row [y], or throws when it can't be had.
abstract interface class EarthTileSource {
  Future<ui.Image> tile(int z, int x, int y);
}

/// OpenStreetMap through Explore's disk cache: what the map itself shows,
/// fetched the way the map fetches it.
class OsmTileSource implements EarthTileSource {
  const OsmTileSource();

  @override
  Future<ui.Image> tile(int z, int x, int y) async {
    final url = kOsmTileUrl
        .replaceFirst('{z}', '$z')
        .replaceFirst('{x}', '$x')
        .replaceFirst('{y}', '$y');
    final bytes = await TileCache.instance.tileBytes(url, z, x, y, const {
      'User-Agent': kMapUserAgent,
    });
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }
}

/// One finished picture: [window]'s tiles, side by side, [image] being
/// [AtlasWindow.width] × [AtlasWindow.height] px.
class EarthAtlas {
  EarthAtlas._(this.window, this.image, this.complete, this._loaded);

  final AtlasWindow window;
  final ui.Image image;

  /// Whether every tile was tried: each one is either the real tile or, when
  /// it could not be had, sea (or what the picture before showed there).
  final bool complete;

  /// The tiles drawn from their own imagery, as (z, x, y), x wrapped.
  final Set<_Key> _loaded;
}

typedef _Key = (int, int, int);

/// A finished picture made outside [EarthTiles], for painter tests.
@visibleForTesting
EarthAtlas debugEarthAtlas(AtlasWindow window, ui.Image image) =>
    EarthAtlas._(window, image, true, const {});

/// Puts [atlas] on screen in [tiles] as if its tiles had all landed, for
/// painter tests; the picture it replaces is let go.
@visibleForTesting
void debugSetEarthAtlas(EarthTiles tiles, EarthAtlas atlas) {
  final old = tiles._atlas;
  tiles
    .._wanted = atlas.window
    .._atlas = atlas;
  old?.image.dispose();
  tiles._changed();
}

/// Keeps the picture for the window Explore's surface wants: loads its tiles
/// a few at a time, tries a failed one again, and puts the picture together
/// as they land.
///
/// The picture on screen ([atlas]) stays until a new one is put together; a
/// new one is put together once every tile has been tried, or, while tiles
/// are still on their way, at most every [composeInterval] as they land.
class EarthTiles extends ChangeNotifier {
  EarthTiles({
    EarthTileSource? source,
    this.concurrency = 4,
    this.retries = 2,
    this.retryDelay = const Duration(seconds: 2),
    this.composeInterval = const Duration(milliseconds: 150),
    this.failureMemory = const Duration(seconds: 30),
  }) : _source = source ?? const OsmTileSource();

  final EarthTileSource _source;

  /// Loads at once. OpenStreetMap asks apps to keep this small.
  final int concurrency;

  /// Further tries for a tile that fails, [retryDelay] apart.
  final int retries;
  final Duration retryDelay;

  /// How long tiles may land before the picture is put together with the
  /// ones that have, and how often after that.
  final Duration composeInterval;

  /// How long a tile given up on stays given up on: a window wanted after
  /// that tries it again.
  final Duration failureMemory;

  EarthAtlas? _atlas;
  AtlasWindow? _wanted;
  Set<_Key> _wantedKeys = const {};
  ui.Offset? _focus;

  final _landed = <_Key, ui.Image>{};
  final _failed = <_Key, DateTime>{};
  final _attempts = <_Key, int>{};
  final _loading = <_Key>{};
  final _waiting = <_Key>{};
  final _queue = <_Key>[];
  final _retryTimers = <Timer>{};
  Timer? _composeTimer;
  bool _disposed = false;

  /// The picture to paint with, or null before the first one.
  EarthAtlas? get atlas => _atlas;

  /// The window last asked for.
  AtlasWindow? get wanted => _wanted;

  /// Whether the picture on screen is [window]'s, every tile tried.
  bool readyFor(AtlasWindow window) {
    final a = _atlas;
    return a != null && a.complete && a.window == window;
  }

  /// Asks for [window]'s picture. [focus], a world pixel at the window's
  /// zoom, is loaded first and outward from there (the screen's centre).
  void want(AtlasWindow window, {ui.Offset? focus}) {
    if (_disposed || window == _wanted) return;
    _wanted = window;
    _focus = focus;
    final n = window.tilesAcross;
    _wantedKeys = {for (final (x, y) in window.tiles) (window.z, x % n, y)};
    _landed.removeWhere((k, image) {
      if (_wantedKeys.contains(k)) return false;
      image.dispose();
      return true;
    });
    final now = DateTime.now();
    _failed.removeWhere((k, at) => now.difference(at) > failureMemory);
    _attempts.removeWhere((k, _) => !_wantedKeys.contains(k));
    _queue
      ..clear()
      ..addAll(
        _wantedKeys.where(
          (k) => !_settled(k) && !_loading.contains(k) && !_waiting.contains(k),
        ),
      );
    _order();
    _pump();
    _check();
  }

  /// Lets go of every picture and tile: the surface is off screen. Loads
  /// still on their way are thrown away as they land.
  void release() {
    _wanted = null;
    _wantedKeys = const {};
    _queue.clear();
    _waiting.clear();
    _attempts.clear();
    for (final t in _retryTimers) {
      t.cancel();
    }
    _retryTimers.clear();
    _composeTimer?.cancel();
    _composeTimer = null;
    for (final image in _landed.values) {
      image.dispose();
    }
    _landed.clear();
    final had = _atlas;
    _atlas = null;
    had?.image.dispose();
    if (had != null && !_disposed) notifyListeners();
  }

  @override
  void dispose() {
    release();
    _disposed = true;
    super.dispose();
  }

  void _changed() => notifyListeners();

  /// Puts the picture together now from the tiles that have landed, with the
  /// old picture and the sea under the rest, rather than wait for more: for
  /// a caller that can't wait. Tiles still on their way are drawn in as they
  /// land.
  void composeNow() {
    final w = _wanted;
    if (w == null || _disposed) return;
    _composeTimer?.cancel();
    _composeTimer = null;
    _compose(w, complete: _wantedKeys.every(_settled));
  }

  bool _settled(_Key k) {
    if (_landed.containsKey(k) || _failed.containsKey(k)) return true;
    final a = _atlas;
    return a != null && a.window.z == k.$1 && a._loaded.contains(k);
  }

  /// Nearest the focus first, columns measured round the world.
  void _order() {
    final w = _wanted;
    if (w == null || _queue.length < 2) return;
    final n = w.tilesAcross;
    final f =
        _focus ??
        ui.Offset((w.x0 + w.cols / 2) * _tile, (w.y0 + w.rows / 2) * _tile);
    double dist(_Key k) {
      var dx = ((k.$2 + 0.5) - f.dx / _tile) % n;
      if (dx > n / 2) dx = n - dx;
      final dy = (k.$3 + 0.5) - f.dy / _tile;
      return dx * dx + dy * dy;
    }

    _queue.sort((a, b) => dist(a).compareTo(dist(b)));
  }

  void _pump() {
    while (_loading.length < concurrency && _queue.isNotEmpty) {
      final k = _queue.removeAt(0);
      if (_settled(k) || _loading.contains(k)) continue;
      _loading.add(k);
      _source
          .tile(k.$1, k.$2, k.$3)
          .then((image) => _landedOk(k, image), onError: (_) => _landedBad(k));
    }
  }

  void _landedOk(_Key k, ui.Image image) {
    _loading.remove(k);
    if (_disposed || !_wantedKeys.contains(k) || _settled(k)) {
      image.dispose();
    } else {
      _landed[k] = image;
      _attempts.remove(k);
    }
    _pump();
    _check();
  }

  void _landedBad(_Key k) {
    _loading.remove(k);
    if (!_disposed && _wantedKeys.contains(k) && !_settled(k)) {
      final tries = (_attempts[k] ?? 0) + 1;
      _attempts[k] = tries;
      if (tries > retries) {
        _failed[k] = DateTime.now();
      } else {
        _waiting.add(k);
        late final Timer timer;
        timer = Timer(retryDelay, () {
          _retryTimers.remove(timer);
          _waiting.remove(k);
          if (_disposed || !_wantedKeys.contains(k) || _settled(k)) return;
          _queue.insert(0, k);
          _pump();
        });
        _retryTimers.add(timer);
      }
    }
    _pump();
    _check();
  }

  /// Puts the picture together once every tile is tried, or schedules a
  /// partial one while tiles still land.
  void _check() {
    final w = _wanted;
    if (w == null || _disposed) return;
    if (_wantedKeys.every(_settled)) {
      _composeTimer?.cancel();
      _composeTimer = null;
      if (_landed.isNotEmpty || !readyFor(w)) _compose(w, complete: true);
      return;
    }
    if (_landed.isEmpty) {
      // Nothing new to draw. But once every tile has had its first try, a
      // picture now, sea where they failed, beats none: offline, the globe
      // would otherwise wait out every retry before it could show at all.
      if (_atlas?.window != w &&
          _wantedKeys.every((k) => _settled(k) || _attempts.containsKey(k))) {
        _compose(w, complete: false);
      }
      return;
    }
    _composeTimer ??= Timer(composeInterval, () {
      _composeTimer = null;
      final now = _wanted;
      if (now == null || _disposed || _landed.isEmpty) return;
      _compose(now, complete: false);
      _check();
    });
  }

  void _compose(AtlasWindow w, {required bool complete}) {
    final n = w.tilesAcross;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final whole = ui.Rect.fromLTWH(
      0,
      0,
      w.width.toDouble(),
      w.height.toDouble(),
    );
    canvas.clipRect(whole);
    canvas.drawRect(whole, ui.Paint()..color = kOsmSea);
    final old = _atlas;
    if (old != null) _drawOld(canvas, old, w);
    final loaded = <_Key>{
      if (old != null && old.window.z == w.z)
        ...old._loaded.where(_wantedKeys.contains),
    };
    final paint = ui.Paint();
    for (final (x, y) in w.tiles) {
      final k = (w.z, x % n, y);
      final image = _landed[k];
      if (image == null) continue;
      canvas.drawImage(
        image,
        ui.Offset((x - w.x0) * _tile, (y - w.y0) * _tile),
        paint,
      );
      loaded.add(k);
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w.width, w.height);
    picture.dispose();
    for (final tile in _landed.values) {
      tile.dispose();
    }
    _landed.clear();
    _atlas = EarthAtlas._(w, image, complete, loaded);
    old?.image.dispose();
    notifyListeners();
  }

  /// The picture before, scaled to [w]'s zoom and laid where it belongs, in
  /// whichever of the world's east–west copies overlap.
  void _drawOld(ui.Canvas canvas, EarthAtlas old, AtlasWindow w) {
    final ow = old.window;
    final s = math.pow(2, w.z - ow.z).toDouble();
    final worldW = _worldPx(w.z);
    final left = ow.x0 * _tile * s - w.x0 * _tile;
    final top = ow.y0 * _tile * s - w.y0 * _tile;
    final src = ui.Rect.fromLTWH(
      0,
      0,
      old.image.width.toDouble(),
      old.image.height.toDouble(),
    );
    final paint = ui.Paint()..filterQuality = ui.FilterQuality.low;
    for (var k = -1; k <= 1; k++) {
      final dst = ui.Rect.fromLTWH(
        left + k * worldW,
        top,
        ow.width * s,
        ow.height * s,
      );
      if (dst.overlaps(ui.Rect.fromLTWH(0, 0, w.width + 0.0, w.height + 0.0))) {
        canvas.drawImageRect(old.image, src, dst, paint);
      }
    }
  }
}
