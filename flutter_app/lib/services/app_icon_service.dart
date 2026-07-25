import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Switches the Android launcher icon to match the SYSTEM (device) theme:
/// dark system theme -> the black icon, light -> the white icon.
///
/// Android has no built-in per-theme launcher icon, so this toggles two
/// `activity-alias` launcher entries (MainActivityLight / MainActivityDark)
/// via a platform channel. The icon updates whenever the app is running and
/// the system brightness changes (and once at startup).
class AppIconService with WidgetsBindingObserver {
  AppIconService._();
  static final AppIconService instance = AppIconService._();

  static const _channel = MethodChannel('goyo/app_icon');
  Brightness? _last;

  void start() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    WidgetsBinding.instance.addObserver(this);
    // Apply once the first frame is up so the engine channel is ready.
    WidgetsBinding.instance.addPostFrameCallback((_) => _apply());
  }

  @override
  void didChangePlatformBrightness() => _apply();

  void _apply() {
    final b = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (b == _last) return;
    _last = b;
    _channel
        .invokeMethod('setDark', {'dark': b == Brightness.dark})
        .catchError((_) => null);
  }
}
