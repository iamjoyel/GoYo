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
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/saved_spots_store.dart';
import 'services/secure_http.dart' as http;
import 'services/tile_cache.dart';
import 'widgets/action_popover.dart';
import 'widgets/place_sheet.dart';
import 'widgets/soft.dart';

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

  /// Whether it is a trip somebody shared, which is there to be looked at.
  final bool shared;

  /// The mode the trip was planned for ([tripTravelMode]). It sets the
  /// minutes the map shows and the directions Google Maps is asked for --
  /// both used to be driving whatever the traveller chose.
  final String travelMode;

  const ItineraryMapPage({
    super.key,
    required this.plan,
    this.travelMode = kDefaultTravelMode,
    required this.userEmail,
    this.completedPlaceIds = const {},
    this.completedDays = const {},
    this.shared = false,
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
    // The saved IDs are the store's: its copy at once, a bookmark made
    // anywhere as it happens, and no /saved-places of this page's own.
    _savedPlaceIds.addAll(SavedSpotsStore.instance.ids);
    SavedSpotsStore.instance.addListener(_onSavedSpotsChanged);
    SavedSpotsStore.instance.load(maxAge: SavedSpotsStore.fresh);
    _buildRoutes();
    _loadPlaceData();
  }

  void _onProgressChanged() {
    if (mounted) setState(() {});
  }

  /// Keeps [_savedPlaceIds] a mirror of the store. The spot sheet is handed
  /// it by reference and fills or empties it at the tap; a refusal rolls the
  /// store back, and this rolls the mirror back with it.
  void _onSavedSpotsChanged() {
    if (!mounted) return;
    setState(() {
      _savedPlaceIds
        ..clear()
        ..addAll(SavedSpotsStore.instance.ids);
    });
  }

  @override
  void dispose() {
    ProgressSync.instance.removeListener(_onProgressChanged);
    SavedSpotsStore.instance.removeListener(_onSavedSpotsChanged);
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
    final mode = widget.travelMode;
    if (!drawsRoadRoute(mode)) {
      // No router here knows transit, and a car route labelled transit is
      // the lie this page used to tell. The day keeps its straight-line
      // seed and shows the planner's own (estimated) travel minutes.
      for (final day in widget.plan.days) {
        _routes[day.dayIndex]?.durationMin = plannedTravelMinutes(day);
      }
      if (mounted) setState(() => _routing = false);
      return;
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
          route.durationMin = mapRouteMinutes(mode, result.$2, result.$3);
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
  /// Returns (geometry, km, minutes) or null on any failure. The server
  /// serves the car profile only, so the minutes are the car's; callers
  /// turn them into the trip's own with [mapRouteMinutes].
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

  /// Loads the PlaceModels (plus ratings) that the shared spot popup needs —
  /// the same data the Explore page keeps. The saved IDs come from the store.
  Future<void> _loadPlaceData() async {
    try {
      final email = widget.userEmail;
      // Explore's cached copy, under its key: this was a raw GET of the
      // whole list on every open of the map, and no stop sheet offline.
      final body = await ApiCache.instance.get(
        ApiConfig.placesUri(email),
        ttl: const Duration(minutes: 2),
        persist: true,
        onExpired: _putPlaces,
      );
      if (body != null) _putPlaces(body);
      if (email.isNotEmpty) {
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

  /// Puts a places body in [_placesById]. It is the whole list, so a spot
  /// that is no longer in it goes.
  void _putPlaces(String body) {
    final list = [
      for (final j in jsonDecode(body) as List)
        PlaceModel.fromJson(j as Map<String, dynamic>)
    ];
    _placesById
      ..clear()
      ..addEntries(list.map((p) => MapEntry(p.id, p)));
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  /// Tapping a stop opens THE spot popup — the exact sheet from the Explore
  /// page (image header, rating, save, photos, slide-to-complete, navigate).
  Future<void> _openStopSheet(_RouteStop s) async {
    final id = s.placeId;
    var place = id != null ? _placesById[id] : null;
    if (id != null && place == null) {
      // The list is Explore's copy, up to 2 min old with nothing refreshing
      // it here: a spot added since is missing from it, not unavailable.
      // Asked again once, fresh, before saying so.
      try {
        final body = await ApiCache.instance.get(
          ApiConfig.placesUri(widget.userEmail),
          ttl: const Duration(minutes: 2),
          persist: true,
          force: true,
        );
        if (body != null) _putPlaces(body);
      } catch (_) {}
      if (!mounted) return;
      place = _placesById[id];
    }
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
              Icon(Icons.restaurant_rounded,
                  size: GoYoIconSize.regular, color: GoYo.brassInk),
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

  Uri _googleMapsUri(List<_RouteStop> stops) => googleMapsDirectionsUri(
      [for (final s in stops) s.point], widget.travelMode);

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
        backgroundColor: GoYo.ground,
        appBar: AppBar(
            backgroundColor: GoYo.ground,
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
        backgroundColor: GoYo.ground,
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
        // Over the map: the floating surface.
        child: const SoftIconButton.back(floating: true),
      );

  Widget _dayChips() {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 12 - GoYoSpace.lg,
      left: 70,
      right: 12,
      child: SizedBox(
        // Chips plus room for their shadows: the list clips to its height.
        height: SoftChip.height + GoYoSpace.lg * 2,
        child: ListView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: const EdgeInsets.symmetric(vertical: GoYoSpace.lg),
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
      child: SoftChip(
        label: label,
        floating: true,
        selected: selected,
        onTap: () {
          setState(() => _selectedDay = day);
          WidgetsBinding.instance.addPostFrameCallback((_) => _fitVisible());
        },
      ),
    );
  }

  Widget _summaryCard(int spotCount, double km, int? minutes, bool routed,
      int done, List<_RouteStop> stops) {
    // A sheet's width on a tablet, centred, where it spread four stats ~480 dp
    // apart under a 1643 dp button. 16 dp from the edges on a phone.
    final side = GoYoLayout.sideGutterOf(context,
        maxWidth: GoYoLayout.formMaxWidth, edge: 16);
    return Positioned(
      left: side,
      right: side,
      bottom: MediaQuery.of(context).padding.bottom + 16,
      child: SoftSurface(
        depth: GoYoDepth.floating,
        radius: GoYoRadius.card,
        padding: const EdgeInsets.all(GoYoSpace.lg),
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
                // "~" too when the minutes are the planner's transit
                // estimate: the only way a day has minutes but no route.
                _stat(Icons.schedule_rounded,
                    _routing
                        ? '…'
                        : '${routed || minutes == null ? '' : '~'}'
                            '${_fmtDurationOrUnknown(minutes)}'),
                if (!widget.shared)
                  _stat(Icons.check_circle_rounded, '$done done',
                      color: _routeGreen),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '${_selectedDay < 0 ? 'Whole trip' : 'Day ${_selectedDay + 1}'}'
              ' · tap a spot to ${widget.shared ? 'see' : 'complete'} it',
              style: GoYoType.caption,
            ),
            if (!drawsRoadRoute(widget.travelMode)) ...[
              const SizedBox(height: 4),
              Text(
                'Transit times are estimates. Google Maps has live times.',
                key: const Key('map-transit-estimate'),
                style: GoYoType.caption,
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 12),
            SoftButton.primary(
              label: 'Open route in Google Maps',
              icon: Icons.navigation_rounded,
              expand: true,
              onPressed: stops.length < 2
                  ? null
                  : () => _openGoogleMaps(stops),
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
          Icon(icon, size: GoYoIconSize.regular, color: color ?? GoYo.accent),
          const SizedBox(height: 3),
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoYoType.caption
                .copyWith(fontWeight: FontWeight.w700, color: GoYo.ink),
          ),
        ],
      ),
    );
  }

  /// Start/end of a day: a location pin with its role written under it.
  Widget _stayMarker(String label) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon( // ignore: soft-depth -- map art: the stay pin
              Icons.location_on_rounded,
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
                BoxShadow( // ignore: soft-depth -- map art: marker label drop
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
            BoxShadow( // ignore: soft-depth -- map art: marker drop
                color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        child: Center(
          child: completed
              ? const Icon(Icons.check_rounded,
                  size: GoYoIconSize.regular, color: Colors.white)
              : Text('$number',
                  style: TextStyle(
                      fontSize: 14, // ignore: type-scale -- sized to the marker it numbers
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
            BoxShadow( // ignore: soft-depth -- map art: marker drop
                color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        // onBrass: white on the metallic is 3.0:1 whichever theme is showing.
        child: Icon(Icons.restaurant_rounded,
            size: GoYoIconSize.small, color: GoYo.onBrass),
      );
}

// ── Travel mode: the trip's own, for minutes and hand-off ───────────────

/// Walking and cycling paces, matching backend/itinerary/travel_time.py, so
/// the map and the timeline agree on how long a walk takes.
const double _walkingKmh = 4.5;
const double _cyclingKmh = 15.0;

/// Whether the map can draw a real road route for [mode]. OSRM's public
/// server routes cars, and its road line is a fair path for feet and bikes
/// too; nothing here knows buses or trains, so transit gets none rather
/// than a car route under its name.
bool drawsRoadRoute(String mode) => mode != 'transit';

/// The minutes the map shows for a routed day: the router's own for a car,
/// the road distance at the trip's pace otherwise. Null for transit, which
/// the map does not route (see [plannedTravelMinutes]).
int? mapRouteMinutes(String mode, double roadKm, int routedDrivingMinutes) {
  int atPace(double kmh) => math.max(1, (roadKm / kmh * 60).round());
  switch (mode) {
    case 'walking':
      return atPace(_walkingKmh);
    case 'cycling':
      return atPace(_cyclingKmh);
    case 'transit':
      return null;
    default:
      return routedDrivingMinutes;
  }
}

/// The planner's own travel minutes for [day] -- for transit, its labelled
/// estimate. Null when no travel leg says how long it takes.
int? plannedTravelMinutes(ItineraryDay day) {
  final legs = day.legs
      .where((l) => l.type == 'travel' && l.durationMinutes != null)
      .toList();
  if (legs.isEmpty) return null;
  return legs.fold<int>(0, (sum, l) => sum + l.durationMinutes!);
}

/// Google Maps' name for a trip's travel mode.
String googleMapsTravelMode(String mode) => switch (mode) {
      'walking' => 'walking',
      'cycling' => 'bicycling',
      'transit' => 'transit',
      _ => 'driving',
    };

/// The "Open route in Google Maps" link for a day's [points], in order.
///
/// It always said travelmode=driving, so a walking trip opened driving
/// directions. Google accepts at most nine waypoints, so a longer day is
/// sampled evenly between its first and last stop.
Uri googleMapsDirectionsUri(List<LatLng> points, String mode) {
  String pt(LatLng p) =>
      '${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';
  final origin = points.first, destination = points.last;
  var middle = points.sublist(1, points.length - 1);
  const maxWp = 9;
  if (middle.length > maxWp) {
    final step = middle.length / maxWp;
    middle = [for (var i = 0; i < maxWp; i++) middle[(i * step).floor()]];
  }
  return Uri.parse(
    'https://www.google.com/maps/dir/?api=1'
    '&origin=${pt(origin)}&destination=${pt(destination)}'
    '${middle.isEmpty ? '' : '&waypoints=${middle.map(pt).join('|')}'}'
    '&travelmode=${googleMapsTravelMode(mode)}',
  );
}
