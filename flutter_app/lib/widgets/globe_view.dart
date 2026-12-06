import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:latlong2/latlong.dart';

import '../app_theme.dart';
import '../services/globe_assets.dart';
import '../services/globe_geometry.dart';
import 'globe_controller.dart';

/// How a spot's dot is coloured: the same meanings as the map pin's head.
enum GlobeMarkerKind { plain, saved, pending }

/// One GoYo spot on the globe. Explore builds these from the places it
/// already has; the id comes back on a tap.
class GlobeMarker {
  const GlobeMarker({
    required this.id,
    required this.lat,
    required this.lon,
    this.kind = GlobeMarkerKind.plain,
    this.dimmed = false,
  });

  final int id;
  final double lat, lon;
  final GlobeMarkerKind kind;

  /// Filtered out by the search or a category, as the map pin dims.
  final bool dimmed;
}

/// The Earth, drawn by the globe shader over the whole page, with GoYo's
/// spots on it. Explore lays it over the map, inside the list sheet's clip.
///
/// While hidden it is an empty box, so the map underneath gets every touch;
/// while leaving it ignores touches, so a finger lands on the map, which is
/// already where it will be (recurring bug 7: an IgnorePointer outside, not a
/// transparent hit target).
class GlobeView extends StatefulWidget {
  const GlobeView({
    super.key,
    required this.controller,
    required this.assets,
    required this.markers,
    this.here,
    required this.onMarkerTap,
    required this.onClusterTap,
    this.restTop = 0,
    this.restBottom = 0,
  });

  final GlobeController controller;
  final GlobeAssets assets;
  final List<GlobeMarker> markers;

  /// The last GPS fix, if the traveller took one; drawn as a ring.
  final LatLng? here;

  final void Function(int id) onMarkerTap;

  /// Several spots too close to tell apart at this size: Explore flies the
  /// map in to show them apart.
  final void Function(List<int> ids) onClusterTap;

  /// The band the globe rests in: below the search chips, above the list.
  final double restTop, restBottom;

  /// Thrown from inside the paint when set, so a test can reach the
  /// fallback a real paint failure takes. Checked in an assert, so a
  /// release build never looks at it.
  @visibleForTesting
  static Object? debugPaintFailure;

  @override
  State<GlobeView> createState() => _GlobeViewState();
}

class _GlobeViewState extends State<GlobeView> {
  final _hits = _Hits();
  final _labels = <String, TextPainter>{};
  TextScaler? _labelScaler;
  ui.FragmentShader? _shader;
  ui.FragmentProgram? _shaderProgram;
  bool _failed = false;

  double _lastScale = 1;
  int _lastPointers = 0;

  /// The press landed on a globe in motion, so its tap stops it and opens
  /// nothing, as a moving list ignores the tap that stops it.
  bool _pressStopped = false;

  @override
  void initState() {
    super.initState();
    widget.assets.addListener(_onAssets);
  }

  @override
  void didUpdateWidget(GlobeView old) {
    super.didUpdateWidget(old);
    if (!identical(old.assets, widget.assets)) {
      old.assets.removeListener(_onAssets);
      widget.assets.addListener(_onAssets);
      _failed = false;
    }
  }

  /// The shader or texture went away (a failure, or a release) while the
  /// globe is up: the map is underneath, so hand straight back to it rather
  /// than leave a dark page with nothing drawn on it.
  void _onAssets() {
    if (!widget.assets.ready && widget.controller.visible) {
      widget.controller.hide();
    }
  }

