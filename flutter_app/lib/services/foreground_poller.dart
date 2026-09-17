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
/// A dialog or the notification shade over the page leaves the app `inactive`
/// but the page still on screen, so that keeps ticking; `hidden`, `paused` and
/// `detached` stop it. When it starts again after a full [period] or more
/// without a tick, it ticks at once, so the page is never shown staler than
/// its own interval.
class ForegroundPoller with WidgetsBindingObserver {
  /// The moment of construction counts as the first tick: the page loads
  /// itself when it is created.
  ForegroundPoller({
    required this.period,
    required this.onTick,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _lastTick = _now();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  final Duration period;
  final VoidCallback onTick;
  final DateTime Function() _now;

  late DateTime _lastTick;
  Timer? _timer;
  bool _active = true;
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
    if (_now().difference(_lastTick) >= period) _tick();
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
