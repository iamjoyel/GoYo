import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'services/maps_launcher.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'models/place_model.dart';
import 'services/app_sync.dart';
import 'services/secure_http.dart' as http;
import 'services/tile_cache.dart';
import 'widgets/action_popover.dart';
import 'widgets/place_sheet.dart';

/// One stop on a day's route.
class _RouteStop {
  final String name;
  final LatLng point;
  final int? placeId;
  final int dayIndex;
  final bool isStay;
  _RouteStop(this.name, this.point, this.placeId, this.dayIndex,
      {this.isStay = false});
}

/// A meal leg resolved to a real venue -- a food stop, not a sightseeing
/// spot. Kept entirely separate from [_RouteStop] so it never joins the
/// route's numbering, polyline or Google Maps hand-off, all of which are
/// about the places being visited, not where the traveller eats.
class _MealStop {
  final String name;
  final LatLng point;
  final String? note;
  _MealStop(this.name, this.point, this.note);
}

/// A day's aggregated route: its ordered stops + the road geometry and
/// real driving distance/time joining them (from OSRM).
class _DayRoute {
  final int dayIndex;
  final List<_RouteStop> stops;
  final List<_MealStop> meals;
  List<LatLng> geometry;   // road-following polyline (straight line fallback)
  double distanceKm;
  /// Minutes of travel, or null when no router could say.
  ///
  /// This was seeded at 0 and only overwritten if routing succeeded, so a day
  /// whose routing failed rendered "0 min" beside a real-looking distance --
  /// "127.4 km · 0 min" -- with nothing marking either number as a guess. A
  /// duration nobody measured is not a duration of zero.
  int? durationMin;
  /// False while [distanceKm] is still the straight-line seed, so the UI can
  /// avoid presenting a crow-flies figure as a driving distance. Set once a
  /// router actually answers.
  bool routed = false;
  _DayRoute(this.dayIndex, this.stops, this.meals, this.geometry,
      this.distanceKm, this.durationMin);
}

/// Map view of the built itinerary — day by day. Only the trip's own
/// locations, joined by a green route that follows real roads, with
/// completed spots ticked. Tapping a spot opens the same slide-to-complete
/// popup used on the Explore map. "Open in Google Maps" hands the day's
/// route to Google for live navigation.
class ItineraryMapPage extends StatefulWidget {
  final ItineraryPlan plan;
  final String userEmail;
  final Set<int> completedPlaceIds;
  final Set<int> completedDays;

  const ItineraryMapPage({
    super.key,
    required this.plan,
    required this.userEmail,
    this.completedPlaceIds = const {},
    this.completedDays = const {},
  });

  @override
  State<ItineraryMapPage> createState() => _ItineraryMapPageState();
}

class _ItineraryMapPageState extends State<ItineraryMapPage> {
  final MapController _map = MapController();
  // Theme-aware, so the route reads on both grounds; it was the second
  // independent copy of the same green before GoYo.success existed.
  static Color get _routeGreen => GoYo.success;

  late final List<int> _dayIndexes;
  int _selectedDay = 0; // 0 = all days, otherwise a day index
  final Map<int, _DayRoute> _routes = {}; // per-day, keyed by dayIndex
  // Data the shared spot popup needs (same as the Explore page keeps).
  final Map<int, PlaceModel> _placesById = {};
  final Set<int> _savedPlaceIds = {};
  final Map<int, double> _userRatings = {};
  bool _routing = true;

  @override
  void initState() {
    super.initState();
    _dayIndexes = widget.plan.days.map((d) => d.dayIndex).toList()..sort();
    _selectedDay = _dayIndexes.isNotEmpty ? _dayIndexes.first : 0;
    // Live ticks: completions from the popup update the markers instantly.
    ProgressSync.instance.addListener(_onProgressChanged);
    _buildRoutes();
    _loadPlaceData();
  }

