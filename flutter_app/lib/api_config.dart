class ApiConfig {
  /// Backend base URL. Defaults to the live production server so release
  /// builds work anywhere over the internet. For local development, point it
  /// at your machine at build/run time:
  ///
  ///   flutter run --dart-define=GOYO_API_BASE=http://127.0.0.1:8000
  ///
  /// (with `adb reverse tcp:8000 tcp:8000` for a USB-connected device).
  static const String _override = String.fromEnvironment('GOYO_API_BASE');

  static String get baseUrl =>
      _override.isNotEmpty ? _override : 'https://api.goyonders.com';

  /// The full places list. A signed-in caller passes their email and gets
  /// their own pending submissions included; a guest (null or blank) gets
  /// the shared list.
  ///
  /// Every reader builds it here because ApiCache keys by URL: Explore,
  /// Home and Saved each spelt it their own way (with and without the
  /// email), so one list sat on disk under several keys, each with its own
  /// ETag and full download, and the wizard and itinerary map skipped the
  /// cache altogether. Built as `Uri.parse` over the encoded email, the
  /// string Explore and Home already stored under, so copies on disk stay
  /// readable.
  static Uri placesUri(String? email) {
    final e = email?.trim() ?? '';
    return Uri.parse('$baseUrl/api/app/places'
        '${e.isEmpty ? '' : '?email=${Uri.encodeComponent(e)}'}');
  }

  /// How GoYo identifies itself to the free mapping services it depends on:
  /// OpenStreetMap tiles, Nominatim geocoding, OSRM routing. All three have
  /// usage policies that require a User-Agent naming the app with a way to
  /// contact its operator, and all three enforce it.
  ///
  /// This is not decoration. On 2026-09-12 the string the tile cache had been
  /// sending, `GoYoApp/1.0 (offline maps)`, was on OpenStreetMap's blocklist,
  /// and a blocked request does NOT come back as an error: it returns HTTP 200
  /// carrying a valid 256x256 PNG that reads "403 Access blocked". Status code
  /// and magic bytes both pass, so the denial image was filed into the tile
  /// cache as if it were map data, permanently. Tested from a handset against
  /// one tile in the same second: the old string returned 6987 bytes, this one
  /// returned a real 21851-byte tile.
  ///
  /// Change it only to something that still names the app and a contact URL.
  static const String userAgent = 'GoYo/1.0 (+https://goyonders.com)';

  /// Resolve a stored media path into a loadable URL.
  ///
  /// Image fields are mixed-format: in-app uploads are stored relative
  /// ("/uploads/abc.jpg"), but a social sign-in stores the provider's own
  /// absolute avatar URL ("https://lh3.googleusercontent.com/…"). Blindly
  /// prefixing [baseUrl] corrupts the absolute ones into
  /// "https://api.goyonders.comhttps://…", which silently fails to load — so
  /// always route image paths through here instead.
  ///
  /// Returns null for a missing/empty path so callers can show a placeholder.
  ///
  /// [variant] picks a stored size — see [ImageVariant]. Ask for the smallest
  /// one the widget actually displays: a 38 px map pin fetching the full image
  /// is most of why a busy Explore screen used to take minutes to paint.
  static String? mediaUrl(dynamic path, {ImageVariant variant = ImageVariant.full}) {
    if (path is! String) return null;
    final p = path.trim();
    if (p.isEmpty) return null;
    // Someone else's URL (OAuth avatar, the picsum fallback): not ours to
    // rewrite, and it has no variants.
    if (p.startsWith('http://') || p.startsWith('https://')) return p;

    // Accept both "/uploads/abc.jpg" and "uploads/abc.jpg" — the server always
    // stores the leading slash, but callers have historically passed either.
    final norm = p.startsWith('/') ? p.substring(1) : p;
    if (norm.startsWith('uploads/') && !norm.contains('..')) {
      final key = norm.substring('uploads/'.length);
      if (key.isEmpty) return null;
      // Straight to the CDN. Going via the API meant every image cost a round
      // trip to our own server for a 302 before the bytes were even requested.
      return '$mediaBase/${_withVariant(key, variant)}';
    }
    return '$baseUrl/$norm';
  }

  /// Canonicalise a stored media URL to the relative form [mediaUrl] can size.
  ///
  /// The signed-in avatar reaches SharedPreferences in three forms from four
  /// writers: relative ("/uploads/abc.jpg"), API-host absolute
  /// ("$baseUrl/uploads/abc.jpg", which only 302s on to the CDN) and CDN
  /// absolute ("$mediaBase/abc.jpg"). [mediaUrl] rightly returns any absolute
  /// URL untouched, so asking for [ImageVariant.thumb] on either absolute form
  /// silently downloaded the full original — on every screen, the locked nav
  /// bar included. Store and read what this returns and the thumb is real.
  ///
  /// Only our own two hosts are rewritten: a provider avatar is not ours, and
  /// a relative path is already canonical, so both come back trimmed. A
  /// `_th`/`_md` suffix is left alone — writers store the original key, and
  /// guessing would mangle a name that merely ends that way.
  ///
  /// Returns null for a missing/blank value, like [mediaUrl].
  static String? mediaPath(String? stored) {
    final s = stored?.trim() ?? '';
    if (s.isEmpty) return null;
    // With GOYO_API_BASE set and no media override, mediaBase is itself
    // "$baseUrl/uploads", so the two prefixes are the same string. Each strips
    // its whole prefix and re-adds "/uploads/" once — never "/uploads/uploads/".
    final api = '$baseUrl/uploads/';
    if (s.startsWith(api)) return '/uploads/${s.substring(api.length)}';
    final cdn = '$mediaBase/';
    if (s.startsWith(cdn)) return '/uploads/${s.substring(cdn.length)}';
    return s;
  }

  /// `abc.jpg` + thumb -> `abc_th.webp`. Mirrors `variant_key()` in main.py;
  /// the keys are derived, never stored, so the two must agree exactly.
  static String _withVariant(String key, ImageVariant variant) {
    final suffix = variant.suffix;
    if (suffix == null) return key;
    final dot = key.lastIndexOf('.');
    final stem = dot > 0 ? key.substring(0, dot) : key;
    return '${stem}_$suffix.webp';
  }

  /// Public CDN in front of the media bucket. Overridable for local work,
  /// where uploads are served by the dev server itself rather than R2.
  static const String _mediaOverride = String.fromEnvironment('GOYO_MEDIA_BASE');

  static String get mediaBase {
    if (_mediaOverride.isNotEmpty) return _mediaOverride;
    // A local/overridden API has no CDN beside it — its own /uploads mount is
    // the only place the bytes exist.
    if (_override.isNotEmpty) return '$_override/uploads';
    return 'https://media.goyonders.com';
  }
}

/// The stored sizes. The backend writes all three on upload
/// (`IMAGE_VARIANTS` in main.py); asking for one that is missing would 404,
/// which is why every pre-existing image was back-filled.
enum ImageVariant {
  /// ~320 px WebP — map pins, avatars, grid thumbs, and the blurred preview
  /// shown while a larger one loads.
  thumb('th'),

  /// ~800 px WebP — list and grid cards.
  medium('md'),

  /// The original, long edge <= 1600 px. Full-screen heroes only.
  full(null);

  const ImageVariant(this.suffix);
  final String? suffix;
}
