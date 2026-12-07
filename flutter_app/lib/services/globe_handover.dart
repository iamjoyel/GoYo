import 'dart:math' as math;
import 'dart:ui';

import '../widgets/globe_config.dart';

/// How a pinch that tracked past the map's floor ended.
typedef PinchEnd = ({
  /// The pinch went past the floor: the Earth surface took it over.
  bool engaged,

  /// The system took a pointer away (a call, a gesture from the edge).
  bool cancelled,

  /// Zoom per second at the lift: negative while still closing.
  double zoomVelocity,
});

/// Reads, from raw finger positions, a pinch that carries on past the map's
/// lowest zoom: the zoom the fingers ask for there, by the map's own law, and
/// how they were moving when they let go.
///
/// The map clamps at its floor and says nothing more: a pinch that keeps
/// closing there produces no camera change and no event, so the only witness
/// to "I want to go further out" is the fingers themselves. Explore feeds this
/// from a pointer `Listener` round the map, which sees every event without
/// joining the gesture arena, so flutter_map's own pinch is never disturbed.
///
/// Past the floor the zoom is 4 + log₂ of the spread over the spread the
/// floor was reached at: the law flutter_map's pinch follows above it, so the
/// surface curls under the fingers exactly as fast as the map zoomed, and
/// opening back past that spread is the map's own pinch again.
///
/// Pure: positions and times in, a zoom and a verdict out. No widgets.
class PinchPastFloor {
  PinchPastFloor({this.engageZoom = GlobeConfig.pinchEngageZoom});

  /// Closing past this zoom engages; less is a wobble at the floor.
  final double engageZoom;

  /// The two fingers of the pinch, in the order they went down. A third
  /// finger is not part of a pinch and is ignored, as the map ignores it.
  final List<int> _tracked = [];
  final Map<int, Offset> _at = {};

  /// The spread when the map was first seen at its floor. Closing that has
  /// already zoomed the map out is not "past the floor", so it does not count.
  double? _reference;
  double? _zoom;

  /// Recent (seconds, zoom), for the speed at the lift.
  final List<(double, double)> _samples = [];
  bool _engaged = false;

  /// How far back the speed at the lift is measured.
  static const double _window = 0.08;

  /// Whether this pinch has gone past the floor. Once it has, it stays
  /// engaged until it ends, even if the fingers open back up: closing again
  /// takes the surface again, and the lift settles it.
  bool get engaged => _engaged;

  /// The zoom the fingers ask for; null until engaged. Above 4 once they
  /// have opened back past the floor's spread.
  double? get zoom => _engaged ? _zoom : null;

  /// Midway between the two fingers, where the place they hold is.
  Offset? get focal {
    if (_tracked.length < 2) return null;
    final a = _at[_tracked[0]]!, b = _at[_tracked[1]]!;
    return Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
  }

  void down(int pointer, Offset position) {
    if (_tracked.length >= 2 || !_finite(position)) return;
    _tracked.add(pointer);
    _at[pointer] = position;
  }

  /// A finger moved. [time] is the event's time stamp; without one the
  /// speed at the lift is taken as nothing.
  void move(
    int pointer,
    Offset position, {
    required bool atFloor,
    Duration? time,
  }) {
    // A NaN here would become a NaN zoom, and NaN passes every `<` gate as
    // false (recurring bug shape 9).
    if (!_tracked.contains(pointer) || !_finite(position)) return;
    _at[pointer] = position;
    if (_tracked.length < 2) return;
    final spread = (_at[_tracked[0]]! - _at[_tracked[1]]!).distance;
    if (_reference == null) {
      if (!atFloor || !(spread > 0)) return;
      _reference = spread;
    }
    if (!(spread > 0)) return;
    final zoom = GlobeConfig.floorZoom + math.log(spread / _reference!) / math.ln2;
    if (!zoom.isFinite) return;
    _zoom = zoom;
    if (zoom < engageZoom) _engaged = true;
    if (time != null) {
      final t = time.inMicroseconds / 1e6;
      _samples.add((t, zoom));
      _samples.removeWhere((s) => s.$1 < t - _window);
    }
  }

  /// A finger lifted. The pinch ends at the first of its two fingers to lift:
  /// one finger left is a drag, not a pinch.
  PinchEnd up(int pointer) => _end(pointer, cancelled: false);

  /// The system took the pointer away: the traveller did not choose where
  /// to stop.
  PinchEnd cancel(int pointer) => _end(pointer, cancelled: true);

  void reset() {
    _tracked.clear();
    _at.clear();
    _samples.clear();
    _reference = null;
    _zoom = null;
    _engaged = false;
  }

  PinchEnd _end(int pointer, {required bool cancelled}) {
    if (!_tracked.contains(pointer)) {
      return (engaged: false, cancelled: false, zoomVelocity: 0);
    }
    final engaged = _engaged;
    final velocity = _velocity;
    reset();
    return (engaged: engaged, cancelled: cancelled, zoomVelocity: velocity);
  }

  /// Zoom per second over the last [_window]: the speed the fingers had as
  /// they lifted, not over the whole pinch.
  double get _velocity {
    if (_samples.length < 2) return 0;
    final first = _samples.first, last = _samples.last;
    final dt = last.$1 - first.$1;
    if (!(dt > 0.008)) return 0;
    final v = (last.$2 - first.$2) / dt;
    return v.isFinite ? v : 0;
  }

  static bool _finite(Offset p) => p.dx.isFinite && p.dy.isFinite;
}
