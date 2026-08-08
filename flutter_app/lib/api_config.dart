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
  static String? mediaUrl(dynamic path) {
    if (path is! String) return null;
    final p = path.trim();
    if (p.isEmpty) return null;
    if (p.startsWith('http://') || p.startsWith('https://')) return p;
    return '$baseUrl${p.startsWith('/') ? '' : '/'}$p';
  }
}
