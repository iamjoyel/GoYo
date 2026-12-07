import 'dart:async';

import 'package:flutter/foundation.dart';

import '../widgets/earth_pins.dart';
import '../widgets/globe_config.dart';
import 'earth_projection.dart';
import 'earth_tiles.dart';
import 'telemetry_service.dart';

enum GlobeAssetState { idle, loading, ready, failed }

/// What the Earth surface below the map's floor draws with: the tile
/// picture (earth_tiles.dart) and the pictures of the pins. Warmed as the map
/// nears its floor, let go once it is well above it, and given up on for good
/// the first time drawing with them fails.
///
/// The picture is the map's own OpenStreetMap tiles, through the map's disk
/// cache: at the floor the surface asks for exactly the tiles the map is
/// showing, so they are on disk already. Tiles that can't be had are drawn
/// as sea, so no connection is never a failure here (recurring bug 2): the
/// globe shows what it has, and fills in as tiles land.
///
/// A failure is a fault in the drawing itself (a paint that threw). It is
/// sticky for this object's life, a session, since Explore is never
/// disposed: the map simply stays the map, as it was before the globe.
class GlobeAssets extends ChangeNotifier {
  GlobeAssets({
    EarthTileSource? source,
    EarthTiles? tiles,
    void Function(String detail)? onFailure,
    Duration timeout = GlobeConfig.loadTimeout,
  }) : _source = source ?? const OsmTileSource(),
       _onFailure = onFailure ?? _report,
       _timeout = timeout,
       tiles = tiles ?? EarthTiles(source: source) {
    this.tiles.addListener(_onTiles);
  }

  final EarthTileSource _source;
  final void Function(String detail) _onFailure;
  final Duration _timeout;

  /// The tile picture. Owned: released and disposed with this.
  final EarthTiles tiles;

  static void _report(String detail) =>
      TelemetryService.instance.recordAnomaly('GlobeUnavailable', detail);

  GlobeAssetState _state = GlobeAssetState.idle;
  EarthPinArt? _art;
  Completer<bool>? _waiting;
  Timer? _timer;
  bool _worldFetched = false;
  bool _worldFetching = false;

  /// [readyToDraw] calls still waiting, each answered with the value given.
  final _drawWaiters = <void Function(bool)>{};

  /// Bumped by every release, failure and dispose, so work already under way
  /// can tell that nobody wants its result any more.
  int _generation = 0;
  bool _disposed = false;

  GlobeAssetState get state => _state;
  bool get ready => _state == GlobeAssetState.ready && tiles.atlas != null;
  bool get failed => _state == GlobeAssetState.failed;

  /// The pins' pictures, drawn by the globe view from Explore's own widgets.
  /// Let go with the tile picture; one handed over after a failure or a
  /// dispose is let go at once.
  EarthPinArt? get art => _art;
  set art(EarthPinArt? value) {
    if (identical(value, _art)) return;
    _art?.dispose();
    if (failed || _disposed) {
      value?.dispose();
      _art = null;
      return;
    }
    _art = value;
    notifyListeners();
  }

  /// Asks for the picture of [floor], the map's view at its floor, and
  /// answers true once there is a picture to draw. Called again as the map
  /// moves, it asks for the new view; callers that arrive while the first
  /// picture is coming share its answer. False on failure, or if released
  /// or disposed first.
  ///
  /// Tiles that are slow are not waited for past the timeout: the picture is
  /// then drawn with what has landed, sea for the rest, and filled in as the
  /// others arrive.
  Future<bool> warm(EarthCamera floor) {
    if (_disposed || failed) return Future.value(false);
    final window = cameraWindow(floor);
    if (window != null) {
      tiles.want(
        window,
        focus: worldPixel(floor.lat, floor.lon, window.z, nearLon: floor.lon),
      );
    }
    if (ready) return Future.value(true);
    _set(GlobeAssetState.loading);
    _onTiles();
    if (ready) return Future.value(true);
    final waiting = _waiting ??= Completer<bool>();
    _timer ??= Timer(_timeout, () {
      _timer = null;
      if (_state == GlobeAssetState.loading) tiles.composeNow();
    });
    return waiting.future;
  }

