import 'dart:ui' show Offset;

/// How close two pins' points may be, in logical pixels, before the one
/// underneath is left undrawn. A pin's head is 38 across.
const double kPinOverlap = 10;

/// [pins] without those all but hidden under another that looks the same.
///
/// Zoomed out, hundreds of spots land on one point of the map. Each was still
/// drawn in full, shadow and all, under the only one that can be seen or
/// tapped, and that is what made the map and the list over it stutter. Later
/// pins are drawn on top, so they are the ones kept. [look] is whatever tells
/// two pins apart: a saved spot is never dropped for a plain one above it.
///
/// The Earth surface's pins (widgets/earth_pins.dart) go through here. The
/// map's no longer do: its cluster index (services/place_clusters.dart)
/// never draws two markers that close, and the surface draws that index's
/// floor, so at the floor this leaves out nothing the map shows.
List<T> topmostPins<T>(
  List<T> pins, {
  required Offset Function(T pin) at,
  required Object Function(T pin) look,
}) {
  final kept = <(int, int, Object), List<Offset>>{};
  final result = <T>[];
  for (final pin in pins.reversed) {
    final point = at(pin), kind = look(pin);
    final cx = (point.dx / kPinOverlap).floor();
    final cy = (point.dy / kPinOverlap).floor();
    var covered = false;
    for (var x = cx - 1; x <= cx + 1 && !covered; x++) {
      for (var y = cy - 1; y <= cy + 1 && !covered; y++) {
        covered = kept[(x, y, kind)]
                ?.any((other) => (other - point).distance < kPinOverlap) ??
            false;
      }
    }
    if (covered) continue;
    (kept[(cx, cy, kind)] ??= []).add(point);
    result.add(pin);
  }
  return result.reversed.toList();
}
