import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../app_theme.dart';
import '../services/earth_projection.dart';
import '../services/globe_geometry.dart'
    show radiusForZoom, wrapLon, zoomForRadius;
import 'globe_config.dart';

/// Where the Earth surface is in its life on screen.
enum GlobePhase {
  /// Not drawn; the map is all there is.
  hidden,

  /// Drawn over the map, which is not painted, and the traveller's to turn
  /// and pinch.
  shown,

  /// Handing back: still drawn, over a map that is already where it will be
  /// and on stage underneath, so a touch now belongs to the map.
  leaving,
}

/// Called when the surface comes up to the map's floor: Explore puts the map
/// at [camera] and hands back to it. [flight] is true only when an unbroken
/// [GlobeController.flyTo] got there, so Explore knows its target still
/// stands.
typedef GlobeFloorCallback = void Function(
  EarthCamera camera, {
  required bool flight,
});

/// The one camera below the map's floor, and how it moves.
///
/// It stores a free centre, a zoom, and the map's bearing at take-over; the
/// camera drawn is a pure function of those and the layout ([cameraFor]), so
/// any zoom path played backwards gives the same frames:
/// - from zoom 3 up the centre place sits in the middle of the viewport, as
///   flutter_map's does; between zoom 3 and the resting size it slides down
///   into the band the search chips and the list leave clear;
/// - the bearing unwinds over the same stretch, so north comes up as the
///   globe forms, and once the globe has rested north up it stays cleared;
/// - between zoom 3 and 4 the centre eases into the range the map accepts at
///   its floor, so the map takes over a camera it would not move.
///
/// Every animation starts from the value on screen and stops where it is
/// when a finger lands (apple-design: interruptible, presentation value).
/// None runs unless something moves: Explore lives in the tab stack and is
/// never disposed, so anything left ticking here would tick for the life of
/// the process (recurring bug 8).
class GlobeController extends ChangeNotifier {
  GlobeController({required TickerProvider vsync, this.onFloor})
      : _zoomAnim = AnimationController.unbounded(vsync: vsync),
        _spin = AnimationController.unbounded(vsync: vsync),
        _flight = AnimationController.unbounded(vsync: vsync),
        _fade = AnimationController(vsync: vsync) {
    _zoomAnim.addListener(_onZoomTick);
    _spin.addListener(_onSpinTick);
    _flight.addListener(_onFlightTick);
    _fade.addListener(_onFadeTick);
  }

  GlobeFloorCallback? onFloor;

  /// Critically damped, response 0.4 s: apple-design's default for moving
  /// something into place. No overshoot: a curl bouncing past the flat map
  /// would show the swap.
  static final SpringDescription _spring = _response(0.4);

  /// A flight crosses the world, so it takes a little longer to settle.
  static final SpringDescription _flightSpring = _response(0.5);

  static SpringDescription _response(double seconds) =>
      SpringDescription.withDampingRatio(
        mass: 1,
        stiffness: math.pow(2 * math.pi / seconds, 2).toDouble(),
        ratio: 1,
      );

  /// Zoom per zoom/s of release speed that a settle carries on for:
  /// apple-design's projection at a deceleration rate of 0.995.
  static const double _projection = 0.2;

  /// Slower than this, zoom/s, a release is still: the nearer end wins.
  static const double _stillSpeed = 0.25;

  final AnimationController _zoomAnim;
  final AnimationController _spin;
  final AnimationController _flight;
  final AnimationController _fade;

  GlobePhase _phase = GlobePhase.hidden;
  double _lat = 0;
  double _lon = 0;
  double _zoom = kEarthBandTop;

  /// The map's bearing at take-over, degrees; drawn unwinding to north up.
  double _beta = 0;
  double _alpha = 1;

  Size? _size;
  double _top = 0;
  double _bottom = 0;
  bool _active = true;

  /// Reduced motion: what the buttons and code play becomes a short
  /// crossfade with the camera already at its destination, a release lands
  /// where it is going, and a flick does not spin on.
  bool calm = false;

  // The fingers on the surface (grab/follow/letGo), or on the map past its
  // floor (pinchTo/settle).
  bool _gesture = false;
  ({double lat, double lon})? _held;

