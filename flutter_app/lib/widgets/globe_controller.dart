import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../app_theme.dart';
import '../services/globe_geometry.dart';
import 'globe_config.dart';

/// Where the globe is in its life on screen.
enum GlobePhase {
  /// Not on screen; the map is all there is.
  hidden,

  /// Coming in over the map: under the fingers, or settling after them.
  entering,

  /// On screen and the traveller's to turn and pinch.
  shown,

  /// Handing back to the map, which is already where it will be.
  leaving,
}

enum _Morph { none, enter, leave, settle }

/// The globe's camera, its morphs to and from the flat map, and its own
/// gestures. Explore owns one and drives it; [GlobeView] paints it.
///
/// Every animation here starts from the value on screen and can be stopped
/// where it is (apple-design: interruptible, presentation value), and none of
/// them runs unless something is moving. An idle globe has no ticker at all:
/// Explore lives in the tab stack and is never disposed, so anything left
/// ticking here would tick for the life of the process (recurring bug 8).
class GlobeController extends ChangeNotifier {
  GlobeController({required TickerProvider vsync, this.onExitRequested})
      : _morph = AnimationController.unbounded(vsync: vsync),
        _spin = AnimationController.unbounded(vsync: vsync),
        _zoom = AnimationController.unbounded(vsync: vsync) {
    _morph.addListener(_onMorphTick);
    _spin.addListener(_onSpinTick);
    _zoom.addListener(_onZoomTick);
  }

  /// The traveller pinched (or pressed +) the globe past its largest size:
  /// they want the map back, centred where the globe is looking. Called once
  /// per time on screen; Explore answers with [beginLeave].
  void Function(double lat, double lon)? onExitRequested;

