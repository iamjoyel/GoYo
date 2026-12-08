import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Press [child], hold still, let go, and [onHold] runs.
///
/// Built for the nav bar, whose own code is frozen (test/nav_bar_lock_test),
/// so this wraps it at its call site. A [Listener] takes no part in the
/// gesture arena: the bar's tap and its droplet drag see every pointer
/// exactly as before, and this only watches.
///
/// - Held still for [kLongPressTimeout], a firm tick says the hold is armed.
/// - Moving more than [kTouchSlop] at any point disarms it, so a press that
///   turns into a drag of the droplet refreshes nothing.
/// - It fires on release, not at the tick. Until the finger lifts, a hold
///   can still become a slide to another tab.
/// - [onHold] runs in a microtask, after the bar has handled the same
///   release. The bar's tap answers it in the gesture arena's sweep, which
///   comes after this listener in the same dispatch, so by then the tab the
///   finger lifted on is the open one.
/// - Only the first finger counts.
class HoldToRefresh extends StatefulWidget {
  const HoldToRefresh({super.key, required this.onHold, required this.child});

  final VoidCallback onHold;
  final Widget child;

  @override
  State<HoldToRefresh> createState() => _HoldToRefreshState();
}

class _HoldToRefreshState extends State<HoldToRefresh> {
  /// The finger being watched, from its down to its up, even once disarmed:
  /// a second finger landing mid-drag must not start a hold of its own.
  int? _pointer;
  Offset _origin = Offset.zero;
  Timer? _timer;
  bool _armed = false;

  void _disarm() {
    _timer?.cancel();
    _timer = null;
    _armed = false;
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null || (e.buttons & kPrimaryButton) == 0) return;
    _pointer = e.pointer;
    _origin = e.position;
    _timer = Timer(kLongPressTimeout, () {
      _timer = null;
      _armed = true;
      HapticFeedback.mediumImpact();
    });
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    if ((e.position - _origin).distance > kTouchSlop) _disarm();
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    final fire = _armed;
    _disarm();
    _pointer = null;
    if (fire) {
      scheduleMicrotask(() {
        if (mounted) widget.onHold();
      });
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _disarm();
    _pointer = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _cancel,
        child: widget.child,
      );
}
