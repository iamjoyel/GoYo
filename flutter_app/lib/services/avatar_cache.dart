import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../api_config.dart';

/// The signed-in user's photo, from disk instead of re-downloaded on every
/// cold start.
///
/// It is painted in three places: the nav bar, the Profile hero and the
/// Explore map puck. None had a disk cache, and the nav bar's code is
/// hash-locked (test/nav_bar_lock_test.dart), so it cannot be moved onto a
/// caching widget. What it builds is a bare `Image.network(thumbUrl)`, which
/// resolves to `NetworkImage(thumbUrl)` — and `NetworkImage.==` compares only
/// runtime type, url, scale and headers. So [warm] puts a completer of ours
/// into the shared ImageCache under an equal key before those widgets build;
/// all three find it there and paint bytes this read from disk, unchanged.
/// That shared key is the only way in that the locked nav bar leaves open.
///
/// It holds only while all three ask for exactly that provider. A
/// `cacheWidth`/`cacheHeight` (which wraps it in a ResizeImage), `headers` or
/// a `scale` other than 1.0 at any one of them — nav bar, Profile
/// CircleAvatar, Explore puck — makes a different key, and that one silently
/// goes back to downloading on every cold start, with no error to notice.
class AvatarCache {
  AvatarCache._();
  static final AvatarCache instance = AvatarCache._();

  /// The thumb is ~320 px already. The cap is for the full-image fallback, up
  /// to 1600 px — ten megabytes decoded for a 27 px circle.
  static const _maxDecodeWidth = 320;

  /// Per network attempt. NetworkImage has no deadline, and a thumb request
  /// that stalls would keep the full-image fallback from ever starting.
  static const _timeout = Duration(seconds: 20);

  /// A store of its own: place photos fill the default cache by the hundred,
  /// and its LRU would push out the one image that is on every screen. Static
  /// finals are lazy, so it is only opened on first real use — tests that
  /// swap the seams never reach sqflite or path_provider.
  static final CacheManager _disk = CacheManager(Config(
    'goyo_avatar',
    maxNrOfCacheObjects: 20,
    stalePeriod: const Duration(days: 60),
  ));

  /// Bytes on disk for a URL, or null. Expired entries are served too. For
  /// our own uploads that is always right: each key is a fresh uuid, so a
  /// stored path never names a newer picture than the copy on disk. A
  /// provider (Google) avatar URL is not ours and could change its picture in
  /// place; the old one is then served from disk until the 60-day
  /// stalePeriod lapses. That is counted from the last read (a read refreshes
  /// the entry), so it never lapses for anyone who opens the app at least
  /// once in 60 days.
  @visibleForTesting
  Future<Uint8List?> Function(String url) readDisk = _readDisk;

  /// Fetches a URL, keeping the bytes on disk for the next cold start.
  @visibleForTesting
  Future<Uint8List> Function(String url) download = _download;

  static Future<Uint8List?> _readDisk(String url) async =>
      (await _disk.getFileFromCache(url))?.file.readAsBytes();

  static Future<Uint8List> _download(String url) async =>
      (await _disk.downloadFile(url)).file.readAsBytes();

  /// Empties [_disk]. A seam because the real store opens sqflite.
  @visibleForTesting
  Future<void> Function() emptyDisk = _emptyDisk;

  static Future<void> _emptyDisk() => _disk.emptyCache();

  /// Every key [warm] has seeded, so [clear] can take them out again.
  final Set<NetworkImage> _warmed = {};

  /// The disk wipe [clear] started, which a load waits out first: sign-out
  /// does not wait for it, and a quick sign-in's download landing mid-wipe
  /// was deleted under the read that followed. Null when none is running,
  /// so a load with nothing to wait for does not take an extra async hop.
  Future<void>? _clearing;