  /// Critically damped, response 0.4 s: apple-design's default for moving
  /// something into place. No overshoot: a globe bouncing past its resting
  /// size would read as the map hesitating.
  static final SpringDescription _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: math.pow(2 * math.pi / 0.4, 2).toDouble(),
    ratio: 1,
  );

  final AnimationController _morph;
  final AnimationController _spin;
  final AnimationController _zoom;
  final ValueNotifier<GlobePhase> _phase = ValueNotifier(GlobePhase.hidden);

  GlobeCamera _camera =
      const GlobeCamera(lat: 0, lon: 0, radius: 0, disc: Offset.zero);
  double _alpha = 0;
  Size _size = Size.zero;
  Offset _restDisc = Offset.zero;
  double _restRadius = 0;
  bool _active = true;

  /// Reduced motion: automatic morphs become a short fade with the camera
  /// already at its destination, and a flick does not spin on.
  bool calm = false;

  _Morph _kind = _Morph.none;
  GlobeCamera? _from;
  GlobeCamera? _to;
  double _t = 0;
  bool _settling = false;
  bool _cancelling = false;
  bool _fadeOnly = false;
  GlobeCamera? _fadeCamera;
  double _fromAlpha = 0;
  double _toAlpha = 0;

  double? _gestureRaw;
  double _zoomTarget = 0;
  bool _exitFired = false;
  Offset _spinDir = Offset.zero;
  double _spinLast = 0;

  GlobePhase get phase => _phase.value;
  ValueListenable<GlobePhase> get phaseListenable => _phase;
  GlobeCamera get camera => _camera;
  double get alpha => _alpha;
  bool get visible => phase != GlobePhase.hidden;

  /// The globe is opaque over the whole map, so the map need not be painted.
  /// False from the moment a cancel starts, so the map is back on stage
  /// before the globe begins to fade off it.
  bool get covers =>
      (phase == GlobePhase.shown ||
          (phase == GlobePhase.entering && !_cancelling)) &&
      _alpha >= 1;

  /// Touches belong to the globe: when shown, and while it settles after the
  /// fingers let go, so a new touch can catch it mid-flight. Never while it
  /// leaves: a touch then belongs to the map, which is already in place.
  bool get interactive =>
      phase == GlobePhase.shown || (_kind == _Morph.enter && _settling);

  /// Something is animating: a morph, a spin-out, a size spring. A touch
  /// that lands now stops it, and only stops it.
  bool get moving =>
      _morph.isAnimating || _spin.isAnimating || _zoom.isAnimating;

  double get restRadius => _restRadius;
  Offset get restDisc => _restDisc;
  double get _minRadius => _restRadius * GlobeConfig.minRadiusFactor;
  double get _exitRadius => _restRadius * GlobeConfig.exitRadiusFactor;

  /// Explore is off screen: finish whatever is moving at its end state and
  /// stop ticking. Something asked for while inactive lands at once.
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    if (value) return;
    _spin.stop();
    if (_zoom.isAnimating) {
      _zoom.stop();
      _setRadius(_zoomTarget);
    }
    if (_morph.isAnimating) {
      _morph.stop();
      _finishMorph();
    }
  }

  /// Where the globe rests: centred in the band the search chips and the
  /// places list leave clear, 45% of its shorter side as radius. Called from
  /// layout, so it never notifies.
  void layout(Size size, {double top = 0, double bottom = 0}) {
    // Non-finite insets would make clamp throw; keep the last good layout.
    if (!(size.width > 0) || !(size.height > 0)) return;
    if (!top.isFinite || !bottom.isFinite) return;
    var bandTop = top.clamp(0.0, size.height);
    var bandBottom = (size.height - bottom).clamp(bandTop, size.height);
    // A list pulled right up leaves no band worth centring in; the globe
    // then rests in the middle of the page, under the list.
    if (bandBottom - bandTop < size.height * 0.25) {
      bandTop = 0;
      bandBottom = size.height;
    }
    final band = bandBottom - bandTop;
    _size = size;
    _restDisc = Offset(size.width / 2, bandTop + band / 2);
    _restRadius = 0.45 * math.min(size.width, band);
    // Settled: the disc follows the band (a rotation, the list moving).
    // While it is still settling it is aimed at [_restDisc] each tick.
    if (phase == GlobePhase.shown && _kind == _Morph.none) {
      _camera = _camera.copyWith(disc: _restDisc);
    }
  }

  // ---------------------------------------------------------------- entering

  /// The globe appears exactly where the map is: centred on the map's centre,
  /// at the radius whose ground scale matches the map's zoom there, turned as
  /// the map is turned, and fully transparent. Only a hidden globe can begin.
  void beginEnter({
    required double lat,
    required double lon,
    required double mapZoom,
    double mapRotation = 0,
  }) {
    if (phase != GlobePhase.hidden || !(_restRadius > 0)) return;
    if (!lat.isFinite ||
        !lon.isFinite ||
        !mapZoom.isFinite ||
        !mapRotation.isFinite) {
      return;
    }
    _stopAll();
    final la = clampLat(lat);
    final lo = wrapLon(lon);
    // Capped so the first frame's numbers stay sane over a pole; at that
    // size the texture is a blur under a nearly transparent globe anyway.
    _from = GlobeCamera(
      lat: la,
      lon: lo,
      radius: math.min(radiusForZoom(mapZoom, la), _restRadius * 8),
      disc: _size.center(Offset.zero),
      roll: mapRotation,
    );
    _to = GlobeCamera(lat: la, lon: lo, radius: _restRadius, disc: _restDisc);
    _kind = _Morph.enter;
    _settling = false;
    _cancelling = false;
    _fadeOnly = false;
    _phase.value = GlobePhase.entering;
    _applyMorph(0);
  }

  /// Follows the fingers: 0 is the map's last frame, 1 the globe at rest.
  void setEnterProgress(double t) {
    if (_kind != _Morph.enter || _settling || _cancelling || !t.isFinite) {
      return;
    }
    _morph.stop();
    _applyMorph(t.clamp(0.0, 1.0));
  }

  /// The fingers let go wanting the globe: spring the rest of the way, from
  /// where it is and at the speed it was moving.
  void settleEnter({double velocity = 0}) {
    if (_kind != _Morph.enter || _settling) return;
    _settling = true;
    _cancelling = false;
    if (calm) {
      _fade(camera: _to!, toAlpha: 1);
    } else {
      _runSpring(_t, 1, velocity.isFinite ? velocity : 0);
    }
  }

  /// The fingers let go wanting the map: the globe goes back the way it came.
  void cancelEnter() {
    if (_kind != _Morph.enter || _cancelling) return;
    _cancelling = true;
    _settling = false;
    if (calm) {
      _fade(camera: _camera, toAlpha: 0);
    } else {
      _runSpring(_t, 0, 0);
    }
  }

  /// The − button at the map's floor: the same morph, played by itself.
  void enterAnimated({
    required double lat,
    required double lon,
    required double mapZoom,
    double mapRotation = 0,
  }) {
    beginEnter(lat: lat, lon: lon, mapZoom: mapZoom, mapRotation: mapRotation);
    if (_kind == _Morph.enter) settleEnter();
  }

  // ----------------------------------------------------------------- leaving

  /// Hand back to the map, which the caller has already moved to the target.
  /// The globe turns to face the target, grows towards the map's scale there
  /// and fades as it goes, the reverse of the way in (apple-design: leave by
  /// the path you came). Asking again mid-flight re-aims from where it is.
  void beginLeave({
    required double lat,
    required double lon,
    required double mapZoom,
  }) {
    if (phase == GlobePhase.hidden || !(_restRadius > 0)) return;
    if (!lat.isFinite || !lon.isFinite || !mapZoom.isFinite) return;
    _stopAll();
    final la = clampLat(lat);
    _from = _camera;
    _fromAlpha = _alpha;
    _to = GlobeCamera(
      lat: la,
      lon: wrapLon(lon),
      radius: math.min(radiusForZoom(mapZoom, la), _restRadius * 6),
      disc: _size.center(Offset.zero),
    );
    _kind = _Morph.leave;
    _settling = false;
    _cancelling = false;
    _fadeOnly = false;
    _phase.value = GlobePhase.leaving;
    if (calm) {
      _fade(camera: _camera, toAlpha: 0);
    } else {
      _applyMorph(0);
      _runSpring(0, 1, 0);
    }
  }

  /// A finger came down on the globe. Whatever was moving stops where it is
  /// on screen, and the globe is the finger's.
  void interrupt() {
    _spin.stop();
    if (_zoom.isAnimating) _zoom.stop();
    if (_kind == _Morph.enter && _settling) {
      _morph.stop();
      _settling = false;
      _fadeOnly = false;
      _alpha = 1;
      _exitFired = false;
      _phase.value = GlobePhase.shown;
      // The size is the finger's now. Where the disc sits and how it is
      // turned are not, and finish settling by themselves; left where they
      // stopped, the next layout would snap them.
      if (_camera.disc == _restDisc && _camera.roll == 0) {
        _kind = _Morph.none;
      } else {
        _from = _camera;
        _kind = _Morph.settle;
        if (calm) {
          _finishMorph();
        } else {
          _runSpring(0, 1, 0);
        }
      }
      notifyListeners();
    }
  }

  /// Straight to hidden, no animation: the fallback when the globe can't
  /// draw. The map is underneath and on stage the moment this notifies.
  void hide() {
    _stopAll();
    _kind = _Morph.none;
    _settling = false;
    _cancelling = false;
    _fadeOnly = false;
    _alpha = 0;
    _phase.value = GlobePhase.hidden;
    notifyListeners();
  }

  // ---------------------------------------------------------------- gestures

  void dragBy(Offset delta) {
    if (phase != GlobePhase.shown) return;
    _spin.stop();
    _camera = _turn(_camera, delta);
    notifyListeners();
  }

  /// Hands the release velocity to a friction spin, so a flick throws the
  /// globe on rather than stopping dead under the lifted finger.
  void endDrag(Offset velocity) {
    if (phase != GlobePhase.shown || calm) return;
    final speed = velocity.distance;
    // An infinite speed would pass a plain `< 30` test and coast forever.
    if (!speed.isFinite || speed < 30) return;
    _spinDir = velocity / speed;
    _spinLast = 0;
    // Capped as Flutter caps a fling (kMaxFlingVelocity).
    _run(_spin, FrictionSimulation(0.05, 0, math.min(speed, 8000),
        tolerance: const Tolerance(velocity: 30)), () {});
  }

  /// A pinch step: the globe's radius times [factor], measured from the
  /// radius the pinch started at, so the rubber band below the minimum is a
  /// function of how far the fingers went, not of how many frames it took.
  void scaleBy(double factor) {
    if (phase != GlobePhase.shown || !(factor > 0) || !factor.isFinite) return;
    _zoom.stop();
    _spin.stop();
    final old = _camera.radius;
    final raw = (_gestureRaw ?? old) * factor;
    _gestureRaw = raw;
    final min = _minRadius;
    // Resists rather than stops (apple-design: rubber-band at a boundary).
    final r = raw < min ? min - (min - raw) * 0.35 : raw;
    _setRadius(r);
    _maybeExit(old, r);
  }

  void endScale() {
    _gestureRaw = null;
    if (phase != GlobePhase.shown) return;
    final r = _camera.radius;
    final target = r.clamp(_minRadius, _exitRadius);
    if (target != r) _animateRadius(target);
  }

  /// The map's + and − buttons while the globe is up. + past the largest
  /// size hands back to the map; − stops at the smallest.
  void zoomStep(int direction) {
    if (phase != GlobePhase.shown || direction == 0) return;
    _spin.stop();
    final from = _zoom.isAnimating ? _zoomTarget : _camera.radius;
    var target = direction > 0 ? from * 1.6 : from / 1.6;
    if (direction > 0 && target > _exitRadius) {
      _maybeExit(_exitRadius, target);
      return;
    }
    if (target < _minRadius) target = _minRadius;
    _animateRadius(target);
  }

  // --------------------------------------------------------------- internals

  void _maybeExit(double before, double after) {
    if (_exitFired || !(before <= _exitRadius) || !(after > _exitRadius)) {
      return;
    }
    _exitFired = true;
    onExitRequested?.call(_camera.lat, _camera.lon);
  }

  void _setRadius(double r) {
    if (!r.isFinite) return;
    _camera = _camera.copyWith(radius: r);
    notifyListeners();
  }

  void _animateRadius(double target) {
    _zoomTarget = target;
    if (calm || !_active) {
      _zoom.stop();
      _setRadius(target);
      return;
    }
    final from = _camera.radius;
    _zoom.value = from;
    _zoom
        .animateWith(SpringSimulation(_spring, from, target, 0,
            tolerance: const Tolerance(distance: 0.01, velocity: 0.5)))
        .then((_) => _setRadius(target));
  }

  void _onZoomTick() {
    if (!_zoom.isAnimating) return;
    _setRadius(_zoom.value);
  }

  void _onSpinTick() {
    final v = _spin.value;
    final step = v - _spinLast;
    _spinLast = v;
    _camera = _turn(_camera, _spinDir * step);
    notifyListeners();
  }

  void _onMorphTick() {
    if (_kind == _Morph.none) return;
    _applyMorph(_morph.value);
  }

  void _applyMorph(double t) {
    _t = t;
    if (_fadeOnly) {
      _camera = _fadeCamera!;
      _alpha = lerpDouble(_fromAlpha, _toAlpha, t.clamp(0.0, 1.0))!;
    } else if (_kind == _Morph.enter) {
      final from = _from!, to = _to!;
      _camera = GlobeCamera(
        lat: to.lat,
        lon: to.lon,
        radius: morphRadius(t, from.radius, to.radius),
        disc: Offset.lerp(from.disc, to.disc, t.clamp(0.0, 1.0))!,
        roll: lerpDouble(from.roll, to.roll, t.clamp(0.0, 1.0))!,
      );
      // Opaque by 30% of the way: the map is hidden early, so most of the
      // morph is the globe itself shrinking, not two pictures overlaid.
      _alpha = (t / 0.3).clamp(0.0, 1.0);
    } else if (_kind == _Morph.leave) {
      final from = _from!, to = _to!;
      final u = t.clamp(0.0, 1.0);
      final centre = _slerp(from.lat, from.lon, to.lat, to.lon, u);
      _camera = GlobeCamera(
        lat: centre.lat,
        lon: centre.lon,
        radius: morphRadius(u, from.radius, to.radius),
        disc: Offset.lerp(from.disc, to.disc, u)!,
        roll: lerpDouble(from.roll, to.roll, u)!,
      );
      // Holds for the first fifth, so the turn towards the target is seen,
      // then fades out by four fifths, before the blur of the texture at
      // map scale could be.
      _alpha = _fromAlpha * (1 - ((u - 0.2) / 0.6).clamp(0.0, 1.0));
    } else if (_kind == _Morph.settle) {
      // Only the disc and the twist: the size and the view are the
      // finger's, so they are read from the camera, not from [_from].
      final u = t.clamp(0.0, 1.0);
      _camera = _camera.copyWith(
        disc: Offset.lerp(_from!.disc, _restDisc, u),
        roll: lerpDouble(_from!.roll, 0, u),
      );
    }
    notifyListeners();
  }

  void _fade({required GlobeCamera camera, required double toAlpha}) {
    _fadeOnly = true;
    _fadeCamera = camera;
    _fromAlpha = _alpha;
    _toAlpha = toAlpha;
    if (!_active) {
      _finishMorph();
      return;
    }
    _morph.value = 0;
    _morph
        .animateTo(1, duration: GoYoMotion.quick, curve: Curves.linear)
        .then((_) => _finishMorph());
  }

  void _runSpring(double from, double to, double velocity) {
    _run(_morph, SpringSimulation(_spring, from, to, velocity), _finishMorph);
  }

  /// Starts [sim] on [controller], or, while Explore is off screen, skips
  /// straight to [done]: nothing ticks for a page nobody can see.
  void _run(AnimationController controller, Simulation sim, VoidCallback done) {
    if (!_active) {
      done();
      return;
    }
    // A TickerFuture completes only when the animation runs to its end; one
    // stopped by a touch or by another morph never calls [done].
    controller.animateWith(sim).then((_) => done());
  }

  void _finishMorph() {
    if (_kind == _Morph.settle) {
      _kind = _Morph.none;
      _camera = _camera.copyWith(disc: _restDisc, roll: 0);
      notifyListeners();
    } else if (_kind == _Morph.enter && !_cancelling) {
      _kind = _Morph.none;
      _settling = false;
      _fadeOnly = false;
      _camera = _to!;
      _alpha = 1;
      _exitFired = false;
      _phase.value = GlobePhase.shown;
      notifyListeners();
    } else if (_kind != _Morph.none) {
      _kind = _Morph.none;
      _settling = false;
      _cancelling = false;
      _fadeOnly = false;
      _alpha = 0;
      _phase.value = GlobePhase.hidden;
      notifyListeners();
    }
  }

  void _stopAll() {
    _morph.stop();
    _spin.stop();
    _zoom.stop();
    _gestureRaw = null;
  }

  /// The great-circle path between two centres, so a long hand-back (the UK
  /// to Sydney) turns the globe the short way, at an even pace.
  static ({double lat, double lon}) _slerp(
      double lat1, double lon1, double lat2, double lon2, double t) {
    const deg = math.pi / 180;
    (double, double, double) unit(double la, double lo) => (
          math.cos(la * deg) * math.sin(lo * deg),
          math.sin(la * deg),
          math.cos(la * deg) * math.cos(lo * deg),
        );
    final a = unit(lat1, lon1), b = unit(lat2, lon2);
    final dot = (a.$1 * b.$1 + a.$2 * b.$2 + a.$3 * b.$3).clamp(-1.0, 1.0);
    final omega = math.acos(dot);
    if (omega < 1e-9) return (lat: lat2, lon: lon2);
    final so = math.sin(omega);
    if (so < 1e-6) {
      // Antipodes: every great circle is as short as the next, so go by
      // latitude and the shorter way round in longitude.
      var dLon = wrapLon(lon2 - lon1);
      return (lat: lat1 + (lat2 - lat1) * t, lon: wrapLon(lon1 + dLon * t));
    }
    final wa = math.sin((1 - t) * omega) / so;
    final wb = math.sin(t * omega) / so;
    final x = wa * a.$1 + wb * b.$1;
    final y = wa * a.$2 + wb * b.$2;
    final z = wa * a.$3 + wb * b.$3;
    return (
      lat: math.asin(y.clamp(-1.0, 1.0)) / deg,
      lon: wrapLon(math.atan2(x, z) / deg),
    );
  }

  @override
  void dispose() {
    _morph.dispose();
    _spin.dispose();
    _zoom.dispose();
    _phase.dispose();
    super.dispose();
  }
}

/// The geometry's [dragBy], which the controller's own method of that name
/// hides inside the class.
GlobeCamera _turn(GlobeCamera cam, Offset delta) => dragBy(cam, delta);
