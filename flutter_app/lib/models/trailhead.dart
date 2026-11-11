import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// One admin-verified walk from a trailhead to the spot.
class HikingRoute {
  final int id;
  final String name;
  final bool isPrimary;

  /// Measured along the stored path by the server. Always above zero: a
  /// route that measures nothing is dropped at parse.
  final double distanceM;

  /// Null when the server had no elevation for the path. Unmeasured, not
  /// flat: the time below is null with it.
  final double? elevationGainM;

  /// Null when it could not be worked out (no elevation data). Never 0: a
  /// zero arrives as null, so nothing can read "0 min walk".
  final int? durationMin;

  /// From the trailhead to the spot, at least two points.
  final List<LatLng> path;

  const HikingRoute({
    required this.id,
    required this.name,
    required this.isPrimary,
    required this.distanceM,
    required this.path,
    this.elevationGainM,
    this.durationMin,
  });
}

/// Where a walk to a spot starts (GET /api/app/places/{id}/trailheads).
class Trailhead {
  final int id;
  final String name;
  final String? description;
  final double lat;
  final double lon;
  final bool isRecommended;

  /// Primary first, as the server orders them. May be empty: a trailhead
  /// with no route yet is still a place to start.
  final List<HikingRoute> routes;

  const Trailhead({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.isRecommended,
    required this.routes,
    this.description,
  });

  LatLng get point => LatLng(lat, lon);

  /// The route the card describes: the flagged one, else the first, else
  /// none.
  HikingRoute? get primaryRoute {
    for (final r in routes) {
      if (r.isPrimary) return r;
    }
    return routes.isEmpty ? null : routes.first;
  }

  /// As the crow flies to [to], for a trailhead with no route.
  double straightLineMetres(LatLng to) => _haversineM(point, to);
}

/// Parsing for the trailheads endpoint.
abstract final class TrailheadList {
  /// The trailheads in [body], in the server's order (recommended first), or
  /// null when the body is not the expected shape at all: a failed load,
  /// which hides the section rather than showing an empty one.
  ///
  /// One bad entry does not sink the rest. A trailhead without a readable
  /// name or position is dropped, and so is a route with a garbled field or
  /// fewer than two points: a route drawn through a hole would be a
  /// confident line across ground nobody checked.
  static List<Trailhead>? tryParse(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final raw = json['trailheads'];
      if (raw is! List) return null;
      return [
        for (final t in raw)
          if (_trailhead(t) case final th?) th,
      ];
    } catch (_) {
      return null;
    }
  }

  static Trailhead? _trailhead(Object? t) {
    if (t is! Map) return null;
    final id = t['id'], name = t['name'];
    final lat = _lat(t['latitude']), lon = _lon(t['longitude']);
    if (id is! int || name is! String || name.trim().isEmpty) return null;
    if (lat == null || lon == null) return null;
    final desc = t['description'];
    final routes = t['routes'];
    return Trailhead(
      id: id,
      name: name.trim(),
      description: desc is String && desc.trim().isNotEmpty ? desc.trim() : null,
      lat: lat,
      lon: lon,
      isRecommended: t['is_recommended'] == true,
      routes: [
        if (routes is List)
          for (final r in routes)
            if (_route(r) case final route?) route,
      ],
    );
  }

  static HikingRoute? _route(Object? r) {
    if (r is! Map) return null;
    final id = r['id'], name = r['name'], distance = r['distance_m'];
    if (id is! int || name is! String) return null;
    // isFinite first: NaN fails every comparison, so `distance <= 0` alone
    // would wave it through (bug shape 9).
    if (distance is! num || !distance.isFinite || distance <= 0) return null;
    final gain = r['elevation_gain_m'];
    if (gain != null && (gain is! num || !gain.isFinite || gain < 0)) return null;
    final minutes = r['duration_min'];
    if (minutes != null && (minutes is! num || !minutes.isFinite)) return null;
    final rawPath = r['path'];
    if (rawPath is! List) return null;
    final path = <LatLng>[];
    for (final p in rawPath) {
      if (p is! List || p.length < 2) return null;
      final lat = _lat(p[0]), lon = _lon(p[1]);
      if (lat == null || lon == null) return null;
      path.add(LatLng(lat, lon));
    }
    if (path.length < 2) return null;
    final rounded = minutes is num ? minutes.round() : null;
    return HikingRoute(
      id: id,
      name: name.trim(),
      isPrimary: r['is_primary'] == true,
      distanceM: distance.toDouble(),
      elevationGainM: (gain as num?)?.toDouble(),
      durationMin: rounded != null && rounded > 0 ? rounded : null,
      path: path,
    );
  }

  static double? _lat(Object? v) =>
      v is num && v.isFinite && v.abs() <= 90 ? v.toDouble() : null;
  static double? _lon(Object? v) =>
      v is num && v.isFinite && v.abs() <= 180 ? v.toDouble() : null;
}

/// "850 m" under a kilometre, "1.1 km" from there. The admin dashboard's
/// formatDistance (trailPoints.ts), copied so the two say the same thing:
/// decided on the rounded value, so 999.7 m reads "1.0 km", not "1000 m".
String formatTrailDistance(double metres) {
  final m = metres.round();
  return m < 1000 ? '$m m' : '${(metres / 1000).toStringAsFixed(1)} km';
}

/// "18 min" under an hour, "1 h 05 min" from there, as the dashboard's
/// formatDuration says it.
String formatTrailDuration(int minutes) {
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')} min';
}

/// The distance half of the card's line: along [route] (the primary one when
/// not given), or the straight line when the trailhead has no route.
String trailheadDistanceText(Trailhead th, LatLng spot, {HikingRoute? route}) {
  final r = route ?? th.primaryRoute;
  if (r == null) return '${formatTrailDistance(th.straightLineMetres(spot))} straight line';
  return '${formatTrailDistance(r.distanceM)} to spot';
}

/// The walking half, or null when nobody could time it. Null says nothing;
/// it is never shown as "0 min" (recurring bug shape 1).
String? trailheadWalkText(Trailhead th, {HikingRoute? route}) {
  final minutes = (route ?? th.primaryRoute)?.durationMin;
  return minutes == null ? null : '${formatTrailDuration(minutes)} walk';
}

/// "1.1 km to spot · 18 min walk"; "1.1 km to spot" when the route has no
/// time; "1.1 km straight line" when there is no route at all.
String trailheadDistanceLine(Trailhead th, LatLng spot, {HikingRoute? route}) {
  final walk = trailheadWalkText(th, route: route);
  final distance = trailheadDistanceText(th, spot, route: route);
  return walk == null ? distance : '$distance · $walk';
}

/// Great-circle metres. A documented copy of `_haversineKm` in
/// itinerary_map_page.dart (same 6371 km Earth), kept in sync by hand: a
/// model file should not import a page to measure a line.
double _haversineM(LatLng a, LatLng b) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(b.latitude - a.latitude);
  final dLon = rad(b.longitude - a.longitude);
  final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(rad(a.latitude)) *
          math.cos(rad(b.latitude)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}
