import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app_theme.dart';

/// Switches the Android launcher icon to match the app's theme: dark -> the
/// black icon, light -> the white one.
///
/// Android has no per-theme launcher icon, so this toggles two `activity-alias`
/// entries (MainActivityLight / MainActivityDark) over a platform channel.
///
/// Why the swap waits for the app to be backgrounded
/// -------------------------------------------------
/// Switching means DISABLING the alias the running task was launched from, and
/// Android tears the task down when that happens — `DONT_KILL_APP` spares the
/// process, not the task. The app used to do this on the first frame, so the
/// very first launch on a dark-mode phone opened, switched, and closed itself.
/// It worked the second time only because the correct alias was already
/// enabled and the swap became a no-op. That is a wretched first impression,
/// and it was reported by testers as exactly that.
///
/// Deferring to `paused` costs nothing — nobody is looking at the icon while
/// the app is in front of them — and there is no moment where the task is
/// pulled out from under someone.
class AppIconService with WidgetsBindingObserver {
  AppIconService._();
  static final AppIconService instance = AppIconService._();

  static const _channel = MethodChannel('goyo/app_icon');

  /// What the icon should be, once it is safe to change it. Null when it
  /// already matches and there is nothing to do.
  bool? _pendingDark;
  bool? _applied;

  void start() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  /// Note the icon the current theme calls for. Safe to call at any time —
  /// nothing happens until the app goes to the background.
  void refresh() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final wantDark = GoYo.dark;
    if (wantDark == _applied) {
      _pendingDark = null;
      return;
    }
    _pendingDark = wantDark;
  }

  @override
  void didChangePlatformBrightness() => refresh();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused) return;
    final wantDark = _pendingDark;
    if (wantDark == null) return;
    _pendingDark = null;
    _applied = wantDark;
    _channel
        .invokeMethod('setDark', {'dark': wantDark})
        .catchError((_) => null);
  }
}
