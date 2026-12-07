/// GoYo's spots, and you, on the Earth surface: the map's own pins and
/// bubbles, standing where [earthScreen] puts their places.
///
/// From zoom 4 to 3 they are the map's, unchanged: the same picture, the
/// same box (Explore's 46 × 54 pin `Marker`, its point at the bottom middle;
/// its 56 × 56 bubble `Marker`, centred on its point), the same order, so
/// nothing about them changes at the swap. Below 3 the whole globe is in
/// view and they pile up, so pins gather into clusters and bubbles into
/// bigger bubbles: each slides from its place to its cluster's centre as the
/// zoom falls to 2.5, fading as it goes, while the cluster's own bubble,
/// counting every spot in it, fades in over them. The slide is a function of
/// the camera alone, so zooming back plays it backwards exactly.
///
/// Pins are pictures (the real widgets, drawn once by Explore) and bubbles
/// are painted by the map's own [paintClusterBubble], not widgets: a whole
/// globe can hold a few thousand spots, and a widget each would be thousands
/// of layouts a frame.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/earth_projection.dart';
import '../services/globe_geometry.dart' show clusterMarkers;
import '../services/pin_overlap.dart';
import 'cluster_bubble.dart';

/// What a map pin looks like: the three things Explore's `_MapPin` is
/// drawn from at the floor, where no pin shows a photo.
typedef EarthPinLook = ({bool saved, bool pending, bool dimmed});

/// One GoYo spot, or one of the map's bubbles: a group of spots Explore's
/// cluster index gathered at the floor, which the globe must draw where
/// and as the map does, or the swap would show.
@immutable
class EarthPin {
  const EarthPin({
    required this.id,
    required this.lat,
    required this.lon,
    this.saved = false,
    this.pending = false,
    this.dimmed = false,
    this.count = 1,
    this.members = const [],
  });

  final int id;
  final double lat, lon;

  /// In the traveller's saved places: the bookmark head.
  final bool saved;

  /// Awaiting review: the brass pin. A saved one keeps its bookmark.
  final bool pending;

  /// Filtered out by the search or a category, as the map pin dims.
  final bool dimmed;

  /// How many spots it stands for: 1 for a spot, more for a bubble.
  final int count;

  /// A bubble's spots, by place id; empty for a spot.
  final List<int> members;

  /// The spots a tap on it means.
  List<int> get ids => members.isEmpty ? [id] : members;

  /// Drawn as the map's numbered bubble rather than as a pin.
  bool get bubble => count > 1;

  EarthPinLook get look => (saved: saved, pending: pending, dimmed: dimmed);
}

/// Explore's pin `Marker`: 46 × 54, the place at its bottom middle.
const Size kPinBox = Size(46, 54);

/// Explore's "you are here" `Marker`: 58 × 58, centred on you.
const Size kPuckBox = Size(58, 58);

/// The pin's head centre, from the point it stands on: the 38 px head sits
/// at the top of the box.
const Offset kPinHead = Offset(0, -54 + 19);

/// How far the pins have gathered into clusters: 0 down to zoom 3, then
/// smoothly to 1 at zoom 2.5. NaN answers 0.
double pinMerge(double zoom) => _smooth((3 - zoom) / 0.5);

double _smooth(double x) {
  if (!(x > 0)) return 0;
  if (!(x < 1)) return 1;
  return x * x * (3 - 2 * x);
}

/// Pins that gather into one.
class PinCluster {
  PinCluster(this.members, this.centre, this.badge);

  /// Highest priority first: a saved spot leads.
  final List<EarthPin> members;

  /// The mean of the members' own positions.
  final Offset centre;

  /// The opacity of the cluster's own bubble: the merge, for a cluster of
  /// two or more. Its members fade out by as much.
  final double badge;

  /// How many spots it holds: a bubble among its members brings all of its
  /// own.
  int get total => members.fold(0, (n, m) => n + m.count);
}

/// One pin as drawn.
class PlacedPin {
  PlacedPin(this.pin, this.at, this.cluster);
  final EarthPin pin;

  /// Where its point is: its place, slid [PinLayout.merge] of the way to its
  /// cluster's centre.
  final Offset at;
  final PinCluster cluster;
}

/// What a tap landed on.
class PinHit {
  PinHit(this.ids, {required this.cluster});
  final List<int> ids;

  /// A merged cluster: Explore flies in to show its spots apart.
  final bool cluster;
}

/// One frame's pins.
class PinLayout {
  PinLayout(this.drawn, this.clusters, this.merge, this.here);