  void _onProgressChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ProgressSync.instance.removeListener(_onProgressChanged);
    super.dispose();
  }

  // ── Aggregate each day's stops, then fetch road geometry ──────────────

  List<_RouteStop> _stopsForDay(ItineraryDay day) {
    final stops = <_RouteStop>[];
    for (final leg in day.legs) {
      if (leg.latitude == null || leg.longitude == null) continue;
      final p = LatLng(leg.latitude!, leg.longitude!);
      if (leg.type == 'stay') {
        stops.add(_RouteStop(leg.name ?? 'Base', p, null, day.dayIndex,
            isStay: true));
      } else if (leg.type == 'spot') {
        stops.add(_RouteStop(leg.name ?? 'Spot', p, leg.placeId, day.dayIndex));
      }
    }
    return stops;
  }

  /// Meal legs with a resolvable venue, shown as their own markers. A meal
  /// leg with no usable coordinates -- missing, or the (0, 0) null-island
  /// sentinel a malformed payload could send for the generic "no venue
  /// found" fallback -- is skipped silently rather than pinned in the
  /// ocean.
  List<_MealStop> _mealsForDay(ItineraryDay day) {
    final meals = <_MealStop>[];
    for (final leg in day.legs) {
      if (leg.type != 'meal') continue;
      final lat = leg.latitude, lon = leg.longitude;
      if (lat == null || lon == null) continue;
      if (lat == 0.0 && lon == 0.0) continue;
      meals.add(_MealStop(leg.name ?? 'Meal', LatLng(lat, lon), leg.note));
    }
    return meals;
  }

  Future<void> _buildRoutes() async {
    for (final day in widget.plan.days) {
      final stops = _stopsForDay(day);
      if (stops.isEmpty) continue;
      // Seed with a straight line so something shows instantly.
      _routes[day.dayIndex] = _DayRoute(
        day.dayIndex, stops, _mealsForDay(day),
        [for (final s in stops) s.point], _straightKm(stops), null);
    }
    if (mounted) setState(() {});
    // Upgrade each day to a real road route (best effort).
    for (final day in widget.plan.days) {
      final route = _routes[day.dayIndex];
      if (route == null || route.stops.length < 2) continue;
      final result = await _osrmRoute(route.stops);
      if (result != null && mounted) {
        setState(() {
          route.geometry = result.$1;
          route.distanceKm = result.$2;
          route.durationMin = result.$3;
          route.routed = true;
        });
      }
    }
    if (mounted) setState(() => _routing = false);
  }

  double _haversineKm(LatLng a, LatLng b) {
    const r = 6371.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180.0;
    final dLon = (b.longitude - a.longitude) * math.pi / 180.0;
    final la = a.latitude * math.pi / 180.0;
    final lb = b.latitude * math.pi / 180.0;
    final h = math.pow(math.sin(dLat / 2), 2) +
        math.cos(la) * math.cos(lb) * math.pow(math.sin(dLon / 2), 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(h.toDouble())));
  }

  double _straightKm(List<_RouteStop> stops) {
    var km = 0.0;
    for (var i = 0; i + 1 < stops.length; i++) {
      km += _haversineKm(stops[i].point, stops[i + 1].point);
    }
    return km;
  }

  /// OSRM public server: real road polyline + driving distance/time.
  /// Returns (geometry, km, minutes) or null on any failure.
  Future<(List<LatLng>, double, int)?> _osrmRoute(
      List<_RouteStop> stops) async {
    final coords =
        stops.map((s) => '${s.point.longitude},${s.point.latitude}').join(';');
    final uri = Uri.parse(
      'https://router.project-osrm.org/route/v1/driving/$coords'
      '?overview=full&geometries=geojson',
    );
    try {
      final res = await http.get(uri).timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      if (data['code'] != 'Ok' || (data['routes'] as List).isEmpty) return null;
      final route = data['routes'][0];
      final line = (route['geometry']['coordinates'] as List)
          .map<LatLng>((c) => LatLng((c[1] as num).toDouble(),
              (c[0] as num).toDouble()))
          .toList();
      final km = (route['distance'] as num).toDouble() / 1000.0;
      final min = ((route['duration'] as num).toDouble() / 60.0).round();
      return (line, km, min);
    } catch (_) {
      return null;
    }
  }

  // ── Completion state + the shared Explore spot popup ──────────────────

  bool _isCompleted(_RouteStop s) =>
      !s.isStay &&
      ((s.placeId != null &&
              (ProgressSync.instance.completedPlaceIds.contains(s.placeId) ||
                  widget.completedPlaceIds.contains(s.placeId))) ||
          widget.completedDays.contains(s.dayIndex));

  /// Loads the PlaceModels (plus saved/ratings state) that the shared spot
  /// popup needs — the same data the Explore page keeps.
  Future<void> _loadPlaceData() async {
    try {
      final email = widget.userEmail;
      final emailParam =
          email.isEmpty ? '' : '?email=${Uri.encodeComponent(email)}';
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/places$emailParam'));
      if (res.statusCode == 200) {
        for (final j in jsonDecode(res.body) as List) {
          final p = PlaceModel.fromJson(j as Map<String, dynamic>);
          _placesById[p.id] = p;
        }
      }
      if (email.isNotEmpty) {
        final saved = await http.get(Uri.parse(
            '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(email)}/saved-places'));
        if (saved.statusCode == 200) {
          _savedPlaceIds.addAll((jsonDecode(saved.body) as List).cast<int>());
        }
        final ratings = await http.get(Uri.parse(
            '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(email)}/ratings'));
        if (ratings.statusCode == 200) {
          for (final r in jsonDecode(ratings.body) as List) {
            _userRatings[r['place_id'] as int] =
                (r['rating'] as num).toDouble();
          }
        }
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  /// Tapping a stop opens THE spot popup — the exact sheet from the Explore
  /// page (image header, rating, save, photos, slide-to-complete, navigate).
  void _openStopSheet(_RouteStop s) {
    final place = s.placeId != null ? _placesById[s.placeId] : null;
    if (place == null) {
      _snack('Spot details are unavailable right now');
      return;
    }
    showPlaceSheet(
      context,
      place,
      PlaceSheetDeps.standalone(
        context: context,
        userEmail: widget.userEmail,
        savedPlaceIds: _savedPlaceIds,
        userRatings: _userRatings,
        onChanged: () {
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// Tapping a meal marker opens a small read-only popover -- meals are
  /// resolved OSM venues, not GoYo places, so there is no rating, photo or
  /// check-in data for [showPlaceSheet] to show. Anchored to the tap, in
  /// the manner of the app's other popovers rather than a bottom sheet.
  void _openMealSheet(_MealStop m, Offset tapPoint) {
    ActionPopover.show(
      context: context,
      anchorPoint: tapPoint,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.restaurant_rounded, size: 18, color: GoYo.brass),
              const SizedBox(width: 8),
              Expanded(child: Text(m.name, style: GoYoType.heading)),
            ],
          ),
          if (m.note != null && m.note!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(m.note!, style: GoYoType.caption),
          ],
        ],
      ),
      actions: [
        PopoverAction(
          icon: Icons.close_rounded,
          label: 'Close',
          onSelected: () {},
        ),
      ],
    );
  }

  // ── Google Maps hand-off for the visible day ──────────────────────────

  Uri _googleMapsUri(List<_RouteStop> stops) {
    String pt(_RouteStop s) =>
        '${s.point.latitude.toStringAsFixed(6)},${s.point.longitude.toStringAsFixed(6)}';
    final origin = stops.first, destination = stops.last;
    var middle = stops.sublist(1, stops.length - 1);
    const maxWp = 9;
    if (middle.length > maxWp) {
      final step = middle.length / maxWp;
      middle = [for (var i = 0; i < maxWp; i++) middle[(i * step).floor()]];
    }
    return Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&origin=${pt(origin)}&destination=${pt(destination)}'
      '${middle.isEmpty ? '' : '&waypoints=${middle.map(pt).join('|')}'}'
      '&travelmode=driving',
    );
  }

  Future<void> _openGoogleMaps(List<_RouteStop> stops) async {
    final ok = await openInMaps(_googleMapsUri(stops));
    if (!ok) _snack('Could not open Google Maps');
  }

  // ── View helpers ──────────────────────────────────────────────────────

  List<_DayRoute> get _visibleRoutes {
    if (_selectedDay < 0) return _routes.values.toList();
    final r = _routes[_selectedDay];
    return r == null ? [] : [r];
  }

  List<_RouteStop> get _visibleStops =>
      [for (final r in _visibleRoutes) ...r.stops];

  LatLngBounds? _bounds(List<_RouteStop> stops) {
    if (stops.isEmpty) return null;
    var s = stops.first.point.latitude, n = s;
    var w = stops.first.point.longitude, e = w;
    for (final st in stops) {
      s = math.min(s, st.point.latitude);
      n = math.max(n, st.point.latitude);
      w = math.min(w, st.point.longitude);
      e = math.max(e, st.point.longitude);
    }
    // A day whose stops all share one point -- a single spot, or a trip in
    // an area with no approved spots yet, where only the base bookends are
    // left -- gives a zero-area box, and fitting the camera to that asks
    // for infinite zoom: the map came up blank grey. Open it out to roughly
    // a kilometre so such a day lands on a normal city view.
    const minSpan = 0.01;
    if (n - s < minSpan) {
      final mid = (n + s) / 2;
      s = mid - minSpan / 2;
      n = mid + minSpan / 2;
    }
    if (e - w < minSpan) {
      final mid = (e + w) / 2;
      w = mid - minSpan / 2;
      e = mid + minSpan / 2;
    }
    return LatLngBounds(LatLng(s, w), LatLng(n, e));
  }

  void _fitVisible() {
    final b = _bounds(_visibleStops);
    if (b != null) {
      _map.fitCamera(CameraFit.bounds(
          bounds: b,
          padding: const EdgeInsets.fromLTRB(50, 130, 50, 280)));
    }
  }

  String _fmtDuration(int minutes) {
    final h = minutes ~/ 60, m = minutes % 60;
    if (h == 0) return '$m min';
    return m == 0 ? '$h hr' : '$h hr $m min';
  }

  /// An em dash, not "0 min". The traveller can see we do not know.
  String _fmtDurationOrUnknown(int? minutes) =>
      minutes == null ? '—' : _fmtDuration(minutes);

  @override
  Widget build(BuildContext context) {
    final visible = _visibleRoutes;
    final stops = _visibleStops;
    if (_routes.isEmpty) {
      return Scaffold(
        backgroundColor: GoYo.bg,
        appBar: AppBar(
            backgroundColor: GoYo.bg,
            foregroundColor: GoYo.ink,
            title: const Text('Route map')),
        body: Center(
          child: Text('No mappable locations in this itinerary.',
              style: TextStyle(color: GoYo.textMuted)),
        ),
      );
    }

    final totalKm = visible.fold<double>(0, (a, r) => a + r.distanceKm);
    // Summing a null as zero would rebuild the same lie one level up, so a
    // total is only offered when every day in it was actually routed.
    final allRouted = visible.every((r) => r.routed);
    final int? totalMin = visible.any((r) => r.durationMin == null)
        ? null
        : visible.fold<int>(0, (a, r) => a + r.durationMin!);
    final spotCount = stops.where((s) => !s.isStay).length;
    final doneCount = stops.where(_isCompleted).length;
    final initialBounds = _bounds(stops);

    // Same provider as Explore on purpose: one tile path means one
    // User-Agent, one block check and one shared cache, so a day already
    // viewed on the map costs OpenStreetMap nothing to draw here.
    final tiles = TileLayer(
      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      userAgentPackageName: 'com.goyonders.goyo',
      tileProvider: DiskCacheTileProvider(),
      evictErrorTileStrategy: EvictErrorTileStrategy.notVisible,
    );

    // The one screen whose ground does not follow the theme. Its tiles are
    // full-colour in both modes (see the note by the TileLayer), so the
    // status bar sits on a pale map whichever theme is on -- and the
    // app-wide style, which correctly tracks the theme everywhere else,
    // puts a white clock on it in dark. Dark icons are right here in both,
    // because the ground is the same in both.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: GoYo.bg,
        body: Stack(
          children: [
            Positioned.fill(
              child: FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCameraFit: initialBounds == null
                      ? null
                      : CameraFit.bounds(
                          bounds: initialBounds,
                          padding: const EdgeInsets.fromLTRB(50, 130, 50, 280)),
                ),
                children: [
                  // Full-colour tiles in both themes (no dark inversion) —
                  // ocean, land and roads keep their real map colours.
                  tiles,
                  // OpenStreetMap tile-usage policy requires visible attribution.
                  RichAttributionWidget(
                    alignment: AttributionAlignment.bottomLeft,
                    attributions: [
                      TextSourceAttribution(
                        'OpenStreetMap contributors',
                        onTap: () => launchUrl(
                          Uri.parse('https://www.openstreetmap.org/copyright'),
                        ),
                      ),
                    ],
                  ),
                  // Road-following green route for each visible day.
                  PolylineLayer(
                    polylines: [
                      for (final r in visible)
                        Polyline(
                          points: r.geometry,
                          strokeWidth: 4.5,
                          color: _routeGreen,
                          borderStrokeWidth: 1.5,
                          borderColor: Colors.white.withValues(alpha: 0.8),
                        ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
                      for (final r in visible)
                        ..._markersForDay(r),
                    ],
                  ),
                ],
              ),
            ),
            _backButton(),
            _dayChips(),
            _summaryCard(spotCount, totalKm, totalMin, allRouted, doneCount,
                stops),
          ],
        ),

      ),
    );
  }

  List<Marker> _markersForDay(_DayRoute r) {
    var no = 0;
    final markers = <Marker>[];
    final stayIdxs = [
      for (var i = 0; i < r.stops.length; i++)
        if (r.stops[i].isStay) i,
    ];
    for (var i = 0; i < r.stops.length; i++) {
      final s = r.stops[i];
      if (s.isStay) {
        final start = r.stops[stayIdxs.first];
        final isStart = i == stayIdxs.first;
        // Round trips end where they start — one labelled pin is enough.
        if (!isStart &&
            s.point.latitude == start.point.latitude &&
            s.point.longitude == start.point.longitude) {
          continue;
        }
        markers.add(Marker(
          point: s.point,
          width: 96,
          height: 58,
          alignment: Alignment.topCenter,
          child: _stayMarker(isStart ? 'Starting point' : 'Ending point'),
        ));
      } else {
        markers.add(Marker(
          point: s.point,
          width: 44,
          height: 50,
          alignment: Alignment.topCenter,
          child: GestureDetector(
            onTap: () => _openStopSheet(s),
            child: _spotMarker(++no, _isCompleted(s)),
          ),
        ));
      }
    }
    // Meal markers are laid on top separately -- they live in r.meals, not
    // r.stops, so they never touch the numbering counter above, the
    // polyline (built from r.geometry, untouched here) or the Google Maps
    // hand-off (built from r.stops, untouched here).
    for (final m in r.meals) {
      markers.add(Marker(
        point: m.point,
        width: 34,
        height: 34,
        alignment: Alignment.center,
        child: GestureDetector(
          onTapDown: (details) => _openMealSheet(m, details.globalPosition),
          child: _mealMarker(),
        ),
      ));
    }
    return markers;
  }

  Widget _backButton() => Positioned(
        top: MediaQuery.of(context).padding.top + 10,
        left: 16,
        child: GestureDetector(
          onTap: () => Navigator.pop(context),
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.line),
              boxShadow: GoYo.softShadow,
            ),
            child: Icon(Icons.arrow_back_rounded, color: GoYo.ink, size: 20),
          ),
        ),
      );

  Widget _dayChips() {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 12,
      left: 70,
      right: 12,
      child: SizedBox(
        height: 40,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            _dayChip('All days', -1),
            // day_index is 0-based on the wire; label it the way a
            // traveller counts, matching the itinerary screen's own tabs.
            for (final d in _dayIndexes) _dayChip('Day ${d + 1}', d),
          ],
        ),
      ),
    );
  }

  Widget _dayChip(String label, int day) {
    final selected = _selectedDay == day;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: () {
          setState(() => _selectedDay = day);
          WidgetsBinding.instance.addPostFrameCallback((_) => _fitVisible());
        },
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: selected ? GoYo.ctaFill : GoYo.card.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(GoYoRadius.card),
            border: Border.all(
                color: selected ? GoYo.ctaFill : GoYo.line),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: selected ? GoYo.onCta : GoYo.ink,
            ),
          ),
        ),
      ),
    );
  }

  Widget _summaryCard(int spotCount, double km, int? minutes, bool routed,
      int done, List<_RouteStop> stops) {
    return Positioned(
      left: 16,
      right: 16,
      bottom: MediaQuery.of(context).padding.bottom + 16,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.card),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _stat(Icons.place_rounded, '$spotCount stops'),
                // "~" while this is still the crow-flies seed. The figure is
                // real, it just is not the driving distance it looks like, and
                // an unmarked straight line reads as a measured road.
                _stat(Icons.route_rounded,
                    _routing
                        ? '…'
                        : '${routed ? '' : '~'}${km.toStringAsFixed(1)} km'),
                _stat(Icons.schedule_rounded,
                    _routing ? '…' : _fmtDurationOrUnknown(minutes)),
                _stat(Icons.check_circle_rounded, '$done done',
                    color: _routeGreen),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _selectedDay < 0
                  ? 'Whole trip · tap a spot to complete it'
                  : 'Day ${_selectedDay + 1} · tap a spot to complete it',
              style: TextStyle(fontSize: 11.5, color: GoYo.textMuted),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: stops.length < 2
                    ? null
                    : () => _openGoogleMaps(stops),
                style: FilledButton.styleFrom(
                  backgroundColor: GoYo.dark ? GoYo.verdigris : GoYo.abyss,
                  foregroundColor: GoYo.onCta,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(GoYoRadius.control)),
                ),
                icon: const Icon(Icons.navigation_rounded, size: 18),
                label: const Text('Open route in Google Maps',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stat(IconData icon, String text, {Color? color}) {
    return Expanded(
      child: Column(
        children: [
          Icon(icon, size: 18, color: color ?? GoYo.accent),
          const SizedBox(height: 3),
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w700, color: GoYo.ink),
          ),
        ],
      ),
    );
  }

  /// Start/end of a day: a location pin with its role written under it.
  Widget _stayMarker(String label) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_on_rounded,
              size: 30,
              color: GoYo.abyss,
              shadows: const [
                Shadow(
                    color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))
              ]),
          Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
            decoration: BoxDecoration(
              color: GoYo.abyss,
              borderRadius: BorderRadius.circular(GoYoRadius.chip),
              border: Border.all(color: Colors.white, width: 1.2),
              boxShadow: const [
                BoxShadow(
                    color: Colors.black26, blurRadius: 4, offset: Offset(0, 1))
              ],
            ),
            child: Text(
              label,
              maxLines: 1,
              style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  color: Colors.white),
            ),
          ),
        ],
      );

  Widget _spotMarker(int number, bool completed) => Container(
        decoration: BoxDecoration(
          color: completed ? _routeGreen : Colors.white,
          shape: BoxShape.circle,
          border: Border.all(
              color: completed ? Colors.white : _routeGreen, width: 2.5),
          boxShadow: const [
            BoxShadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        child: Center(
          child: completed
              ? const Icon(Icons.check_rounded, size: 20, color: Colors.white)
              : Text('$number',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: GoYo.abyss)),
        ),
      );

  /// A resolved meal stop: a rounded badge, not a circle or a pin, coloured
  /// amber rather than navy or green -- a different silhouette *and* a
  /// different colour from both the numbered spot markers and the stay
  /// pins, so it reads at a glance as "somewhere to eat", never as another
  /// numbered sightseeing spot.
  Widget _mealMarker() => Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: GoYo.brass,
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [
            BoxShadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        child: const Icon(Icons.restaurant_rounded, size: 17, color: Colors.white),
      );
}