  /// For sign-out and account deletion: the signed-out account's picture off
  /// the disk and out of the image cache. The store is the avatar's alone,
  /// so emptying it costs the next account one download; kept, it left the
  /// last person's photo on a phone that had just been handed over, ready
  /// to paint for anyone whose stored path named it. Best effort.
  Future<void> clear() async {
    for (final key in _warmed) {
      PaintingBinding.instance.imageCache.evict(key);
    }
    _warmed.clear();
    final wipe = emptyDisk().catchError((Object e) {
      if (kDebugMode) debugPrint('AvatarCache: clear failed: $e');
    });
    _clearing = wipe;
    await wipe;
    if (identical(_clearing, wipe)) _clearing = null;
  }

  /// Seeds the shared ImageCache for the stored avatar path. Safe to call
  /// often: if the key is already there — loaded, loading, or put there by a
  /// widget that built first — it is left alone.
  void warm(String? stored) {
    // Canonical first: an absolute URL to our own host would otherwise come
    // back from mediaUrl untouched, and the "thumb" key would be the original.
    final path = ApiConfig.mediaPath(stored);
    if (path == null) return;
    // "/uploads/" with no file after it canonicalises fine but has no URL.
    // This runs on every tab switch, so a bad stored value must not throw.
    final thumb = ApiConfig.mediaUrl(path, variant: ImageVariant.thumb);
    final full = ApiConfig.mediaUrl(path);
    if (thumb == null || full == null) return;
    final key = NetworkImage(thumb);
    _warmed.add(key);

    ImageStreamCompleter? seeded;
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => seeded = MultiFrameImageStreamCompleter(
        codec: _codec(key, thumb, full),
        scale: 1.0,
        debugLabel: 'AvatarCache($thumb)',
      ),
    );
    final completer = seeded;
    if (completer == null) return;

    // warm() runs before anything is on screen, so a failure can land with
    // no error listener attached; the completer then hands it to
    // FlutterError.onError, which main.dart records in telemetry — an offline
    // cold start would file a crash-class error for what the nav bar already
    // answers with its grey head. The framework's own answer, as the Image
    // widget uses it: an ephemeral listener counts as handling the error but
    // holds nothing alive, and widgets attached by then still get it.
    completer.addEphemeralErrorListener((error, _) {
      if (kDebugMode) debugPrint('AvatarCache: $thumb failed: $error');
    });
  }

  Future<ui.Codec> _codec(NetworkImage key, String thumb, String full) async {
    final clearing = _clearing;
    if (clearing != null) await clearing;
    // A provider avatar has no variants, so thumb == full: one URL, not two.
    final urls = {thumb, full};
    // Both disk copies before any network: last month's full image paints
    // sooner than a fresh thumb, and works offline. The full image is the
    // fallback at all because `_th.webp` exists only where the backend could
    // decode the upload — never for a GIF or anything from before variants —
    // and the locked nav bar has no fallback of its own.
    final sources = <Future<Uint8List?> Function()>[
      for (final url in urls) () => readDisk(url),
      for (final url in urls) () => download(url).timeout(_timeout),
    ];
    Object error = StateError('no avatar bytes for $thumb');
    var stack = StackTrace.current;
    for (final source in sources) {
      try {
        final bytes = await source();
        if (bytes == null || bytes.isEmpty) continue;
        // Inside the try, so bytes that are not an image (a damaged cache
        // file) fall through to the next source instead of ending the load.
        return await _decode(bytes);
      } catch (e, s) {
        error = e;
        stack = s;
      }
    }
    // Drop the entry, or the failure (say, offline with an empty cache) is
    // replayed to every build for the rest of the session. A microtask, as
    // NetworkImage does it: the cache may not be tracking the key yet.
    scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    Error.throwWithStackTrace(error, stack);
  }

  static Future<ui.Codec> _decode(Uint8List bytes) async =>
      PaintingBinding.instance.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        // Width only, so the height keeps the aspect; smaller is left as is.
        getTargetSize: (width, height) => width > _maxDecodeWidth
            ? const ui.TargetImageSize(width: _maxDecodeWidth)
            : const ui.TargetImageSize(),
      );
}