  /// Bottom first.
  final List<PlacedPin> drawn;
  final List<PinCluster> clusters;
  final double merge;

  /// Where you are drawn, or null when you are not on the surface.
  final Offset? here;

  static final PinLayout empty = PinLayout(const [], const [], 0, null);

  /// What is on top under [tap], within a fingertip's slop of its box. Once
  /// a cluster has half gathered, a tap on it means the whole cluster; a
  /// bubble always means its whole group.
  PinHit? hit(Offset tap, {double slop = 4}) {
    if (merge >= 0.5) {
      // The gathered bubbles are drawn over every pin, so they come first.
      for (final c in clusters.reversed) {
        if (c.members.length < 2) continue;
        if (!_bubbleBox(c.centre).inflate(slop).contains(tap)) continue;
        return PinHit(_idsOf(c), cluster: true);
      }
    }
    for (final p in drawn.reversed) {
      if (!_boxFor(p.pin, p.at).inflate(slop).contains(tap)) continue;
      if (merge >= 0.5 && p.cluster.members.length > 1) {
        return PinHit(_idsOf(p.cluster), cluster: true);
      }
      if (p.pin.bubble) return PinHit(p.pin.ids, cluster: true);
      return PinHit([p.pin.id], cluster: false);
    }
    return null;
  }
}

/// Every spot in [c], a bubble among its members bringing all of its own.
List<int> _idsOf(PinCluster c) => [for (final m in c.members) ...m.ids];

Rect _box(Offset at) => Rect.fromLTWH(
  at.dx - kPinBox.width / 2,
  at.dy - kPinBox.height,
  kPinBox.width,
  kPinBox.height,
);

/// The map's bubble `Marker`, centred on its point.
Rect _bubbleBox(Offset centre) => Rect.fromCenter(
  center: centre,
  width: kClusterMarkerBox,
  height: kClusterMarkerBox,
);

/// Where [pin] is drawn, and can be tapped, when its point is at [at]: a
/// bubble's box is centred on its point, a pin's stands on it.
Rect _boxFor(EarthPin pin, Offset at) =>
    pin.bubble ? _bubbleBox(at) : _box(at);

int _rank(EarthPin p) =>
    (p.saved
        ? 2
        : p.pending
        ? 1
        : 0) -
    (p.dimmed ? 3 : 0);

/// Beyond this from the centre a place may lie in a tuck while the surface
/// curls (Task 3's fold scan: nothing folds within 55°), so it is checked.
final double _tuckCos = math.cos(55 * math.pi / 180);

/// Where [cam] draws [pins] and [here]. [clusterRadius] is how close two
/// pins' points must be, on screen, to gather.
PinLayout layoutPins(
  EarthCamera cam,
  List<EarthPin> pins, {
  ({double lat, double lon})? here,
  double clusterRadius = 32,
}) {
  if (!cam.isFinite) return PinLayout.empty;
  final merge = pinMerge(cam.zoom);
  final curling = cam.t > 0 && cam.t < 1;
  final sp0 = math.sin(cam.lat * math.pi / 180);
  final cp0 = math.cos(cam.lat * math.pi / 180);

  Offset? onSurface(double lat, double lon) {
    final at = earthScreen(lat, lon, cam);
    if (at == null || !curling) return at;
    final phi = lat * math.pi / 180;
    final cosD =
        sp0 * math.sin(phi) +
        cp0 * math.cos(phi) * math.cos((lon - cam.lon) * math.pi / 180);
    if (cosD >= _tuckCos) return at;
    // Far out while curling: shown only if it is the place on top there.
    final q = placeAt(at, cam);
    if (q == null) return null;
    final dLon = ((q.lon - lon + 540) % 360) - 180;
    return (q.lat - lat).abs() + dLon.abs() <= 0.25 ? at : null;
  }

  final own = <EarthPin, Offset>{};
  for (final p in pins) {
    final at = onSurface(p.lat, p.lon);
    if (at != null) own[p] = at;
  }

  final List<PinCluster> clusters;
  final clusterOf = <EarthPin, PinCluster>{};
  if (merge > 0) {
    clusters = [
      for (final c in clusterMarkers<EarthPin>(
        own.keys,
        at: (p) => own[p],
        priority: _rank,
        radius: clusterRadius,
      ))
        PinCluster(c.members, c.at, c.members.length > 1 ? merge : 0),
    ];
    for (final c in clusters) {
      for (final m in c.members) {
        clusterOf[m] = c;
      }
    }
  } else {
    clusters = [
      for (final e in own.entries)
        clusterOf[e.key] = PinCluster([e.key], e.value, 0),
    ];
  }

  final screen = Offset.zero & cam.size;
  PlacedPin place(EarthPin p) {
    final c = clusterOf[p]!;
    final o = own[p]!;
    return PlacedPin(p, merge > 0 ? Offset.lerp(o, c.centre, merge)! : o, c);
  }

  final drawn = <PlacedPin>[];
  if (merge < 0.5) {
    // The map's order: as Explore lists them, later on top.
    for (final p in own.keys) {
      final placed = place(p);
      if (_boxFor(p, placed.at).overlaps(screen)) drawn.add(placed);
    }
  } else {
    // Gathered: each cluster's lead on top of its own members.
    for (final c in clusters) {
      for (final p in c.members.reversed) {
        final placed = place(p);
        if (_boxFor(p, placed.at).overlaps(screen)) drawn.add(placed);
      }
    }
  }

  final you = here == null ? null : onSurface(here.lat, here.lon);
  // The map leaves out a pin all but hidden under a same-looking one above
  // it; so does the surface, by the same rule, or the pins under the UK
  // would stack their shadows into a smear the map never shows. A bubble
  // looks like nothing but itself (a placed pin is equal only to itself):
  // its count is the one thing saying how many spots are there, and the
  // map never drops one.
  final shown = topmostPins(drawn, at: (p) => p.at, look: _lookOf);
  return PinLayout(shown, clusters, merge, you);
}

