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
/// Decided from the physical display (or the app's window, if that is larger),
/// so split screen does not change the answer; and decided again whenever the
/// metrics change, because a foldable that folds becomes a phone and one that
/// unfolds becomes a tablet. Registered as an observer in `main`.
class OrientationRule with WidgetsBindingObserver {
  /// What was last asked for; null before the first answer.
  bool? _portraitLocked;

  Future<void> apply() async {
    // Not `implicitView.display`: that asserts the display is registered and
    // would throw at start-up, before runApp, if it were not. A display not
    // yet known keeps the lock.
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final display = dispatcher.displays.firstOrNull;
    final displaySide = display == null
        ? 0.0
        : display.size.shortestSide / display.devicePixelRatio;
    // The app's own window as well: unfolding a locked app on Android 16 left
    // the reported display at the folded size while the window was already
    // 841 x 701 dp. A display is never smaller than a window on it, so the
    // larger of the two is the truer display; on a phone they are the same.
    final view = dispatcher.implicitView;
    final windowSide = view == null
        ? 0.0
        : view.physicalSize.shortestSide / view.devicePixelRatio;
    final lock = GoYoLayout.portraitOnly(
        displaySide > windowSide ? displaySide : windowSide);
    if (lock == _portraitLocked) return;
    _portraitLocked = lock;
    await SystemChrome.setPreferredOrientations(lock
        ? const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]
        // Empty lifts an earlier lock, back to the manifest's default.
        : const []);
  }

  /// Fires for rotation and the keyboard too; [apply] only speaks when the
  /// answer changes.
  @override
  void didChangeMetrics() => unawaited(apply());
}