  /// Whether the map can hand over to the surface at [floor], its view at
  /// the floor: the picture holds everything the map shows there, every tile
  /// of it tried, so the swap shows the same picture.
  bool readyFor(EarthCamera floor) {
    final atlas = tiles.atlas;
    return ready && atlas != null && atlas.complete && atlasHolds(atlas, floor);
  }

  /// Warms [floor] and answers once the surface can draw it: true once
  /// [readyFor] holds, or once the timeout has passed with a picture of the
  /// view drawn from what has landed (sea for the rest, filled in as the
  /// others arrive); false on failure, or if released or disposed first.
  Future<bool> readyToDraw(EarthCamera floor) {
    final warming = warm(floor);
    if (readyFor(floor)) return Future.value(true);
    if (_disposed || failed) return Future.value(false);
    final done = Completer<bool>();
    Timer? timer;
    late void Function() check;
    void finish(bool value) {
      if (done.isCompleted) return;
      timer?.cancel();
      tiles.removeListener(check);
      removeListener(check);
      _drawWaiters.remove(finish);
      done.complete(value);
    }

    check = () {
      if (failed || _state == GlobeAssetState.idle) {
        finish(false);
      } else if (readyFor(floor)) {
        finish(true);
      }
    };
    _drawWaiters.add(finish);
    tiles.addListener(check);
    addListener(check);
    timer = Timer(_timeout, () {
      tiles.composeNow();
      final atlas = tiles.atlas;
      finish(ready && atlas != null && atlasHolds(atlas, floor));
    });
    warming.then((ok) {
      if (!ok) finish(false);
    });
    return done.future;
  }

  void _onTiles() {
    if (_state != GlobeAssetState.loading || tiles.atlas == null) return;
    _timer?.cancel();
    _timer = null;
    _set(GlobeAssetState.ready);
    _answer(true);
    unawaited(_fetchWorld());
  }

  /// The whole world at zoom 2, into the disk cache, one tile at a time and
  /// after the floor's own: the picture the globe shows at its smallest,
  /// there when the pinch gets that far. Once a session, unless it fails.
  Future<void> _fetchWorld() async {
    if (_worldFetched || _worldFetching) return;
    _worldFetching = true;
    final generation = _generation;
    var ok = true;
    try {
      for (var x = 0; x < 4 && generation == _generation; x++) {
        for (var y = 0; y < 4 && generation == _generation; y++) {
          try {
            (await _source.tile(2, x, y)).dispose();
          } catch (_) {
            ok = false;
          }
        }
      }
    } finally {
      _worldFetching = false;
      if (ok && generation == _generation) _worldFetched = true;
    }
  }

  void _answer(bool value) {
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete(value);
  }

  /// Lets go of the picture and the pins' pictures. Back to idle unless
  /// failed.
  void release() {
    _letGo();
    if (!failed) _set(GlobeAssetState.idle);
  }

  void _letGo() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _answer(false);
    for (final finish in _drawWaiters.toList()) {
      finish(false);
    }
    tiles.release();
    final art = _art;
    _art = null;
    art?.dispose();
  }

  /// Drawing with these went wrong (a paint threw). Reported once; nothing
  /// is drawn with them again this session.
  void fail(String detail) {
    if (failed || _disposed) return;
    _letGo();
    _set(GlobeAssetState.failed);
    _onFailure(detail);
  }

  void _set(GlobeAssetState state) {
    if (_state == state || _disposed) return;
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _letGo();
    _disposed = true;
    tiles.removeListener(_onTiles);
    tiles.dispose();
    super.dispose();
  }
}
