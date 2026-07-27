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
}