  /// A pinch lost a finger and has not settled: its zoom speed then. The
  /// finger left either moves, and lets go as a drag, or lifts still, and
  /// only [fingersUp] hears of it.
  double? _unsettled;
  bool _gBand = false;
  double _gZoom0 = 0;
  double _gRadius0 = 0;
  double _gScale0 = 1;
  double _gScale = 1;
  Offset _gFocal = Offset.zero;

  double _zoomTarget = 0;
  Offset _spinDir = Offset.zero;
  double _spinLast = 0;
  double _spinRadius = 0;
  ({double lat, double lon}) _flyFrom = (lat: 0, lon: 0);
  ({double lat, double lon}) _flyTo = (lat: 0, lon: 0);
  double _flyZoom0 = 0;
  double _fadeFrom = 1;
  double _fadeTarget = 1;
  VoidCallback? _fadeDone;

  GlobePhase get phase => _phase;
  bool get visible => _phase != GlobePhase.hidden;

  /// 1 except in a reduced-motion crossfade.
  double get alpha => _alpha;

  /// The surface is opaque over the whole map, so the map need not be
  /// painted.
  bool get covers => _phase == GlobePhase.shown && _alpha >= 1;

  /// Touches belong to the surface.
  bool get interactive => _phase == GlobePhase.shown;

  /// Something is animating. A touch that lands now stops it, and only stops
  /// it.
  bool get moving =>
      _zoomAnim.isAnimating ||
      _spin.isAnimating ||
      _flight.isAnimating ||
      _fade.isAnimating;

  /// The zoom: flutter_map's, so 4 is the map's floor and the curl is done
  /// by 3.
  double get zoom => _zoom;

  /// The camera for the last layout; null before the first.
  EarthCamera? get camera {
    final size = _size;
    return size == null ? null : cameraFor(size);
  }

  double get restRadius {
    final size = _size;
    return size == null ? 0 : _restFor(size).radius;
  }

  Offset get restAnchor {
    final size = _size;
    return size == null ? Offset.zero : _restFor(size).anchor;
  }

  /// The zoom at which the globe here is at its resting size.
  double get restZoom => _restZoomAt(_lat);

