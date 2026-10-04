import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// The disk store for photos of people: Connect cards, avatars, the profile
/// hero.
///
/// They were the last images still going through `Image.network`, which keeps
/// nothing on disk: every launch downloaded every face again, the full
/// original each time. A store of their own rather than the shared default,
/// because place photos fill that one by the hundred and its LRU would push
/// the faces out; and because sign-out can then empty it without taking the
/// place photos too (see AccountCaches).
///
/// `with ImageCacheManager`: cached_network_image asserts one whenever
/// `maxWidthDiskCache` is set, which is how the decode cap reaches the disk.
class PeopleCacheManager extends CacheManager with ImageCacheManager {
  PeopleCacheManager._()
      : super(Config(
          'goyo_people',
          maxNrOfCacheObjects: 300,
          stalePeriod: const Duration(days: 30),
        ));

  /// Lazy, as static finals are: nothing opens sqflite until a person's
  /// photo is first asked for, and tests that set [PeopleCache.override]
  /// never do.
  static final PeopleCacheManager instance = PeopleCacheManager._();
}

class PeopleCache {
  PeopleCache._();

  /// Stands in for the real store in tests.
  @visibleForTesting
  static ImageCacheManager? override;

  /// The store every photo of a person is read through.
  static ImageCacheManager get manager =>
      override ?? PeopleCacheManager.instance;

  /// Puts [url] on disk ahead of being shown — the deck's next cards — under
  /// the key a `maxWidthDiskCache: maxWidth` image will read. Only ever a
  /// head start, so a failure is dropped: the card loads it when it comes up.
  static Future<void> warm(String url, {int? maxWidth}) async {
    try {
      await manager.getImageFile(url, maxWidth: maxWidth).drain<void>();
    } catch (e) {
      if (kDebugMode) debugPrint('PeopleCache: warm failed for $url: $e');
    }
  }

  /// Empties the store, for sign-out. Best effort, like the avatar's.
  static Future<void> clear() async {
    try {
      await manager.emptyCache();
    } catch (e) {
      if (kDebugMode) debugPrint('PeopleCache: clear failed: $e');
    }
  }
}