  /// A paint threw. Reported after the frame, since failing the assets
  /// notifies Explore, and nothing may rebuild in the middle of a paint.
  void _paintFailed(String detail) {
    if (_failed) return;
    _failed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.assets.fail(detail);
    });
  }

  ui.FragmentShader? _shaderFor(ui.FragmentProgram? program) {
    if (program == null) return null;
    if (!identical(program, _shaderProgram)) {
      _shader?.dispose();
      _shader = program.fragmentShader();
      _shaderProgram = program;
    }
    return _shader;
  }

  /// The badges follow the text size, up to a point: past 1.3 a count no
  /// longer fits a dot. Read in build, never from inside the paint.
  void _useScaler(TextScaler scaler) {
    if (scaler == _labelScaler) return;
    for (final p in _labels.values) {
      p.dispose();
    }
    _labels.clear();
    _labelScaler = scaler;
  }

  /// Count badges, laid out once per count rather than once per frame.
  TextPainter _label(String text) {
    final scaler = _labelScaler ?? TextScaler.noScaling;
    return _labels.putIfAbsent(
      text,
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: GoYoType.caption
              .copyWith(color: Colors.white, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout(),
    );
  }

  void _onPointerDown(PointerDownEvent _) {
    final c = widget.controller;
    _pressStopped = c.moving;
    c.interrupt();
  }

  void _onTapUp(TapUpDetails d) {
    if (_pressStopped) return;
    final hit = hitCluster(_hits.clusters, d.localPosition);
    if (hit == null) return;
    if (hit.members.length == 1) {
      widget.onMarkerTap(hit.members.single.id);
    } else {
      widget.onClusterTap([for (final m in hit.members) m.id]);
    }
  }

  void _onScaleStart(ScaleStartDetails d) {
    widget.controller.interrupt();
    _lastScale = 1;
    _lastPointers = d.pointerCount;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final c = widget.controller;
    _lastPointers = d.pointerCount;
    if (d.pointerCount >= 2 && _lastScale > 0 && d.scale > 0) {
      c.scaleBy(d.scale / _lastScale);
      _lastScale = d.scale;
    }
    c.dragBy(d.focalPointDelta);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    final c = widget.controller;
    c.endScale();
    // Only a last finger lifting throws the globe; a pinch losing one of
    // its two fingers carries on as a drag.
    if (d.pointerCount == 0 && _lastPointers <= 1) {
      c.endDrag(d.velocity.pixelsPerSecond);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      // Always laid out, hidden or not: beginEnter needs the resting size
      // before the first frame of the globe is ever drawn.
      widget.controller.layout(box.biggest,
          top: widget.restTop, bottom: widget.restBottom);
      _useScaler(MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3));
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
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _onTapUp,
                onScaleStart: _onScaleStart,
                onScaleUpdate: _onScaleUpdate,
                onScaleEnd: _onScaleEnd,
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _GlobePainter(
                      controller: widget.controller,
                      assets: widget.assets,
                      shader: () => _shaderFor(widget.assets.program),
                      markers: widget.markers,
                      here: widget.here,
                      hits: _hits,
                      label: _label,
                      onFailed: _paintFailed,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Where the map keeps its OpenStreetMap credit; NASA asks only
          // for this line.
          Positioned(
            left: GoYoSpace.md,
            bottom: widget.restBottom + GoYoSpace.sm,
            child: IgnorePointer(
              child: Text(
                'Imagery: NASA Earth Observatory',
                style: GoYoType.caption
                    .copyWith(color: Colors.white.withValues(alpha: 0.7)),
              ),
            ),
          ),
        ],
      );
      return ListenableBuilder(
        listenable: widget.controller,
        child: globe,
        builder: (context, child) {
          final c = widget.controller;
          if (!c.visible) {
            _hits.clusters = const [];
            return const SizedBox.shrink();
          }
          return IgnorePointer(ignoring: !c.interactive, child: child);
        },
      );
    });
  }

  @override
  void dispose() {
    widget.assets.removeListener(_onAssets);
    _shader?.dispose();
    for (final p in _labels.values) {
      p.dispose();
    }
    super.dispose();
  }
}

/// What was last painted, so a tap hits exactly the dots on screen.
class _Hits {
  List<GlobeCluster<GlobeMarker>> clusters = const [];
}

class _GlobePainter extends CustomPainter {
  _GlobePainter({
    required this.controller,
    required this.assets,
    required this.shader,
    required this.markers,
    required this.here,
    required this.hits,
    required this.label,
    required this.onFailed,
  }) : super(repaint: Listenable.merge([controller, assets]));

  final GlobeController controller;
  final GlobeAssets assets;
  final ui.FragmentShader? Function() shader;
  final List<GlobeMarker> markers;
  final LatLng? here;
  final _Hits hits;
  final TextPainter Function(String text) label;
  final void Function(String detail) onFailed;

  /// "Deep dark": the brand's abyss taken most of the way to black, so the
  /// globe's ocean still reads against it.
  static final Color _backdrop = Color.lerp(GoYo.abyss, Colors.black, 0.55)!;
  static const Color _rim = GoYo.verdigris;

  static int _rank(GlobeMarker m) =>
      (m.kind == GlobeMarkerKind.saved
          ? 2
          : m.kind == GlobeMarkerKind.pending
              ? 1
              : 0) -
      (m.dimmed ? 3 : 0);

