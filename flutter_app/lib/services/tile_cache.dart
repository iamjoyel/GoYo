import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';

/// On-disk map-tile cache. Tiles are fetched from the network the first time
/// they're shown and written to the app's support directory, so anywhere the
/// traveller has already looked still renders with no connection.
///
/// It used to back an "offline areas" downloader as well, which bulk-fetched
/// thousands of tiles from OpenStreetMap's volunteer servers -- against their
/// tile usage policy, and the reason an app gets blocked. That feature is gone;
/// this is a view cache and nothing else.
class TileCache {
  TileCache._();
  static final TileCache instance = TileCache._();

  /// Bump to discard every cached tile once, on the next launch.
  ///
  /// Needed because a poisoned tile is indistinguishable from a good one after
  /// the fact: OpenStreetMap answers a blocked request with HTTP 200 and a
  /// valid PNG (see [ApiConfig.userAgent]), so "403 Access blocked" images
  /// were written under real tile filenames and passed every check on the way
  /// back out. Matching them by bytes would be guesswork; throwing the cache
  /// away once is not. The cost is re-fetching the tiles the traveller
  /// actually looks at.
  static const int _cacheGeneration = 2;
  static const String _generationKey = 'map_tile_cache_generation';

  /// Disk budget. Tiles are 15-25 KB, so this is roughly 8-13k of them —
  /// plenty for the places one traveller revisits. There was no cap at all
  /// before, and nothing to clear it with once the offline screen was gone.
  static const int _maxCacheBytes = 200 * 1024 * 1024;
  static const int _sweepEveryWrites = 200;
  int _writesSinceSweep = 0;

  /// The HTTP client, swappable for tests.
  ///
  /// Without a seam here the two rules that matter most in this file -- which
  /// User-Agent is really sent, and that a blocked response is refused rather
  /// than cached -- can only be checked by reading the code, which is exactly
  /// how the blocked string survived in it.
  @visibleForTesting
  http.Client client = http.Client();

  /// Reset in-memory state between tests.
  @visibleForTesting
  void resetForTest({Directory? dir}) {
    _dir = dir;
    _writesSinceSweep = 0;
  }

  Directory? _dir;
  Future<Directory> get _cacheDir async {
    if (_dir != null) return _dir!;
    final base = await getApplicationSupportDirectory();
    final d = Directory(p.join(base.path, 'map_tiles'));
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    await _purgeIfStaleGeneration(d);
    return d;
  }

