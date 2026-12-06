import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../widgets/globe_config.dart';
import 'telemetry_service.dart';

/// Where the globe's shader and Earth texture come from. A seam so tests can
/// make the load fail or stall; the app uses [BundledGlobeAssets].
abstract class GlobeAssetSource {
  Future<ui.FragmentProgram> program();
  Future<ui.Image> texture();
}

/// The shader impellerc compiled at build time and the bundled NASA texture.
/// Both ship inside the app, so the globe never needs a connection.
class BundledGlobeAssets implements GlobeAssetSource {
  const BundledGlobeAssets();

  @override
  Future<ui.FragmentProgram> program() =>
      ui.FragmentProgram.fromAsset(GlobeConfig.shaderAsset);

  @override
  Future<ui.Image> texture() async {
    final data = await rootBundle.load(GlobeConfig.textureAsset);
    // Decoded by the engine off the UI thread; the codec is only a wrapper
    // around the one frame and is let go at once.
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }
}

enum GlobeAssetState { idle, loading, ready, failed }

/// The globe's shader and texture: loaded only when the globe is about to be
/// wanted, freed when it is not, and given up on for good the first time they
/// fail.
///
/// The texture is 8 MB once decoded, so it is not held for the life of the
/// app: Explore warms it as the map nears its floor and releases it once the
/// map is well above it again. The program is a few KB and stays.
///
/// A failure is sticky for this object's life (a session, since Explore is
/// never disposed). A shader that would not compile, or a texture that would
/// not decode, will not do better on the next pinch, and retrying would make
/// every pinch at the floor wait out the timeout again. The map simply stays
/// the map, which is exactly what it was before the globe existed.
class GlobeAssets extends ChangeNotifier {
  GlobeAssets({
    GlobeAssetSource source = const BundledGlobeAssets(),
    void Function(String detail)? onFailure,
    Duration timeout = GlobeConfig.loadTimeout,
  })  : _source = source,
        _onFailure = onFailure ?? _report,
        _timeout = timeout;

  final GlobeAssetSource _source;
  final void Function(String detail) _onFailure;
  final Duration _timeout;

  static void _report(String detail) =>
      TelemetryService.instance.recordAnomaly('GlobeUnavailable', detail);

  GlobeAssetState _state = GlobeAssetState.idle;
  ui.FragmentProgram? _program;
  ui.Image? _texture;
  Future<bool>? _loading;

  /// Bumped by every release, failure and dispose, so a load that was already
  /// in flight can tell that nobody wants its result any more.
  int _generation = 0;
  bool _disposed = false;

  GlobeAssetState get state => _state;
  bool get ready =>
      _state == GlobeAssetState.ready && _program != null && _texture != null;
  bool get failed => _state == GlobeAssetState.failed;
  ui.FragmentProgram? get program => _program;
  ui.Image? get texture => _texture;

  /// Load both if needed. Callers that arrive while a load is running share
  /// it. True once ready; false on failure, timeout, or a release mid-load.
  Future<bool> warm() {
    if (_disposed || failed) return Future.value(false);
    if (ready) return Future.value(true);
    return _loading ??= _load();
  }

  Future<bool> _load() async {
    final generation = _generation;
    _set(GlobeAssetState.loading);
    final work = _fetch();
    try {
      final (program, texture) = await work.timeout(_timeout);
      _program ??= program;
      if (generation != _generation) {
        // Released (or disposed) while loading: what came back is unwanted.
        texture.dispose();
        return false;
      }
      _texture = texture;
      _set(GlobeAssetState.ready);
      return true;
    } on TimeoutException {
      // The load carries on regardless; whatever it finally brings back is
      // 8 MB nobody will draw, so it is freed on arrival.
      unawaited(work.then((r) => r.$2.dispose(), onError: (Object _) {}));
      if (generation == _generation) {
        _failWith('timed out after ${_timeout.inMilliseconds} ms');
      }
      return false;
    } catch (e) {
      if (generation == _generation) {
        // The message, not runtimeType: release builds are obfuscated, but a
        // message's text is a string literal and survives. First line only,
        // capped, as recordError does.
        final line = e.toString().split('\n').first;
        _failWith('load: ${line.length > 200 ? line.substring(0, 200) : line}');
      }
      return false;
    } finally {
      if (generation == _generation) _loading = null;
    }
  }

  Future<(ui.FragmentProgram, ui.Image)> _fetch() async {
    final program = _program ?? await _source.program();
    final texture = await _source.texture();
    return (program, texture);
  }

  /// Free the texture; keep the program. Back to idle unless failed.
  void release() {
    _generation++;
    _loading = null;
    _texture?.dispose();
    _texture = null;
    if (!failed) _set(GlobeAssetState.idle);
  }

  /// Something outside the load went wrong with these assets (a paint threw).
  /// Reported once, like a load failure.
  void fail(String detail) {
    if (failed || _disposed) return;
    _failWith(detail);
  }

  void _failWith(String detail) {
    _generation++;
    _loading = null;
    _texture?.dispose();
    _texture = null;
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
    _disposed = true;
    _generation++;
    _texture?.dispose();
    _texture = null;
    super.dispose();
  }
}