  static Color _fill(GlobeMarker m) => switch (m.kind) {
        GlobeMarkerKind.saved => GoYo.verdigris,
        GlobeMarkerKind.pending => GoYo.brass,
        GlobeMarkerKind.plain => GoYo.abyss,
      };

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = controller.alpha;
    final texture = assets.texture;
    if (!(alpha > 0) || !assets.ready || texture == null) {
      hits.clusters = const [];
      return;
    }
    final cam = controller.camera;
    try {
      assert(() {
        final failure = GlobeView.debugPaintFailure;
        if (failure != null) throw failure;
        return true;
      }());
      final s = shader();
      if (s == null) return;
      final m = viewToWorld(cam.lat, cam.lon, cam.roll);
      s
        ..setFloat(0, cam.disc.dx)
        ..setFloat(1, cam.disc.dy)
        ..setFloat(2, cam.radius)
        ..setFloat(3, alpha)
        // Row-major here, column-major in GLSL: each column is a stride of 3.
        ..setFloat(4, m[0])
        ..setFloat(5, m[3])
        ..setFloat(6, m[6])
        ..setFloat(7, m[1])
        ..setFloat(8, m[4])
        ..setFloat(9, m[7])
        ..setFloat(10, m[2])
        ..setFloat(11, m[5])
        ..setFloat(12, m[8])
        ..setFloat(13, _backdrop.r)
        ..setFloat(14, _backdrop.g)
        ..setFloat(15, _backdrop.b)
        ..setFloat(16, _rim.r)
        ..setFloat(17, _rim.g)
        ..setFloat(18, _rim.b)
        // Bilinear without mipmaps: a mip picked across the 180° seam,
        // where u jumps from 1 to 0, would draw a line down the Pacific.
        ..setImageSampler(0, texture, filterQuality: FilterQuality.low);
      canvas.drawRect(Offset.zero & size, Paint()..shader = s);
      // Under the spots: from this far out "you" share a point with them,
      // and a ring on top would cover a cluster's count.
      _paintHere(canvas, cam, alpha);
      _paintMarkers(canvas, cam, alpha);
    } catch (e) {
      hits.clusters = const [];
      final line = e.toString().split('\n').first;
      onFailed('paint: ${line.length > 200 ? line.substring(0, 200) : line}');
    }
  }

  void _paintMarkers(Canvas canvas, GlobeCamera cam, double alpha) {
    final clusters = clusterMarkers<GlobeMarker>(
      markers,
      at: (m) => project(cam, m.lat, m.lon),
      priority: _rank,
    );
    hits.clusters = clusters;
    final ring = Paint();
    final fill = Paint();
    for (final c in clusters) {
      final lead = c.members.first;
      // The lead is undimmed whenever any member is (see [_rank]).
      final a = alpha * (lead.dimmed ? 0.3 : 1);
      ring.color = Colors.white.withValues(alpha: a);
      fill.color = _fill(lead).withValues(alpha: a);
      if (c.members.length == 1) {
        canvas.drawCircle(c.at, 7, ring);
        canvas.drawCircle(c.at, 5.5, fill);
        continue;
      }
      final count = c.members.length;
      final text = label(count > 99 ? '99+' : '$count');
      final r = math.max(11.0, text.width / 2 + 6);
      canvas.drawCircle(c.at, r + 1.5, ring);
      canvas.drawCircle(c.at, r, fill);
      if (a >= 0.99) {
        text.paint(canvas, c.at - Offset(text.width / 2, text.height / 2));
      } else {
        // A TextPainter has no opacity of its own; fade it on a layer only
        // while the globe itself is fading.
        canvas.saveLayer(
            Rect.fromCircle(center: c.at, radius: r),
            Paint()..color = Colors.white.withValues(alpha: a));
        text.paint(canvas, c.at - Offset(text.width / 2, text.height / 2));
        canvas.restore();
      }
    }
  }

  void _paintHere(Canvas canvas, GlobeCamera cam, double alpha) {
    final fix = here;
    if (fix == null) return;
    final p = project(cam, fix.latitude, fix.longitude);
    if (p == null) return;
    canvas.drawCircle(
        p, 13, Paint()..color = GoYo.verdigris.withValues(alpha: 0.25 * alpha));
    canvas.drawCircle(
        p, 7.5, Paint()..color = Colors.white.withValues(alpha: alpha));
    canvas.drawCircle(
        p, 5.5, Paint()..color = GoYo.verdigris.withValues(alpha: alpha));
  }

  // A new painter comes only with a rebuild (new spots, a new fix, a new
  // layout); camera moves arrive through [repaint].
  @override
  bool shouldRepaint(_GlobePainter old) => true;
}
