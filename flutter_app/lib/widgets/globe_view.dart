import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:latlong2/latlong.dart';

import '../app_theme.dart';
import '../services/earth_tiles.dart';
import '../services/globe_assets.dart';
import 'earth_pins.dart';
import 'earth_surface.dart';
import 'globe_controller.dart';
import 'widget_raster.dart';

/// Every way a map pin can look, each drawn into a picture once.
final List<EarthPinLook> _looks = [
  for (final saved in [false, true])
    for (final pending in [false, true])
      for (final dimmed in [false, true])
        (saved: saved, pending: pending, dimmed: dimmed),
];

/// The Earth below the map's floor: the map's own tiles on the curling
/// surface (earth_surface.dart), with GoYo's spots and you on it, drawn as
/// pictures of Explore's own pin and puck. Explore lays it over the map,
/// inside the list sheet's clip.
///
/// While hidden it is an empty box, so the map underneath gets every touch;
/// while handing back it ignores touches, so a finger lands on the map, which
/// is already where it will be (recurring bug 7: an IgnorePointer outside, not
/// a transparent hit target).
class GlobeView extends StatefulWidget {
  const GlobeView({
    super.key,
    required this.controller,
    required this.assets,
    required this.pins,
    this.here,
    required this.pinPicture,
    this.puck,
    this.puckImage,
    required this.onMarkerTap,
    required this.onClusterTap,
    this.onCreditTap,
    this.restTop = 0,
    this.restBottom = 0,
    this.listCover,
  });

  final GlobeController controller;
  final GlobeAssets assets;
  final List<EarthPin> pins;

  /// The last GPS fix, if the traveller took one.
  final LatLng? here;

  /// Explore's map pin for a look: drawn once into a picture, in a box the
  /// size of the map's pin marker.
  final Widget Function(EarthPinLook look) pinPicture;

  /// Explore's "you are here" puck, drawn once the same way; null draws
  /// none. Drawn again when [puckImage] changes.
  final Widget? puck;

  /// The photo inside [puck], loaded before the puck is drawn, so its
  /// picture has the photo rather than the placeholder.
  final ImageProvider? puckImage;

  final void Function(int id) onMarkerTap;

  /// Several spots too close to tell apart at this size: Explore flies the
  /// map in to show them apart.
  final void Function(List<int> ids) onClusterTap;

  /// The OpenStreetMap credit was tapped: Explore opens its copyright page,
  /// as the map's own credit does.
  final VoidCallback? onCreditTap;

  /// The band the globe rests in: below the search chips, above the list.
  final double restTop, restBottom;

  /// How much of the page the list covers from the bottom, 0 to 1, as it
  /// moves: the OpenStreetMap credit sits at the very bottom of what shows,
  /// just above the list. Null keeps it above the resting band.
  final ValueListenable<double>? listCover;

  @override
  State<GlobeView> createState() => _GlobeViewState();
}

class _GlobeViewState extends State<GlobeView> {
  final _hits = _Hits();
  final _labels = <String, TextPainter>{};
  TextScaler? _labelScaler;
  Size? _size;

  int _lastPointers = 0;

  /// The fingers on the surface now, for [GlobeController.fingersUp].
  final _fingers = <int>{};

  /// The press landed on a globe in motion, so its tap stops it and opens
  /// nothing, as a moving list ignores the tap that stops it.
  bool _pressStopped = false;

  bool _pinsFailed = false;

  /// The pictures being drawn, one a frame, and what they are drawn for.
  final _drawn = <EarthPinLook, ui.Image>{};
  bool _artScheduled = false;
  int _artRun = 0;
  double? _artRatio;
  double _ratio = 1;

  @override
  void initState() {
    super.initState();
    widget.assets.addListener(_onAssets);
    widget.controller.addListener(_onCamera);
    // Assets already warm when the view arrives still need their pictures.
    if (_wanted && widget.assets.art == null) _scheduleArt();
  }