  Future<void> _purgeIfStaleGeneration(Directory dir) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if ((prefs.getInt(_generationKey) ?? 0) >= _cacheGeneration) return;
      await for (final e in dir.list()) {
        if (e is File) await e.delete();
      }
      await prefs.setInt(_generationKey, _cacheGeneration);
    } catch (_) {
      // A purge that cannot run is not a reason to fail every tile; the worst
      // case is the old behaviour, and the next launch tries again.
    }
  }

  /// Evict oldest-first until the cache is back under [_maxCacheBytes].
  /// Modified time doubles as last-fetched here, because a tile is only ever
  /// written when it is fetched.
  Future<void> _sweepIfOversized(Directory dir) async {
    try {
      final files = <File>[];
      var total = 0;
      await for (final e in dir.list()) {
        if (e is File) {
          files.add(e);
          total += await e.length();
        }
      }
      if (total <= _maxCacheBytes) return;
      final stats = <File, DateTime>{};
      for (final f in files) {
        stats[f] = await f.lastModified();
      }
      files.sort((a, b) => stats[a]!.compareTo(stats[b]!));
      for (final f in files) {
        if (total <= _maxCacheBytes) break;
        total -= await f.length();
        await f.delete();
      }
    } catch (_) {
      // Same reasoning as above: housekeeping must never break the map.
    }
  }

  File _fileFor(Directory dir, int z, int x, int y) =>
      File(p.join(dir.path, '${z}_${x}_$y.png'));

  /// Cache-first tile bytes: return the saved tile if present, else fetch it,
  /// save it, and return it. Throws when offline and uncached.
  Future<Uint8List> tileBytes(
      String url, int z, int x, int y, Map<String, String> headers) async {
    final dir = await _cacheDir;
    final f = _fileFor(dir, z, x, y);
    if (await f.exists()) {
      final cached = await f.readAsBytes();
      // A file can exist and still be junk: the app being killed mid-write
      // used to leave a truncated tile that every later load happily returned,
      // so one bad moment blanked that tile for good. Anything that does not
      // look like a PNG is thrown away and re-fetched.
      if (looksLikePng(cached)) return cached;
      try {
        await f.delete();
      } catch (_) {}
    }

    // A timeout matters more than it looks: without one, a request stalled by
    // a network handover never completes, and the tile stays blank for as long
    // as the map is open.
    //
    // The User-Agent is spread FIRST so a caller-supplied one wins -- and
    // flutter_map supplies one, derived from TileLayer.userAgentPackageName.
    // That accident is the only reason Explore kept working while the string
    // this file used to hardcode sat on OpenStreetMap's blocklist. Now both
    // are the same identifying string, so neither depends on the other.
    final res = await client
        .get(Uri.parse(url),
            headers: {'User-Agent': ApiConfig.userAgent, ...headers})
        .timeout(const Duration(seconds: 12));
    if (isBlocked(res)) {
      // A block is a 200 carrying a valid PNG that says "403 Access blocked",
      // so status and magic bytes are no defence -- the only honest signal is
      // the header the tile server sets. Fail the tile rather than cache the
      // notice, which is what turned a temporary block into permanent holes in
      // the map.
      throw Exception('tile $z/$x/$y refused by the tile server');
    }
    if (res.statusCode == 200 && looksLikePng(res.bodyBytes)) {
      // Written via a temp file and renamed, so a kill mid-write leaves the
      // partial file rather than a half-written tile under the real name.
      // Rename is atomic on the platforms this runs on.
      try {
        final tmp = File('${f.path}.part');
        await tmp.writeAsBytes(res.bodyBytes, flush: true);
        await tmp.rename(f.path);
        if (++_writesSinceSweep >= _sweepEveryWrites) {
          _writesSinceSweep = 0;
          unawaited(_sweepIfOversized(dir));
        }
      } catch (_) {
        // A cache that will not write is not a reason to fail the tile.
      }
      return res.bodyBytes;
    }
    throw Exception('tile $z/$x/$y unavailable (${res.statusCode})');
  }

  /// Was this response a refusal dressed as a tile?
  ///
  /// OpenStreetMap sets `x-blocked` and still answers 200 with a PNG. Keep
  /// this a header test: the image itself is a normal, valid tile as far as
  /// every other check is concerned.
  @visibleForTesting
  static bool isBlocked(http.Response res) =>
      res.headers.containsKey('x-blocked') ||
      res.headers.containsKey('x-tile-blocked');

  /// PNG magic bytes. Tile servers answer errors with HTML often enough that
  /// checking is worth the eight bytes it costs.
  @visibleForTesting
  static bool looksLikePng(Uint8List b) =>
      b.length > 8 &&
      b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

  Future<int> cacheSizeBytes() async {
    final dir = await _cacheDir;
    var total = 0;
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is File) total += await e.length();
      }
    }
    return total;
  }

  Future<void> clearAll() async {
    final dir = await _cacheDir;
    if (await dir.exists()) await dir.delete(recursive: true);
    _dir = null;
  }
}

/// A flutter_map tile provider that serves tiles from [TileCache] (disk-first,
/// network-fallback). Use it as the map's `tileProvider` so panning back over
/// somewhere already viewed works with no signal.
class DiskCacheTileProvider extends TileProvider {
  DiskCacheTileProvider({super.headers});

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    return _CachedTileImage(
        url, coordinates.z, coordinates.x, coordinates.y, headers);
  }
}

class _CachedTileImage extends ImageProvider<_CachedTileImage> {
  final String url;
  final int z, x, y;
  final Map<String, String> headers;
  const _CachedTileImage(this.url, this.z, this.x, this.y, this.headers);

  @override
  Future<_CachedTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_CachedTileImage>(this);

  @override
  ImageStreamCompleter loadImage(
      _CachedTileImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(decode),
      scale: 1.0,
      debugLabel: url,
    );
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      final bytes = await TileCache.instance.tileBytes(url, z, x, y, headers);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return decode(buffer);
    } catch (_) {
      // THE map bug. Flutter's ImageCache remembers a failed load against the
      // provider's key, and this key is the tile URL — so one failure meant
      // that tile stayed blank for the rest of the session no matter how many
      // times it came back into view. Zooming after a while, or a network
      // handover, is exactly how a handful of tiles fail and never recover.
      //
      // Evicting the key on failure is what lets the next pan or zoom try
      // again. Scheduled after this frame because evicting an image while it
      // is being resolved re-enters the cache.
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(this, includeLive: true);
      });
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedTileImage && other.url == url;
  @override
  int get hashCode => url.hashCode;
}
