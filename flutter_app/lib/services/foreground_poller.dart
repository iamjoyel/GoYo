import 'dart:async';

import 'package:flutter/widgets.dart';

/// Runs [onTick] every [period], but only while its page is on screen
/// ([active]) and the app is in front.
///
/// Home used a bare `Timer.periodic` started in `initState`. Home lives in the
/// tab stack and is never disposed, so its 30-second refresh ran on every other
/// tab and with the app in the background -- about 240 requests an hour on the
/// traveller's data and battery for a screen nobody was looking at (QA A-09).
///
/// A system prompt (a permission dialog, say) or the notification shade over
/// the page leaves the app `inactive` with the page still on screen, so that
/// keeps ticking; `hidden`, `paused` and `detached` stop it. On starting again
/// it ticks at once if a full [period] has passed since the last tick, and
/// otherwise when the rest of that period is up, so the page is never shown
/// staler than its own interval.
class ForegroundPoller with WidgetsBindingObserver {
  /// The moment of construction counts as the first tick: the page loads
  /// itself when it is created. [active] is whether the page starts on screen.
  ForegroundPoller({
    required this.period,
    required this.onTick,
    bool active = true,
    DateTime Function()? now,
  })  : _active = active,
        _now = now ?? DateTime.now {
    _lastTick = _now();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  final Duration period;
  final VoidCallback onTick;
  final DateTime Function() _now;

  late DateTime _lastTick;
  Timer? _timer;
  bool _active;
  bool _disposed = false;

  /// Whether the page is on screen.
  bool get active => _active;
  set active(bool value) {
    if (value == _active) return;
    _active = value;
    _sync();
  }

  bool get _inFront {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  void _sync() {
    if (_disposed || !_active || !_inFront) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    final waited = _now().difference(_lastTick);
    if (waited >= period) {
      // Armed before ticking, so a tick that throws or changes [active] cannot
      // leave polling stopped or a second timer running.
      _startPeriodic();
      _tick();
    } else {
      // Only the rest of the period: restarting a full one would let the page
      // go almost twice its interval between refreshes.
      _timer = Timer(period - waited, () {
        _startPeriodic();
        _tick();
      });
    }
  }

  void _startPeriodic() {
    _timer?.cancel();
    _timer = Timer.periodic(period, (_) => _tick());
  }

  void _tick() {
    _lastTick = _now();
    onTick();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}