  @override
  void didUpdateWidget(GlobeView old) {
    super.didUpdateWidget(old);
    if (!identical(old.assets, widget.assets)) {
      old.assets.removeListener(_onAssets);
      widget.assets.addListener(_onAssets);
      _redrawArt();
    }
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_onCamera);
      widget.controller.addListener(_onCamera);
    }
    if (old.puckImage != widget.puckImage ||
        (old.puck == null) != (widget.puck == null)) {
      _redrawArt();
    }
  }

  /// The tiles went away (a failure, or a release) while the globe is up:
  /// the map is underneath, so hand straight back to it rather than leave a
  /// dark page with nothing drawn on it. And once the assets are warming,
  /// the pins' pictures are drawn, well before the globe is first shown.
  void _onAssets() {
    final a = widget.assets;
    if (!a.ready && widget.controller.visible) widget.controller.hide();
    if (!_wanted) {
      _cancelArt();
    } else if (a.art == null) {
      _scheduleArt();
    }
  }

  /// A pin paint threw. Reported after the frame, since failing the assets
  /// notifies, and nothing may be marked for paint in the middle of one.
  void _pinsPaintFailed(String detail) {
    if (_pinsFailed) return;
    _pinsFailed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.assets.fail(detail);
    });
  }

  bool get _wanted =>
      !widget.assets.failed && widget.assets.state != GlobeAssetState.idle;

  /// The camera moved: ask for the tiles under it.
  void _onCamera() {
    final size = _size;
    final a = widget.assets;
    if (size == null || !widget.controller.visible || !_wanted) return;
    final cam = widget.controller.cameraFor(size);
    final window = cameraWindow(cam);
    if (window == null) return;
    a.tiles.want(
      window,
      focus: worldPixel(cam.lat, cam.lon, window.z, nearLon: cam.lon),
    );
  }

  // ------------------------------------------------------------ pin pictures

  void _redrawArt() {
    _cancelArt();
    if (_wanted) _scheduleArt();
  }

  /// Stops a run of drawing, and lets go of what it had drawn so far.
  void _cancelArt() {
    _artRun++;
    _artScheduled = false;
    for (final image in _drawn.values) {
      image.dispose();
    }
    _drawn.clear();
  }

  /// A step of drawing is waiting for its frame, or under way: never two at
  /// once, or a picture would be drawn twice and one of them lost.
  void _scheduleArt() {
    if (_artScheduled) return;
    _artScheduled = true;
    final run = _artRun;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => _drawArtStep(run))
      ..ensureVisualUpdate();
  }

  /// One picture per frame, so drawing them never costs a frame its budget:
  /// the puck's photo is loaded first, then each pin look, then the puck.
  Future<void> _drawArtStep(int run) async {
    // A cancelled run's step: the run after it owns the flag.
    if (run != _artRun) return;
    var more = false;
    try {
      more = await _drawOne(run);
    } finally {
      if (run == _artRun) _artScheduled = false;
    }
    if (more && run == _artRun) _scheduleArt();
  }

  /// Draws the next picture of [run]; true while more are to come.
  Future<bool> _drawOne(int run) async {
    if (!mounted || !_wanted) return false;
    if (_drawn.isEmpty) {
      final photo = widget.puckImage;
      if (widget.puck != null && photo != null) {
        await precacheImage(photo, context);
        if (!mounted || run != _artRun || !_wanted) return false;
      }
      _artRatio = _ratio;
    }
    const pad = kPinArtPad;
    final next = _looks.where((l) => !_drawn.containsKey(l)).firstOrNull;
    if (next != null) {
      _drawn[next] = rasterizeWidget(
        context,
        SizedBox.fromSize(size: kPinBox, child: widget.pinPicture(next)),
        Size(kPinBox.width + 2 * pad, kPinBox.height + 2 * pad),
      );
      return true;
    }
    final puck = widget.puck;
    final art = EarthPinArt(
      pins: {for (final l in _looks) l: _drawn[l]!},
      puck: puck == null
          ? null
          : rasterizeWidget(
              context,
              SizedBox.fromSize(size: kPuckBox, child: puck),
              Size(kPuckBox.width + 2 * pad, kPuckBox.height + 2 * pad),
            ),
      pad: pad,
    );
    _drawn.clear();
    widget.assets.art = art;
    return false;
  }

  // ---------------------------------------------------------------- badges

  /// The badges follow the text size, up to a point: past 1.3 a count no
  /// longer fits its circle. Read in build, never from inside the paint.
  void _useScaler(TextScaler scaler) {
    if (scaler == _labelScaler) return;
    for (final p in _labels.values) {
      p.dispose();
    }
    _labels.clear();
    _labelScaler = scaler;
  }

  /// Count badges, laid out once per count rather than once per frame.
  TextPainter _label(int count) {
    final text = count > 99 ? '99+' : '$count';
    final scaler = _labelScaler ?? TextScaler.noScaling;
    return _labels.putIfAbsent(
      text,
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: GoYoType.caption.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout(),
    );
  }

  // --------------------------------------------------------------- gestures

  void _onPointerDown(PointerDownEvent e) {
    _fingers.add(e.pointer);
    final c = widget.controller;
    _pressStopped = c.moving;
    c.interrupt();
  }

  void _onPointerUp(PointerEvent e) {
    if (!_fingers.remove(e.pointer) || _fingers.isNotEmpty) return;
    // After the gesture has heard this lift too: it reaches the recognizers
    // later in the same dispatch, and may let go itself.
    scheduleMicrotask(() {
      if (mounted && _fingers.isEmpty) widget.controller.fingersUp();
    });
  }

  void _onTapUp(TapUpDetails d) {
    if (_pressStopped) return;
    final hit = _hits.layout.hit(d.localPosition);
    if (hit == null) return;
    if (hit.cluster) {
      widget.onClusterTap(hit.ids);
    } else {
      widget.onMarkerTap(hit.ids.single);
    }
  }

  void _onScaleStart(ScaleStartDetails d) {
    widget.controller.grab(d.localFocalPoint);
    _lastPointers = d.pointerCount;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    _lastPointers = d.pointerCount;
    widget.controller.follow(focal: d.localFocalPoint, scale: d.scale);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    // A pinch losing one of its fingers carries on as a drag, and only a
    // drag throws the globe: two fingers lifting together leave it still.
    widget.controller.letGo(
      velocity: _lastPointers <= 1 ? d.velocity.pixelsPerSecond : Offset.zero,
      scaleVelocity: d.scaleVelocity,
      lastFinger: d.pointerCount == 0,
    );
  }

  Widget _credit(double height) {
    final credit = Semantics(
      button: widget.onCreditTap != null,
      child: GestureDetector(
        onTap: widget.onCreditTap,
        child: Text(
          '© OpenStreetMap contributors',
          style: GoYoType.caption.copyWith(
            color: Colors.white.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
    Widget at(double bottom, Widget child) => Positioned(
          left: GoYoSpace.md,
          bottom: bottom + GoYoSpace.sm,
          child: child,
        );
    final cover = widget.listCover;
    if (cover == null) return at(widget.restBottom, credit);
    return ValueListenableBuilder<double>(
      valueListenable: cover,
      child: credit,
      builder: (context, share, child) => at(share * height, child!),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ratio = MediaQuery.devicePixelRatioOf(context);
    if (_artRatio != null && _artRatio != _ratio) {
      // Drawn for another screen (a window moved between displays).
      _artRatio = null;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _redrawArt();
      });
    }
    return LayoutBuilder(
      builder: (context, box) {
        // Always laid out, hidden or not: the take-over needs the viewport
        // before the first frame of the surface is ever drawn.
        widget.controller.layout(
          box.biggest,
          top: widget.restTop,
          bottom: widget.restBottom,
        );
        _size = box.biggest;
        _useScaler(
          MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
        );
        final here = widget.here;
        final globe = Stack(
          fit: StackFit.expand,
          children: [
            Semantics(
              container: true,
              label: 'Globe',
              hint: 'Drag to turn, pinch to zoom',
              child: Listener(
                // On the press, not the release: a finger that lands on a
                // moving globe stops it at once (apple-design: response).
                onPointerDown: _onPointerDown,
                onPointerUp: _onPointerUp,
                onPointerCancel: _onPointerUp,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _onTapUp,
                  onScaleStart: _onScaleStart,
                  onScaleUpdate: _onScaleUpdate,
                  onScaleEnd: _onScaleEnd,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      EarthSurface(
                        tiles: widget.assets.tiles,
                        camera: widget.controller.cameraFor,
                        repaint: widget.controller,
                        onFailed: widget.assets.fail,
                      ),
                      RepaintBoundary(
                        child: CustomPaint(
                          key: const ValueKey('globe-pins'),
                          size: Size.infinite,
                          painter: _PinsPainter(
                            controller: widget.controller,
                            assets: widget.assets,
                            pins: widget.pins,
                            here: here == null
                                ? null
                                : (lat: here.latitude, lon: here.longitude),
                            hits: _hits,
                            badge: _label,
                            onFailed: _pinsPaintFailed,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // The map's tiles, so the map's credit, at the very bottom of
            // what shows: just above the list, wherever the list is, rather
            // than where it rests, which left it mid-screen over the space
            // once the list was pulled down.
            _credit(box.biggest.height),
          ],
        );
        return ListenableBuilder(
          listenable: widget.controller,
          child: globe,
          builder: (context, child) {
            final c = widget.controller;
            if (!c.visible) {
              _hits.layout = PinLayout.empty;
              // Fingers still down as it went never lift here.
              _fingers.clear();
              return const SizedBox.shrink();
            }
            final alpha = c.alpha.clamp(0.0, 1.0);
            return IgnorePointer(
              ignoring: !c.interactive,
              child: Opacity(opacity: alpha, child: child),
            );
          },
        );
      },
    );
  }

  @override
  void dispose() {
    widget.assets.removeListener(_onAssets);
    widget.controller.removeListener(_onCamera);
    _cancelArt();
    for (final p in _labels.values) {
      p.dispose();
    }
    super.dispose();
  }
}

/// What was last painted, so a tap hits exactly the pins on screen.
class _Hits {
  PinLayout layout = PinLayout.empty;
}

class _PinsPainter extends CustomPainter {
  _PinsPainter({
    required this.controller,
    required this.assets,
    required this.pins,
    required this.here,
    required this.hits,
    required this.badge,
    required this.onFailed,
  }) : super(repaint: Listenable.merge([controller, assets]));

  final GlobeController controller;
  final GlobeAssets assets;
  final List<EarthPin> pins;
  final ({double lat, double lon})? here;
  final _Hits hits;
  final TextPainter Function(int count) badge;
  final void Function(String detail) onFailed;

  @override
  void paint(Canvas canvas, Size size) {
    final art = assets.art;
    if (!controller.visible || art == null || !assets.ready) {
      hits.layout = PinLayout.empty;
      return;
    }
    try {
      final cam = controller.cameraFor(size);
      final layout = layoutPins(cam, pins, here: here);
      hits.layout = layout;
      paintPins(canvas, layout, art, badge: badge);
    } catch (e) {
      hits.layout = PinLayout.empty;
      final line = e.toString().split('\n').first;
      onFailed('pins: ${line.length > 200 ? line.substring(0, 200) : line}');
    }
  }

  // A new painter comes only with a rebuild (new spots, a new fix, a new
  // layout); camera moves arrive through [repaint].
  @override
  bool shouldRepaint(_PinsPainter old) => true;
}
