import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app_theme.dart';

/// Portrait only on a phone.
///
/// Nothing declared an orientation, in the manifest or in the app, so it
/// rotated freely into a layout nobody designed: in landscape the Connect card
/// had its name clipped at the top, the five action buttons sitting on top of
/// the photograph, and the "1 nearby" pill over a truncated location chip. A
/// phone's landscape window is too short for the app, so a phone stays locked.
///
/// A tablet is not: its short side is as tall as a phone's long one, and
/// Android 16 ignores the lock on a display that size anyway (QA A-14). Asking
/// for it there only made older tablets behave differently from newer ones.
///
/// Decided from the physical display, not the window, so split screen does not
/// change the answer; and decided again whenever the metrics change, because a
/// foldable that folds becomes a phone. Registered as an observer in `main`.
class OrientationRule with WidgetsBindingObserver {
  /// What was last asked for; null before the first answer.
  bool? _portraitLocked;

  Future<void> apply() async {
    // Not `implicitView.display`: that asserts the display is registered and
    // would throw at start-up, before runApp, if it were not. A display not
    // yet known, or with no pixel ratio (size / 0 is Infinity), keeps the
    // lock.
    final display =
        WidgetsBinding.instance.platformDispatcher.displays.firstOrNull;
    final lock = GoYoLayout.portraitOnly(display == null
        ? 0.0
        : shortestSideDp(display.size, display.devicePixelRatio));
    if (lock == _portraitLocked) return;
    // Recorded before the call, so a second change arriving mid-flight is
    // compared with what is being asked for; forgotten if the platform
    // refuses, so the next change asks again.
    _portraitLocked = lock;
    try {
      await SystemChrome.setPreferredOrientations(lock
          ? const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]
          // Empty lifts an earlier lock, back to the manifest's default.
          : const []);
    } catch (_) {
      if (_portraitLocked == lock) _portraitLocked = null;
      rethrow;
    }
  }

  /// The short side of a display [physical] pixels in size, in logical
  /// pixels; zero (unknown) when there is no usable pixel ratio.
  static double shortestSideDp(Size physical, double devicePixelRatio) =>
      devicePixelRatio > 0 ? physical.shortestSide / devicePixelRatio : 0.0;

  /// Fires for rotation and the keyboard too; [apply] only speaks when the
  /// answer changes.
  @override
  void didChangeMetrics() => unawaited(apply());
}
