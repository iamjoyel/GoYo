import 'dart:math' as math;
import 'dart:ui';

import '../widgets/globe_config.dart';

/// How a pinch that went past the map's floor ended.
enum HandoverEnd {
  /// The pinch never went past the floor: nothing to decide.
  none,

  /// Keep the globe: it settles at its resting size.
  commit,

  /// Put the map back: the globe fades away.
  cancel,
}

/// Decides, from raw finger positions, when a pinch has carried on past the
/// map's lowest zoom and how far.
///
/// The map clamps at its floor and says nothing more: a pinch that keeps
/// closing there produces no camera change and no event, so the only witness
/// to "I want to go further out" is the fingers themselves. Explore feeds this
/// from a pointer `Listener` round the map, which sees every event without
/// joining the gesture arena, so flutter_map's own pinch is never disturbed.
///
/// The first draft lowered the map's `minZoom` instead and switched on the
/// zoom a gesture ended at. That gave search, area search and fit-all a new
/// half-level of zoom they could land on, which changed the existing map; this
/// leaves it exactly as it was.
///
/// Pure: positions in, progress and a verdict out. No clock, no widgets.
class PinchPastFloor {
  PinchPastFloor({
    this.pastRatio = GlobeConfig.pinchPastFloor,
    this.fullRatio = GlobeConfig.pinchFull,
  });

  /// Finger-spread ratio (now / at the floor) below which the globe engages.
  final double pastRatio;

  /// Ratio at which the globe has fully replaced the map (progress 1).
  final double fullRatio;

  /// The two fingers of the pinch, in the order they went down. A third
  /// finger is not part of a pinch and is ignored, as the map ignores it.
  final List<int> _tracked = [];
  final Map<int, Offset> _at = {};

  /// The spread when the map was first seen at its floor. Closing that has
  /// already zoomed the map out is not "past the floor", so it does not count.
  double? _reference;

  /// Every ratio since the reference, for the direction of travel at lift.
  final List<double> _ratios = [];
  bool _engaged = false;

  /// Whether this pinch has gone past the floor. Once it has, it stays
  /// engaged until it ends, even if the fingers open back up: the globe is on
  /// screen and the lift has to decide what happens to it.
  bool get engaged => _engaged;

  /// 0..1 from just past the floor to fully on the globe; null until engaged.
  double? get progress {
    if (!_engaged || _ratios.isEmpty) return null;
    final t = (pastRatio - _ratios.last) / (pastRatio - fullRatio);
    return t.clamp(0.0, 1.0);
  }

  void down(int pointer, Offset position) {
    if (_tracked.length >= 2 || !_finite(position)) return;
    _tracked.add(pointer);
    _at[pointer] = position;
  }

  void move(int pointer, Offset position, {required bool atFloor}) {
    // A NaN here would become a NaN ratio, and NaN passes every `<` gate as
    // false and every progress sum as NaN (recurring bug shape 9).
    if (!_tracked.contains(pointer) || !_finite(position)) return;
    _at[pointer] = position;
    if (_tracked.length < 2) return;
    final spread = (_at[_tracked[0]]! - _at[_tracked[1]]!).distance;
    if (_reference == null) {
      if (!atFloor || !(spread > 0)) return;
      _reference = spread;
    }
    final ratio = spread / _reference!;
    _ratios.add(ratio);
    if (ratio < pastRatio) _engaged = true;
  }

  /// A finger lifted. The pinch ends at the first of its two fingers to lift:
  /// one finger left is a drag, not a pinch.
  HandoverEnd up(int pointer) => _end(pointer, cancelled: false);

  /// The system took the pointer away (a call, a gesture from the edge): the
  /// traveller did not choose the globe, so it is put back.
  HandoverEnd cancel(int pointer) => _end(pointer, cancelled: true);

  void reset() {
    _tracked.clear();
    _at.clear();
    _ratios.clear();
    _reference = null;
    _engaged = false;
  }

  HandoverEnd _end(int pointer, {required bool cancelled}) {
    if (!_tracked.contains(pointer)) return HandoverEnd.none;
    final engaged = _engaged;
    final t = progress ?? 0;
    final closing = _closing;
    reset();
    if (!engaged) return HandoverEnd.none;
    if (cancelled) return HandoverEnd.cancel;
    // Direction, not position, decides (apple-design: decide reverse vs
    // commit by the velocity's sign): still closing means "further out",
    // even if the fingers only just passed the floor. Past halfway the globe
    // is mostly on screen, and taking it away again would feel like a refusal.
    return t >= 0.5 || closing ? HandoverEnd.commit : HandoverEnd.cancel;
  }

  /// Still closing at the lift: the ratio now is below the one three moves
  /// back (each finger's move is one entry, so that is a frame and a half).
  /// The 0.005 margin keeps a finger resting still from counting as closing.
  bool get _closing {
    if (_ratios.length < 2) return false;
    final before = _ratios[math.max(0, _ratios.length - 4)];
    return _ratios.last < before - 0.005;
  }

  static bool _finite(Offset p) => p.dx.isFinite && p.dy.isFinite;
}