  /// Explore is off screen: whatever is moving lands at its end and stops
  /// ticking. Something asked for while inactive lands at once.
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    if (value) return;
    _spin.stop();
    if (_zoomAnim.isAnimating) {
      _zoomAnim.stop();
      _landZoom();
    }
    if (_flight.isAnimating) {
      _flight.stop();
      _landFlight();
    }
    if (_fade.isAnimating) {
      _fade.stop();
      _landFade();
    }
  }

  /// The viewport, and the band the globe rests in: below the chips, [top]
  /// from the top, and above the list, [bottom] from the bottom. Called from
  /// layout, so it never notifies; the camera follows on the next paint.
  void layout(Size size, {double top = 0, double bottom = 0}) {
    if (!(size.width > 0) || !(size.height > 0)) return;
    if (!size.width.isFinite || !size.height.isFinite) return;
    if (!top.isFinite || !bottom.isFinite) return;
    _size = size;
    _top = top;
    _bottom = bottom;
  }

  // ------------------------------------------------------------------ camera

  /// The camera drawn in a viewport of [size].
  EarthCamera cameraFor(Size size) => _cameraAt(_lat, _lon, _zoom, size);

  EarthCamera _cameraAt(double lat, double lon, double zoom, Size size) {
    final w = _restWeight(lat, zoom, size);
    final bearing = _beta * (1 - w);
    var la = lat, lo = lon;
    final s = _smooth(zoom - kEarthBandBottom);
    if (s > 0) {
      final floor = centreAtFloor(lat, lon, size, bearing: bearing);
      if (floor != null) {
        la = lat + (floor.lat - lat) * s;
        lo = lon + (floor.lon - lon) * s;
      }
    }
    return EarthCamera(
      lat: la,
      lon: lo,
      zoom: zoom,
      bearing: bearing,
      size: size,
      anchor: w > 0
          ? Offset.lerp(size.center(Offset.zero), _restFor(size).anchor, w)
          : null,
    );
  }

  /// How far the globe has come to rest: 0 from zoom 3 up, where the map
  /// could be on screen and so must be centred, 1 at the resting size and
  /// below, smoothstep in zoom between.
  double _restWeight(double lat, double zoom, Size size) {
    if (!(zoom < kEarthBandBottom)) return 0;
    final restZ = zoomForRadius(_restFor(size).radius, lat);
    final span = kEarthBandBottom - restZ;
    if (!(span > 0)) return 1;
    return _smooth((kEarthBandBottom - zoom) / span);
  }

  /// Where the globe rests: centred in the band the search chips and the
  /// places list leave clear, [GlobeConfig.restRadiusShare] of its shorter
  /// side as radius, and never as big as the zoom-3 globe at the equator, so
  /// resting is never half curled anywhere on Earth.
  ({Offset anchor, double radius}) _restFor(Size size) {
    var bandTop = _top.clamp(0.0, size.height);
    var bandBottom = (size.height - _bottom).clamp(bandTop, size.height);
    // A list pulled right up leaves no band worth centring in; the globe
    // then rests in the middle of the page, under the list.
    if (bandBottom - bandTop < size.height * 0.25) {
      bandTop = 0;
      bandBottom = size.height;
    }
    final band = bandBottom - bandTop;
    return (
      anchor: Offset(size.width / 2, bandTop + band / 2),
      radius: math.min(
        GlobeConfig.restRadiusShare * math.min(size.width, band),
        GlobeConfig.restRadiusCap * radiusForZoom(kEarthBandBottom, 0),
      ),
    );
  }

  double _restZoomAt(double lat) => zoomForRadius(restRadius, lat);

  double _minZoomAt(double lat) =>
      zoomForRadius(restRadius * GlobeConfig.minRadiusFactor, lat);

  // ---------------------------------------------------------- from the map

  /// The map hands over at its floor: the surface is drawn as exactly the
  /// map's picture, centred where it is, at zoom 4, turned as it is turned.
  /// Also takes it back from a hand-back still under way.
  void takeOver({
    required double lat,
    required double lon,
    required double bearing,
  }) {
    if (!lat.isFinite || !lon.isFinite || !bearing.isFinite) return;
    if (_phase == GlobePhase.shown) return;
    _stopAll();
    _fade.stop();
    _lat = lat;
    _lon = wrapLon(lon);
    _beta = bearing;
    _zoom = kEarthBandTop;
    _alpha = 1;
    _phase = GlobePhase.shown;
    notifyListeners();
  }

  /// A pinch on the map carried on past its floor: the surface at [zoom],
  /// with the place that was under the fingers ([focal]) when it began still
  /// under them, as the map keeps it.
  void pinchTo(double zoom, Offset focal) {
    if (_phase != GlobePhase.shown || !zoom.isFinite || !_finite(focal)) {
      return;
    }
    final size = _size;
    if (size == null) return;
    _stopAll();
    _held ??= placeAt(focal, cameraFor(size));
    _setZoom(_rubber(math.min(zoom, kEarthBandTop)));
    _holdUnder(focal);
    notifyListeners();
  }

  /// That pinch let go, closing or opening at [zoomVelocity] zoom/s.
  void settle({double zoomVelocity = 0}) {
    _held = null;
    if (_phase != GlobePhase.shown) return;
    _settleZoom(zoomVelocity.isFinite ? zoomVelocity : 0);
  }

  /// − at the map's floor: the whole Earth, in one press, from the map's own
  /// picture (decision 3).
  void enterAnimated({
    required double lat,
    required double lon,
    double bearing = 0,
  }) {
    if (_phase == GlobePhase.shown) return;
    takeOver(lat: lat, lon: lon, bearing: bearing);
    if (_phase != GlobePhase.shown) return;
    final target = restZoom;
    if (calm) {
      _setZoom(target);
      _alpha = 0;
      notifyListeners();
      _fadeTo(1);
      return;
    }
    _animateZoom(target);
  }

  // ------------------------------------------------------------- to the map

  /// Explore has put the map where the surface is and shown it underneath:
  /// the surface stays drawn over it, untouchable, until [hide], or under
  /// reduced motion fades off it first.
  void handBack() {
    if (_phase != GlobePhase.shown) return;
    _stopAll();
    _phase = GlobePhase.leaving;
    notifyListeners();
    if (calm) _fadeTo(0, done: hide);
  }

  /// Straight to hidden, no animation: the end of a hand-back, and the
  /// fallback when the surface can't draw. The map is underneath and on
  /// stage the moment this notifies.
  void hide() {
    _stopAll();
    _unsettled = null;
    _fade.stop();
    _fadeDone = null;
    _alpha = 1;
    if (_phase == GlobePhase.hidden) return;
    _phase = GlobePhase.hidden;
    notifyListeners();
  }

  /// The map's + and −: a zoom step each, as on the map. + stops at the
  /// floor, where the map takes over; − stops at the smallest globe.
  void zoomStep(int direction) {
    if (_phase != GlobePhase.shown || direction == 0) return;
    _spin.stop();
    _flight.stop();
    final from = _zoomAnim.isAnimating ? _zoomTarget : _zoom;
    final target = (from + direction.sign)
        .clamp(_minZoomAt(_lat), kEarthBandTop)
        .toDouble();
    _animateZoom(target);
  }

  /// Code wants the map somewhere (search, a deep link, a cluster): turn the
  /// short way round to it and climb to the floor, where the map takes over
  /// and goes on to its own zoom.
  void flyTo({required double lat, required double lon}) {
    if (_phase != GlobePhase.shown || !lat.isFinite || !lon.isFinite) return;
    _stopAll();
    _flyFrom = (lat: _lat, lon: _lon);
    _flyTo = (lat: lat.clamp(-kMercatorMaxLat, kMercatorMaxLat), lon: wrapLon(lon));
    _flyZoom0 = _zoom;
    if (calm || !_active) {
      _landFlight();
      return;
    }
    _flight.value = 0;
    _flight
        .animateWith(SpringSimulation(_flightSpring, 0, 1, 0,
            tolerance: const Tolerance(distance: 1e-4, velocity: 1e-3)))
        .then((_) => _landFlight());
  }

  // ---------------------------------------------------------------- gestures

  /// A finger came down on the surface. Whatever was moving stops where it
  /// is on screen, and the surface is the finger's.
  void interrupt() {
    _stopAll();
    _unsettled = null;
    if (_fade.isAnimating && _fadeTarget == 1) {
      _fade.stop();
      _landFade();
    }
  }

  /// The surface's own gesture began at [focal].
  void grab(Offset focal) {
    if (_phase != GlobePhase.shown || !_finite(focal)) return;
    final size = _size;
    if (size == null) return;
    interrupt();
    final cam = cameraFor(size);
    _gesture = true;
    // A drag carrying on from a pinch lets go for both.
    _unsettled = null;
    _held = placeAt(focal, cam);
    _gBand = _zoom > kEarthBandBottom;
    _gZoom0 = _zoom;
    _gRadius0 = cam.radius;
    _gScale0 = 1;
    _gScale = 1;
    _gFocal = focal;
  }

  /// The fingers are at [focal], spread [scale] times what they were at the
  /// grab (1 for one finger).
  ///
  /// The size follows the map's law, zoom = start + log₂ scale. Where the
  /// surface is curling (above zoom 3) the place grabbed stays under the
  /// fingers; on the whole Earth a drag turns the globe by its arc length
  /// and keeps its size, so the zoom follows the latitude.
  void follow({required Offset focal, double scale = 1}) {
    if (!_gesture || _phase != GlobePhase.shown) return;
    if (!_finite(focal) || !(scale > 0) || !scale.isFinite) return;
    final size = _size;
    if (size == null) return;
    final delta = focal - _gFocal;
    _gFocal = focal;
    _gScale = scale;
    final ratio = scale / _gScale0;
    double raw;
    if (_gBand) {
      raw = _gZoom0 + math.log(ratio) / math.ln2;
      _setZoom(_rubber(raw));
      if (!(_zoom > kEarthBandBottom) || !_holdUnder(focal)) _turnBy(delta);
    } else {
      _turnBy(delta);
      raw = zoomForRadius(_gRadius0 * ratio, _lat);
      // A turn alone never curls the globe flat towards the equator.
      if (ratio == 1) raw = math.min(raw, kEarthBandBottom);
      _setZoom(_rubber(raw));
    }
    if ((raw > kEarthBandBottom) != _gBand) {
      // Across zoom 3: the other law from here on, from where it is now.
      _gBand = raw > kEarthBandBottom;
      _gScale0 = scale;
      _gZoom0 = raw;
      _gRadius0 = radiusForZoom(raw, _lat);
      _held = placeAt(focal, cameraFor(size));
    }
    notifyListeners();
  }

  /// The fingers lifted, moving at [velocity] px/s and spreading at
  /// [scaleVelocity] scale/s. A pinch losing one of its fingers
  /// ([lastFinger] false) carries on as a drag: nothing settles yet.
  void letGo({
    Offset velocity = Offset.zero,
    double scaleVelocity = 0,
    bool lastFinger = true,
  }) {
    if (!_gesture) return;
    _gesture = false;
    _held = null;
    final vz = scaleVelocity.isFinite && _gScale > 0
        ? scaleVelocity / (math.ln2 * _gScale)
        : 0.0;
    _unsettled = lastFinger ? null : vz;
    if (!lastFinger || _phase != GlobePhase.shown) return;
    _release(vz, velocity);
  }

  /// Every finger is off the surface.
  ///
  /// Flutter ends a pinch at the first finger to lift, and starts the drag
  /// that follows only once the other finger moves. Two fingers lifting
  /// together leave that drag unstarted, so nothing ever lets go and the
  /// surface would stay half curled: it settles here, as the pinch was
  /// moving. Call it once the lift has reached the gesture (a microtask
  /// after the pointer event will do).
  void fingersUp() {
    final vz = _unsettled;
    _unsettled = null;
    if (vz == null || _gesture || _phase != GlobePhase.shown) return;
    _release(vz, Offset.zero);
  }

  void _release(double vz, Offset velocity) {
    if (_zoom >= kEarthBandTop) {
      // Opened onto the flat map: the map takes over where the fingers lift.
      _reachFloor(flight: false);
      return;
    }
    if (_zoom > kEarthBandBottom || _zoom < _minZoomAt(_lat)) {
      _settleZoom(vz);
    }
    if (_zoom > kEarthBandBottom || calm) return;
    final speed = velocity.distance;
    // An infinite speed would pass a plain `< 30` test and coast forever.
    if (!speed.isFinite || speed < 30) return;
    _spinDir = velocity / speed;
    _spinLast = 0;
    _spinRadius = cameraFor(_size!).radius;
    if (!_active) return;
    // Capped as Flutter caps a fling (kMaxFlingVelocity).
    _spin.animateWith(FrictionSimulation(0.05, 0, math.min(speed, 8000),
        tolerance: const Tolerance(velocity: 30)));
  }

  // --------------------------------------------------------------- internals

  /// Let go between the map and the globe: the direction of motion decides
  /// (decision 4), and a release that is still goes to the nearer end, so the
  /// half-curled surface is only ever seen moving.
  void _settleZoom(double velocity) {
    final z = _zoom;
    final lowest = _minZoomAt(_lat);
    if (z < lowest) {
      _animateZoom(lowest, velocity: velocity);
    } else if (z > kEarthBandBottom) {
      final toMap = velocity > _stillSpeed ||
          (velocity >= -_stillSpeed && z >= kEarthBandTop - 0.5);
      _animateZoom(
        toMap
            ? kEarthBandTop
            : (z + velocity * _projection)
                .clamp(restZoom, kEarthBandBottom)
                .toDouble(),
        velocity: velocity,
      );
    }
  }

  /// Resists rather than stops past the smallest globe and the gesture's
  /// ceiling (apple-design: rubber-band at a boundary).
  double _rubber(double raw) {
    final low = _minZoomAt(_lat);
    if (raw < low) return low - (low - raw) * 0.35;
    const high = GlobeConfig.gestureCeilingZoom;
    if (raw > high) return high + (raw - high) * 0.35;
    return raw;
  }

  void _setZoom(double z) {
    if (!z.isFinite) return;
    _zoom = z;
    final size = _size;
    // Rested north up: the map's bearing is spent.
    if (_beta != 0 && size != null && _restWeight(_lat, z, size) >= 1) {
      _beta = 0;
    }
  }

  void _animateZoom(double target, {double velocity = 0}) {
    _zoomTarget = target;
    if (calm || !_active) {
      _zoomAnim.stop();
      _landZoom();
      return;
    }
    _zoomAnim.value = _zoom;
    _zoomAnim
        .animateWith(SpringSimulation(_spring, _zoom, target, velocity,
            tolerance: const Tolerance(distance: 1e-4, velocity: 1e-3)))
        .then((_) => _landZoom());
  }

  void _landZoom() {
    _setZoom(_zoomTarget);
    notifyListeners();
    if (_zoom >= kEarthBandTop) _reachFloor(flight: false);
  }

  void _onZoomTick() {
    if (!_zoomAnim.isAnimating) return;
    _setZoom(_zoomAnim.value);
    notifyListeners();
  }

  void _onSpinTick() {
    final v = _spin.value;
    final step = v - _spinLast;
    _spinLast = v;
    _turnBy(_spinDir * step);
    _setZoom(math.min(zoomForRadius(_spinRadius, _lat), kEarthBandBottom));
    notifyListeners();
  }

  void _onFlightTick() {
    if (!_flight.isAnimating) return;
    _applyFlight(_flight.value.clamp(0.0, 1.0));
    notifyListeners();
  }

  void _applyFlight(double u) {
    final c = slerpCentre(_flyFrom, _flyTo, u);
    _lat = c.lat;
    _lon = c.lon;
    _setZoom(_flyZoom0 + (kEarthBandTop - _flyZoom0) * u);
  }

  void _landFlight() {
    _lat = _flyTo.lat;
    _lon = _flyTo.lon;
    _setZoom(kEarthBandTop);
    notifyListeners();
    _reachFloor(flight: true);
  }

  void _reachFloor({required bool flight}) {
    final cam = camera;
    if (cam == null || _phase != GlobePhase.shown) return;
    onFloor?.call(cam, flight: flight);
  }

  void _fadeTo(double target, {VoidCallback? done}) {
    _fadeFrom = _alpha;
    _fadeTarget = target;
    _fadeDone = done;
    if (!_active) {
      _landFade();
      return;
    }
    _fade.value = 0;
    _fade
        .animateTo(1, duration: GoYoMotion.quick, curve: Curves.linear)
        .then((_) => _landFade());
  }

  void _onFadeTick() {
    if (!_fade.isAnimating) return;
    _alpha = lerpDouble(_fadeFrom, _fadeTarget, _fade.value)!;
    notifyListeners();
  }

  void _landFade() {
    _alpha = _fadeTarget;
    notifyListeners();
    final done = _fadeDone;
    _fadeDone = null;
    done?.call();
  }

  /// Turns the free centre so that the place held under the fingers lands
  /// at [focal]: Newton's method on the centre, starting from where it is,
  /// through the very camera that is drawn, glide and all. False, moving
  /// nothing, where no centre puts it there: the place gone over the
  /// horizon, or the centre held at the map's limits.
  bool _holdUnder(Offset focal) {
    final place = _held;
    final size = _size;
    if (place == null || size == null) return false;
    Offset? at(double lat, double lon) =>
        earthScreen(place.lat, place.lon, _cameraAt(lat, lon, _zoom, size));
    var lat = _lat, lon = _lon;
    var now = at(lat, lon);
    if (now == null) return false;
    var err = (now - focal).distanceSquared;
    const h = 1e-6;
    for (var step = 0; step < 10 && err > 1e-20; step++) {
      final a = at(lat + h, lon), b = at(lat - h, lon);
      final c = at(lat, lon + h), d = at(lat, lon - h);
      if (a == null || b == null || c == null || d == null) break;
      final j11 = (a.dx - b.dx) / (2 * h), j21 = (a.dy - b.dy) / (2 * h);
      final j12 = (c.dx - d.dx) / (2 * h), j22 = (c.dy - d.dy) / (2 * h);
      final det = j11 * j22 - j12 * j21;
      if (!(det.abs() > 1e-12)) break;
      final ex = now!.dx - focal.dx, ey = now.dy - focal.dy;
      var sLat = -(j22 * ex - j12 * ey) / det;
      var sLon = -(-j21 * ex + j11 * ey) / det;
      var better = false;
      for (var halve = 0; halve < 6; halve++) {
        final nLat = (lat + sLat).clamp(-kMercatorMaxLat, kMercatorMaxLat);
        final next = at(nLat, lon + sLon);
        if (next != null && (next - focal).distanceSquared < err) {
          lat = nLat;
          lon += sLon;
          now = next;
          err = (next - focal).distanceSquared;
          better = true;
          break;
        }
        sLat /= 2;
        sLon /= 2;
      }
      if (!better) break;
    }
    // A hundredth of a pixel: anything looser and the place slides.
    if (!(err < 1e-4)) return false;
    _lat = lat;
    _lon = wrapLon(lon);
    return true;
  }

  /// The globe's turn law: a drag turns it by its arc length, a drag down
  /// bringing the north into view (lat += dy/r), a drag right the west
  /// (lon −= dx/r), in the frame of the bearing drawn. Never pushed further
  /// past ±80° than it already is, so the poles stay in view.
  void _turnBy(Offset delta) {
    final size = _size;
    if (size == null || !_finite(delta)) return;
    final cam = cameraFor(size);
    final r = cam.radius;
    if (!(r > 0) || !r.isFinite) return;
    final b = cam.bearing * math.pi / 180;
    final cb = math.cos(b), sb = math.sin(b);
    final lx = delta.dx * cb + delta.dy * sb;
    final ly = -delta.dx * sb + delta.dy * cb;
    const deg = math.pi / 180;
    var lat = _lat + ly / r / deg;
    if (lat.abs() > 80 && lat.abs() > _lat.abs()) {
      lat = lat.sign * math.max(80.0, _lat.abs());
    }
    _lat = lat;
    _lon = wrapLon(_lon - lx / r / deg);
  }

  void _stopAll() {
    _zoomAnim.stop();
    _spin.stop();
    _flight.stop();
  }

  /// Sets the stored camera directly, for tests of what is drawn.
  @visibleForTesting
  void debugSet({double? lat, double? lon, double? zoom}) {
    if (lat != null) _lat = lat;
    if (lon != null) _lon = lon;
    if (zoom != null) _setZoom(zoom);
    notifyListeners();
  }

  @override
  void dispose() {
    _zoomAnim.dispose();
    _spin.dispose();
    _flight.dispose();
    _fade.dispose();
    super.dispose();
  }
}