Object _lookOf(PlacedPin p) => p.pin.bubble ? p : p.pin.look;

/// Room round each picture for what the widget draws outside its box: the
/// pin's and the puck's drop shadows, which the map draws unclipped.
const double kPinArtPad = 10;

/// The pictures the pins are drawn with: Explore's own pin and puck widgets,
/// drawn once at the screen's pixel ratio.
class EarthPinArt {
  EarthPinArt({required this.pins, this.puck, this.pad = kPinArtPad});

  /// [kPinBox] and [pad] all round it, one per look.
  final Map<EarthPinLook, ui.Image> pins;

  /// [kPuckBox] and [pad] all round it.
  final ui.Image? puck;

  /// Logical px round each box.
  final double pad;

  void dispose() {
    for (final image in pins.values) {
      image.dispose();
    }
    puck?.dispose();
  }
}

/// Draws [layout]: the pins and bubbles bottom first, then the gathered
/// clusters' bubbles over them, then you, on top as on the map. [badge]
/// lays out a count's text, once per count rather than once a frame.
void paintPins(
  Canvas canvas,
  PinLayout layout,
  EarthPinArt art, {
  required TextPainter? Function(int count) badge,
}) {
  final paint = Paint()..filterQuality = FilterQuality.medium;
  // A picture fades through its paint's alpha; one paint, recoloured, for
  // every pin fading into its cluster, rather than one each.
  final faded = Paint()..filterQuality = FilterQuality.medium;
  for (final p in layout.drawn) {
    // A gathered cluster's members give way as its own bubble comes in.
    final opacity = 1 - p.cluster.badge;
    if (!(opacity > 0)) continue;
    final pin = p.pin;
    if (pin.bubble) {
      paintClusterBubble(
        canvas,
        p.at,
        pin.count,
        label: badge(pin.count),
        saved: pin.saved,
        opacity: pin.dimmed ? opacity * kClusterDimmedOpacity : opacity,
      );
      continue;
    }
    final image = art.pins[pin.look];
    if (image == null) continue;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      _box(p.at).inflate(art.pad),
      opacity < 1
          ? (faded..color = Colors.white.withValues(alpha: opacity))
          : paint,
    );
  }
  for (final c in layout.clusters) {
    if (!(c.badge > 0)) continue;
    final total = c.total;
    paintClusterBubble(
      canvas,
      c.centre,
      total,
      label: badge(total),
      saved: c.members.any((m) => m.saved),
      // Faded, as on the map, when a filter hides every spot in it; one
      // spot that passes keeps it bright.
      opacity: c.members.every((m) => m.dimmed)
          ? c.badge * kClusterDimmedOpacity
          : c.badge,
    );
  }
  final you = layout.here, puck = art.puck;
  if (you != null && puck != null) {
    canvas.drawImageRect(
      puck,
      Rect.fromLTWH(0, 0, puck.width.toDouble(), puck.height.toDouble()),
      Rect.fromCenter(
        center: you,
        width: kPuckBox.width,
        height: kPuckBox.height,
      ).inflate(art.pad),
      paint,
    );
  }
}