double _smooth(double x) {
  if (!(x > 0)) return 0;
  if (!(x < 1)) return 1;
  return x * x * (3 - 2 * x);
}

bool _finite(Offset p) => p.dx.isFinite && p.dy.isFinite;

/// [u] of the way along the great circle from [a] to [b], so a long flight
/// (the UK to Sydney) turns the short way, at an even pace.
@visibleForTesting
({double lat, double lon}) slerpCentre(
  ({double lat, double lon}) a,
  ({double lat, double lon}) b,
  double u,
) {
  const deg = math.pi / 180;
  (double, double, double) unit(double la, double lo) => (
        math.cos(la * deg) * math.sin(lo * deg),
        math.sin(la * deg),
        math.cos(la * deg) * math.cos(lo * deg),
      );
  final p = unit(a.lat, a.lon), q = unit(b.lat, b.lon);
  final dot = (p.$1 * q.$1 + p.$2 * q.$2 + p.$3 * q.$3).clamp(-1.0, 1.0);
  final omega = math.acos(dot);
  if (omega < 1e-9) return b;
  final so = math.sin(omega);
  if (so < 1e-6) {
    // Antipodes: every great circle is as short as the next, so go by
    // latitude and the shorter way round in longitude.
    final dLon = wrapLon(b.lon - a.lon);
    return (lat: a.lat + (b.lat - a.lat) * u, lon: wrapLon(a.lon + dLon * u));
  }
  final wa = math.sin((1 - u) * omega) / so;
  final wb = math.sin(u * omega) / so;
  final x = wa * p.$1 + wb * q.$1;
  final y = wa * p.$2 + wb * q.$2;
  final z = wa * p.$3 + wb * q.$3;
  return (
    lat: math.asin(y.clamp(-1.0, 1.0)) / deg,
    lon: wrapLon(math.atan2(x, z) / deg),
  );
}
