import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:latlong2/latlong.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'models/itinerary_state.dart';
import 'models/place_model.dart';

/// Normal itinerary creation: a guided, multi-page questionnaire that walks
/// the traveller through ten preference questions (where, when, who, pace,
/// environments, interests, budget, transport, stay, structure) plus spot
/// selection, then generates a professional itinerary from the answers.
///
/// Pops with `true` when a plan was generated (the plan itself lands in
/// [ItineraryGlobalState] so the itinerary tab can display it).
class ItineraryWizardPage extends StatefulWidget {
  final List<PlaceModel> savedPlaces;
  final List<CategoryModel> categories;

  /// Edit mode opens on a point-by-point overview of every answer, so a
  /// user tweaking one thing jumps straight to that question instead of
  /// paging through all eight steps again.
  final bool editMode;

  const ItineraryWizardPage({
    super.key,
    required this.savedPlaces,
    required this.categories,
    this.editMode = false,
  });

  @override
  State<ItineraryWizardPage> createState() => _ItineraryWizardPageState();
}

class _ItineraryWizardPageState extends State<ItineraryWizardPage> {
  PageController _pageController = PageController();
  int _step = 0;
  static const int _stepCount = 8;
  bool _generating = false;
  late bool _onOverview;

  ItineraryGlobalState get s => ItineraryGlobalState.instance;

  // Local mirrors for controllers the wizard owns.
  late final TextEditingController _startSearch;

  /// Spots farther than this from BOTH the trip's start and end are hidden
  /// from the picker — a saved beach on another continent has no business
  /// in this trip's list.
  static const double maxSpotDistanceKm = 400;

  static const _needOptions = [
    'Traveling with kids',
    'Wheelchair accessible',
    'No long walks',
    'Vegetarian',
    'Vegan',
    'Halal',
  ];

  static const _environmentOptions = [
    ('outdoors', Icons.terrain_rounded, 'Rugged outdoors'),
    ('city', Icons.location_city_rounded, 'City buzz'),
    ('beach', Icons.beach_access_rounded, 'Beachfront'),
    ('historical', Icons.account_balance_rounded, 'Historical districts'),
  ];

  /// Environments widen the interest set the engine prioritises.
  static const _environmentInterests = {
    'outdoors': ['Mountain', 'Waterfall', 'Campsite'],
    'city': ['Restaurant', 'Cafe', 'Bar'],
    'beach': ['Beach'],
    'historical': ['Palace'],
  };

  /// Every approved spot on the map — fuel for the "Random places" option.
  /// Falls back to the saved list if the fetch fails.
  List<PlaceModel> _allPlaces = [];

  @override
  void initState() {
    super.initState();
    _startSearch = TextEditingController(text: s.stayController.text);
    _onOverview = widget.editMode;
    _syncDayLists();
    _fetchAllPlaces();
  }

  Future<void> _fetchAllPlaces() async {
    try {
      final res =
          await http.get(Uri.parse('${ApiConfig.baseUrl}/api/app/places'));
      if (res.statusCode == 200 && mounted) {
        _allPlaces = (jsonDecode(res.body) as List)
            .map((e) => PlaceModel.fromJson(e))
            .toList();
      }
    } catch (_) {}
  }

  void _jumpToStep(int i) {
    _pageController.dispose();
    setState(() {
      _step = i;
      _onOverview = false;
      _pageController = PageController(initialPage: i);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    _startSearch.dispose();
    super.dispose();
  }

  int get _numDays {
    if (s.startDate == null || s.endDate == null) return 0;
    return s.endDate!.difference(s.startDate!).inDays + 1;
  }

  /// Keeps the per-day lists sized to the selected dates, preserving
  /// whatever the user already customised for earlier days.
  void _syncDayLists() {
    final n = _numDays;
    while (s.dayStartTimes.length < n) {
      s.dayStartTimes.add(s.startTime);
    }
    while (s.dayEndTimes.length < n) {
      s.dayEndTimes.add(s.endTime);
    }
    while (s.dayStartLocs.length < n) {
      s.dayStartLocs.add(null);
    }
    while (s.dayEndLocs.length < n) {
      s.dayEndLocs.add(null);
    }
    if (s.dayStartTimes.length > n) s.dayStartTimes.length = n;
    if (s.dayEndTimes.length > n) s.dayEndTimes.length = n;
    if (s.dayStartLocs.length > n) s.dayStartLocs.length = n;
    if (s.dayEndLocs.length > n) s.dayEndLocs.length = n;
  }

  Map<String, dynamic> get _baseLoc => {
        'lat': s.stayLat,
        'lon': s.stayLon,
        'name':
            s.stayController.text.isNotEmpty ? s.stayController.text : 'Base',
      };

  Map<String, dynamic> _dayStart(int i) => s.dayStartLocs[i] ?? _baseLoc;
  Map<String, dynamic> _dayEnd(int i) => s.dayEndLocs[i] ?? _baseLoc;

  /// Where the whole trip finishes: the last day's end point.
  Map<String, dynamic> get _tripEnd =>
      _numDays > 0 ? _dayEnd(_numDays - 1) : _baseLoc;

  // ── Shared helpers ───────────────────────────────────────────────────

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  double _haversineKm(double lat1, double lon1, double lat2, double lon2) {
    const p = 0.017453292519943295;
    final a = 0.5 -
        math.cos((lat2 - lat1) * p) / 2 +
        math.cos(lat1 * p) *
            math.cos(lat2 * p) *
            (1 - math.cos((lon2 - lon1) * p)) /
            2;
    return 12742 * math.asin(math.sqrt(a));
  }

  /// Extra kilometres a spot adds versus travelling start → end directly.
  /// For round trips (start == end) it degrades to plain distance from base,
  /// which is exactly the "nearby" ranking the questionnaire promises.
  double _detourKm(PlaceModel p) {
    final end = _tripEnd;
    final endLat = (end['lat'] as num).toDouble();
    final endLon = (end['lon'] as num).toDouble();
    final direct = _haversineKm(s.stayLat, s.stayLon, endLat, endLon);
    return _haversineKm(s.stayLat, s.stayLon, p.latitude, p.longitude) +
        _haversineKm(p.latitude, p.longitude, endLat, endLon) -
        direct;
  }

  /// Kilometres from the spot to the nearer of the trip's start and end —
  /// the basis for the 400 km relevance cut-off in the picker.
  double _nearestEndpointKm(PlaceModel p) {
    final end = _tripEnd;
    final dStart =
        _haversineKm(s.stayLat, s.stayLon, p.latitude, p.longitude);
    final dEnd = _haversineKm((end['lat'] as num).toDouble(),
        (end['lon'] as num).toDouble(), p.latitude, p.longitude);
    return math.min(dStart, dEnd);
  }

  Future<(double, double, String)?> _geocode(String query) async {
    final q = query.trim();
    if (q.isEmpty) return null;
    try {
      final url = Uri.parse(
          'https://nominatim.openstreetmap.org/search?q=${Uri.encodeComponent(q)}&format=json&limit=1');
      final res =
          await http.get(url, headers: {'User-Agent': 'com.goyonders.goyo'});
      if (res.statusCode == 200) {
        final List data = jsonDecode(res.body);
        if (data.isNotEmpty) {
          final name = (data[0]['display_name'] as String)
              .split(',')
              .take(2)
              .join(',')
              .trim();
          return (
            double.parse(data[0]['lat']),
            double.parse(data[0]['lon']),
            name.isNotEmpty ? name : q,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  Future<(double, double)?> _pickOnMap(double initLat, double initLon,
      String title, IconData markerIcon) async {
    LatLng picked = LatLng(initLat, initLon);
    return showDialog<(double, double)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          insetPadding: const EdgeInsets.all(20),
          child: Container(
            width: 600,
            height: 480,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(title,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: GoYo.ink)),
                    IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: FlutterMap(
                      options: MapOptions(
                        initialCenter: picked,
                        initialZoom: 12.0,
                        onTap: (_, pos) =>
                            setDialogState(() => picked = pos),
                      ),
                      children: [
                        if (GoYo.dark)
                          ColorFiltered(
                            colorFilter: const ColorFilter.matrix(<double>[
                              -0.2126, -0.7152, -0.0722, 0, 255, //
                              -0.2126, -0.7152, -0.0722, 0, 255, //
                              -0.2126, -0.7152, -0.0722, 0, 255, //
                              0, 0, 0, 1, 0,
                            ]),
                            child: TileLayer(
                              urlTemplate:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.goyonders.goyo',
                            ),
                          )
                        else
                          TileLayer(
                            urlTemplate:
                                'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            userAgentPackageName: 'com.goyonders.goyo',
                          ),
                        // OSM attribution (required by the tile-usage policy).
                        RichAttributionWidget(
                          alignment: AttributionAlignment.bottomLeft,
                          attributions: [
                            TextSourceAttribution(
                              'OpenStreetMap contributors',
                              onTap: () => launchUrl(
                                Uri.parse(
                                    'https://www.openstreetmap.org/copyright'),
                              ),
                            ),
                          ],
                        ),
                        MarkerLayer(markers: [
                          Marker(
                            point: picked,
                            width: 40,
                            height: 40,
                            child: Icon(markerIcon,
                                color: const Color(0xFF2563EB), size: 34),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: GoYo.teal,
                        foregroundColor: GoYo.navy),
                    onPressed: () =>
                        Navigator.pop(ctx, (picked.latitude, picked.longitude)),
                    child: const Text('Set location',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<String> _reverseName(double lat, double lon) async {
    try {
      final url = Uri.parse(
          'https://nominatim.openstreetmap.org/reverse?lat=$lat&lon=$lon&format=json');
      final res =
          await http.get(url, headers: {'User-Agent': 'com.goyonders.goyo'});
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data['display_name'] != null) {
          return (data['display_name'] as String)
              .split(',')
              .take(2)
              .join(',')
              .trim();
        }
      }
    } catch (_) {}
    return '(${lat.toStringAsFixed(2)}, ${lon.toStringAsFixed(2)})';
  }

  // ── Generate ─────────────────────────────────────────────────────────

  String _fmtTime(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _generate() async {
    // Drop selections that fell outside the 400 km relevance radius (e.g.
    // leftovers from a previous trip with a different base).
    final nearbyIds = widget.savedPlaces
        .where((p) => _nearestEndpointKm(p) <= maxSpotDistanceKm)
        .map((p) => p.id)
        .toSet();
    s.selectedItineraryPlaceIds.removeWhere((id) => !nearbyIds.contains(id));
    s.mustSeePlaceIds.removeWhere((id) => !nearbyIds.contains(id));

    // The trip's spot list: hand-picked spots, and in random mode the best
    // of the whole map (saved or not) filling up to ~3 spots per day.
    final placeIds = s.selectedItineraryPlaceIds
        .map((id) => {
              'id': id,
              'is_must_see': s.mustSeePlaceIds.contains(id),
            })
        .toList();
    if (s.autoPickSpots) {
      final need = math.max(_numDays * 3, 3) - placeIds.length;
      if (need > 0) {
        placeIds.addAll([
          for (final id in _bestRandomPicks(need))
            {'id': id, 'is_must_see': false},
        ]);
      }
    }
    if (placeIds.isEmpty) {
      _snack(s.autoPickSpots
          ? 'No spots found near this trip — try a different base.'
          : 'Pick at least one spot for your trip.');
      return;
    }
    setState(() => _generating = true);

    final startStr =
        '${s.startDate!.year}-${s.startDate!.month.toString().padLeft(2, '0')}-${s.startDate!.day.toString().padLeft(2, '0')}T${_fmtTime(s.startTime)}:00';
    final endStr =
        '${s.endDate!.year}-${s.endDate!.month.toString().padLeft(2, '0')}-${s.endDate!.day.toString().padLeft(2, '0')}T${_fmtTime(s.endTime)}:00';

    // Environments widen the engine's interest bias.
    final mergedInterests = <String>{...s.interests};
    for (final env in s.environments) {
      mergedInterests.addAll(_environmentInterests[env] ?? const []);
    }

    _syncDayLists();
    final n = _numDays;

    final payload = {
      'place_ids': placeIds,
      'start_datetime': startStr,
      'end_datetime': endStr,
      'touring_window_start':
          _fmtTime(n > 0 ? s.dayStartTimes[0] : s.startTime),
      'touring_window_end': _fmtTime(n > 0 ? s.dayEndTimes[0] : s.endTime),
      'stay_location': _baseLoc,
      // Each day carries its own window and start/end — the engine follows
      // these over the global fields above.
      'day_plans': [
        for (int i = 0; i < n; i++)
          {
            'window_start': _fmtTime(s.dayStartTimes[i]),
            'window_end': _fmtTime(s.dayEndTimes[i]),
            'start': _dayStart(i),
            'end': _dayEnd(i),
          },
      ],
      'trip_type': s.tripType,
      'pace_preference': s.pace,
      'travel_mode': s.travelMode,
      'extra_buffer_minutes': 15,
      'respect_order': false,
      'interests': mergedInterests.toList(),
      'budget_level': s.budgetLevel,
      'include_meals': s.includeMeals,
      // Rigid plans use the whole day; flexible ones keep 30% open for
      // spontaneous discovery.
      'free_time_ratio': s.structured ? 0.0 : 0.3,
      // Preference metadata — kept with the payload so history/saved trips
      // remember the answers that shaped this itinerary.
      'preferences': {
        'party': s.party,
        'needs': s.travelNeeds.toList(),
        'environments': s.environments.toList(),
        'accommodation': s.accommodation,
        'structured': s.structured,
      },
    };

    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/itinerary/build'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        final plan = ItineraryPlan.fromJson(jsonDecode(res.body));
        s.builtPlan = plan;
        s.lastPayload = payload;
        s.selectedDayIndex = 0;
        s.hasUnsavedReorder = false;
        s.completedDays.clear();
        s.activeHistoryId = null;
        Navigator.pop(context, true);
      } else {
        String detail = res.body;
        try {
          detail = jsonDecode(res.body)['detail'] ?? res.body;
        } catch (_) {}
        _snack('Could not build itinerary: $detail');
      }
    } catch (e) {
      if (mounted) _snack('Network error: $e');
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  // ── Navigation ───────────────────────────────────────────────────────

  bool _validateStep(int step) {
    switch (step) {
      case 0:
        if (s.startDate == null || s.endDate == null) {
          _snack('Pick your travel dates to continue.');
          return false;
        }
        return true;
      default:
        return true;
    }
  }

  void _next() {
    if (!_validateStep(_step)) return;
    // Edit mode: finishing a question returns to the overview instead of
    // marching through the remaining pages.
    if (widget.editMode) {
      setState(() => _onOverview = true);
      return;
    }
    if (_step >= _stepCount - 1) {
      _generate();
      return;
    }
    setState(() => _step++);
    _pageController.animateToPage(_step,
        duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
  }

  void _back() {
    if (_onOverview) {
      Navigator.pop(context, false);
      return;
    }
    if (widget.editMode) {
      setState(() => _onOverview = true);
      return;
    }
    if (_step == 0) {
      Navigator.pop(context, false);
      return;
    }
    setState(() => _step--);
    _pageController.animateToPage(_step,
        duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
  }

  // ── Build ────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GoYo.bg,
      appBar: AppBar(
        backgroundColor: GoYo.bg,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: GoYo.ink),
          onPressed: _back,
        ),
        title: Text(widget.editMode ? 'Edit trip' : 'Plan my trip',
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w800, color: GoYo.ink)),
        actions: [
          if (!_onOverview)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text('${_step + 1}/$_stepCount',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: GoYo.textMuted)),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: _onOverview
            ? _buildOverview()
            : Column(
                children: [
            // Progress bar
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (_step + 1) / _stepCount,
                  minHeight: 5,
                  backgroundColor: GoYo.line,
                  valueColor:
                      const AlwaysStoppedAnimation<Color>(GoYo.teal),
                ),
              ),
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  _stepWhen(),
                  _stepWhere(),
                  _stepWho(),
                  _stepPace(),
                  _stepInterests(),
                  _stepBudgetTransport(),
                  _stepStayStructure(),
                  _stepSpots(),
                ],
              ),
            ),
            // Bottom nav
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Row(
                children: [
                  if (_step > 0)
                    OutlinedButton(
                      onPressed: _generating ? null : _back,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: GoYo.ink,
                        side: BorderSide(color: GoYo.line, width: 1.5),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Back',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  if (_step > 0) const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _generating ? null : _next,
                      icon: _generating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: GoYo.navy))
                          : Icon(
                              widget.editMode
                                  ? Icons.check_rounded
                                  : (_step == _stepCount - 1
                                      ? Icons.auto_awesome_rounded
                                      : Icons.arrow_forward_rounded),
                              size: 18),
                      style: FilledButton.styleFrom(
                        backgroundColor: GoYo.teal,
                        foregroundColor: GoYo.navy,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      label: Text(
                        _generating
                            ? 'Building your trip…'
                            : (widget.editMode
                                ? 'Done'
                                : (_step == _stepCount - 1
                                    ? 'Generate itinerary'
                                    : 'Next')),
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 14.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Edit-mode overview: every answer, point by point ─────────────────

  String _labelFor(String value, Map<String, String> names) =>
      names[value] ?? value;

  String _whenSummary() {
    if (s.startDate == null || s.endDate == null) return 'Dates not set';
    final custom = _numDays > 1 &&
        List.generate(_numDays, (i) => i).any((i) =>
            s.dayStartTimes[i] != s.dayStartTimes[0] ||
            s.dayEndTimes[i] != s.dayEndTimes[0]);
    return '${_fmtDate(s.startDate!)} → ${_fmtDate(s.endDate!)} · $_numDays day${_numDays == 1 ? '' : 's'}'
        '${custom ? ' · custom times per day' : ' · ${_timeLabel(s.dayStartTimes[0])}–${_timeLabel(s.dayEndTimes[0])}'}';
  }

  String _whereSummary() {
    final overrides = s.dayStartLocs.where((l) => l != null).length +
        s.dayEndLocs.where((l) => l != null).length;
    return 'Base: ${s.stayController.text.isNotEmpty ? s.stayController.text : 'Not set'}'
        '${overrides > 0 ? ' · $overrides custom day point${overrides == 1 ? '' : 's'}' : ''}';
  }

  String _whoSummary() {
    final party = _labelFor(s.party, {
      'solo': 'Just me',
      'couple': 'A couple',
      'family': 'Family',
      'group': 'Group of adults',
    });
    return s.travelNeeds.isEmpty
        ? party
        : '$party · ${s.travelNeeds.join(', ')}';
  }

  String _paceSummary() => _labelFor(s.pace, {
        'relaxed': 'Slow & relaxing · up to 3 spots/day',
        'balanced': 'Balanced mix · around 5 spots/day',
        'packed': 'See as much as possible · up to 7 spots/day',
      });

  String _interestsSummary() {
    final parts = <String>[
      ...s.environments.map((e) => _labelFor(e, {
            'outdoors': 'Outdoors',
            'city': 'City',
            'beach': 'Beach',
            'historical': 'Historical',
          })),
      ...s.interests,
    ];
    final meals = s.includeMeals ? 'meals included' : 'no meal stops';
    return parts.isEmpty ? 'No preferences · $meals' : '${parts.join(', ')} · $meals';
  }

  String _budgetSummary() {
    final budget = _labelFor(s.budgetLevel, {
      'low': 'Free & public',
      'medium': 'Moderate mix',
      'high': 'Premium experiences',
    });
    final mode = _labelFor(s.travelMode, {
      'driving': 'own/rental car',
      'bus': 'public transit',
      'walking': 'on foot',
      'cycling': 'cycling',
    });
    return '$budget · $mode';
  }

  String _staySummary() {
    final stay = _labelFor(s.accommodation, {
      'hotel': 'City-centre hotel',
      'hostel': 'Budget hostel',
      'rental': 'Private rental',
      'lodge': 'Nature lodge',
    });
    return '$stay · ${s.structured ? 'planned to the hour' : 'flexible (70/30)'}';
  }

  String _spotsSummary() {
    final n = s.selectedItineraryPlaceIds.length;
    final must = s.mustSeePlaceIds.length;
    final base = n == 0
        ? 'No spots selected yet'
        : '$n spot${n == 1 ? '' : 's'} selected${must > 0 ? ' · $must must-see' : ''}';
    return s.autoPickSpots ? '$base · random best from the map' : base;
  }

  Widget _buildOverview() {
    final rows = <(IconData, String, String)>[
      (Icons.calendar_month_rounded, 'When', _whenSummary()),
      (Icons.place_rounded, 'Where each day starts & ends', _whereSummary()),
      (Icons.groups_rounded, 'Who is travelling', _whoSummary()),
      (Icons.speed_rounded, 'Goal & pace', _paceSummary()),
      (Icons.interests_rounded, 'Surroundings & interests', _interestsSummary()),
      (Icons.account_balance_wallet_rounded, 'Budget & getting around', _budgetSummary()),
      (Icons.hotel_rounded, 'Stay & planning style', _staySummary()),
      (Icons.push_pin_rounded, 'Spots', _spotsSummary()),
    ];

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            children: [
              Text('Your trip, point by point',
                  style: GoogleFonts.inter(
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      color: GoYo.ink)),
              const SizedBox(height: 4),
              Text(
                'Tap any answer to change just that part, then regenerate.',
                style: TextStyle(
                    fontSize: 12.5, color: GoYo.textMuted, height: 1.35),
              ),
              const SizedBox(height: 16),
              for (int i = 0; i < rows.length; i++)
                GestureDetector(
                  onTap: () => _jumpToStep(i),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: GoYo.card,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: GoYo.teal.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Icon(rows[i].$1,
                              size: 18, color: GoYo.tealDark),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${i + 1}. ${rows[i].$2}',
                                  style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: GoYo.ink)),
                              const SizedBox(height: 2),
                              Text(rows[i].$3,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, color: GoYo.textMuted)),
                            ],
                          ),
                        ),
                        Icon(Icons.edit_rounded,
                            size: 16, color: GoYo.tealDark),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _generating ? null : _generate,
              icon: _generating
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.navy))
                  : const Icon(Icons.auto_awesome_rounded, size: 18),
              style: FilledButton.styleFrom(
                backgroundColor: GoYo.teal,
                foregroundColor: GoYo.navy,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              label: Text(
                _generating ? 'Rebuilding your trip…' : 'Regenerate itinerary',
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 14.5),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ── Step scaffolding ─────────────────────────────────────────────────

  Widget _stepShell(String title, String subtitle, List<Widget> children) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      children: [
        Text(title,
            style: GoogleFonts.inter(
                fontSize: 21, fontWeight: FontWeight.w900, color: GoYo.ink)),
        const SizedBox(height: 4),
        Text(subtitle,
            style:
                TextStyle(fontSize: 13, color: GoYo.textMuted, height: 1.35)),
        const SizedBox(height: 18),
        ...children,
      ],
    );
  }

  Widget _choiceCard({
    required bool selected,
    required IconData icon,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? GoYo.navy : GoYo.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? GoYo.navy : GoYo.line),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 22, color: selected ? GoYo.teal : GoYo.tealDark),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: selected ? Colors.white : GoYo.ink)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: TextStyle(
                            fontSize: 12,
                            color: selected
                                ? Colors.white.withValues(alpha: 0.75)
                                : GoYo.textMuted)),
                  ],
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_circle_rounded,
                  size: 20, color: GoYo.teal),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap,
      {IconData? icon}) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? GoYo.navy : GoYo.bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? GoYo.navy : GoYo.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon,
                  size: 14, color: selected ? GoYo.teal : GoYo.textMuted),
              const SizedBox(width: 5),
            ],
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : GoYo.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _fieldLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 6),
        child: Text(text,
            style: GoogleFonts.inter(
                fontSize: 13.5, fontWeight: FontWeight.w800, color: GoYo.ink)),
      );

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 13, color: GoYo.textMuted),
        filled: true,
        fillColor: GoYo.card,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: GoYo.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: GoYo.line),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );

  // ── Step 1: Where ────────────────────────────────────────────────────

  Widget _stepWhere() {
    _syncDayLists();
    final n = _numDays;
    return _stepShell(
      'Where does each day start and end?',
      'Set your base once — every day defaults to it. Any day can start or end somewhere else (a new hotel, the airport).',
      [
        _fieldLabel('Base'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _startSearch,
                style: TextStyle(fontSize: 13.5, color: GoYo.ink),
                decoration: _dec('Search address or city…'),
                onSubmitted: (q) async {
                  final r = await _geocode(q);
                  if (!mounted) return;
                  if (r == null) {
                    _snack('Address not found — try the map pin.');
                    return;
                  }
                  setState(() {
                    s.stayLat = r.$1;
                    s.stayLon = r.$2;
                    s.stayController.text = r.$3;
                    _startSearch.text = r.$3;
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            _mapButton(() async {
              final r = await _pickOnMap(
                  s.stayLat, s.stayLon, 'Set base', Icons.hotel);
              if (r == null || !mounted) return;
              s.stayLat = r.$1;
              s.stayLon = r.$2;
              final name = await _reverseName(r.$1, r.$2);
              if (!mounted) return;
              setState(() {
                s.stayController.text = name;
                _startSearch.text = name;
              });
            }),
          ],
        ),
        const SizedBox(height: 8),
        _locationSummary(Icons.hotel_rounded, s.stayController.text),
        const SizedBox(height: 18),
        if (n == 0)
          Text('Pick your travel dates first to plan each day.',
              style: TextStyle(fontSize: 12.5, color: GoYo.textMuted))
        else ...[
          _fieldLabel('Day by day'),
          for (int i = 0; i < n; i++) _dayLocationCard(i),
        ],
      ],
    );
  }

  Widget _dayLocationCard(int i) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: GoYo.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Day ${i + 1}',
              style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GoYo.tealDark)),
          const SizedBox(height: 8),
          _dayLocRow(i, isStart: true),
          const SizedBox(height: 6),
          _dayLocRow(i, isStart: false),
        ],
      ),
    );
  }

  Widget _dayLocRow(int i, {required bool isStart}) {
    final override = isStart ? s.dayStartLocs[i] : s.dayEndLocs[i];
    final loc = override ?? _baseLoc;
    return Row(
      children: [
        Icon(isStart ? Icons.trip_origin_rounded : Icons.flag_rounded,
            size: 15, color: isStart ? GoYo.tealDark : GoYo.amber),
        const SizedBox(width: 8),
        SizedBox(
          width: 36,
          child: Text(isStart ? 'Start' : 'End',
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: GoYo.textMuted)),
        ),
        Expanded(
          child: Text(
            override == null ? 'Base · ${loc['name']}' : '${loc['name']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: override == null ? GoYo.textMuted : GoYo.ink),
          ),
        ),
        GestureDetector(
          onTap: () => _editDayLocation(i, isStart: isStart),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child:
                Icon(Icons.edit_rounded, size: 16, color: GoYo.tealDark),
          ),
        ),
      ],
    );
  }

  Future<void> _editDayLocation(int i, {required bool isStart}) async {
    final list = isStart ? s.dayStartLocs : s.dayEndLocs;
    final label = 'Day ${i + 1} ${isStart ? 'start' : 'end'}';
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: GoYo.card,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(label,
                  style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
            ListTile(
              leading: Icon(Icons.hotel_rounded,
                  size: 20, color: GoYo.tealDark),
              title: Text('Use base',
                  style: TextStyle(fontSize: 14, color: GoYo.ink)),
              onTap: () => Navigator.pop(ctx, 'base'),
            ),
            ListTile(
              leading: Icon(Icons.search_rounded,
                  size: 20, color: GoYo.tealDark),
              title: Text('Search a place',
                  style: TextStyle(fontSize: 14, color: GoYo.ink)),
              onTap: () => Navigator.pop(ctx, 'search'),
            ),
            ListTile(
              leading: Icon(Icons.pin_drop_rounded,
                  size: 20, color: GoYo.tealDark),
              title: Text('Pick on the map',
                  style: TextStyle(fontSize: 14, color: GoYo.ink)),
              onTap: () => Navigator.pop(ctx, 'map'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    if (action == 'base') {
      setState(() => list[i] = null);
    } else if (action == 'search') {
      final controller = TextEditingController();
      final query = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: GoYo.card,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          title: Text(label,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink)),
          content: TextField(
            controller: controller,
            autofocus: true,
            style: TextStyle(fontSize: 14, color: GoYo.ink),
            decoration: _dec('Address, city or landmark…'),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              style: FilledButton.styleFrom(
                  backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
              child: const Text('Set',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
      if (query == null || query.trim().isEmpty || !mounted) return;
      final r = await _geocode(query);
      if (!mounted) return;
      if (r == null) {
        _snack('Address not found — try the map pin.');
        return;
      }
      setState(() => list[i] = {'lat': r.$1, 'lon': r.$2, 'name': r.$3});
    } else if (action == 'map') {
      final current = list[i] ?? _baseLoc;
      final r = await _pickOnMap(
          (current['lat'] as num).toDouble(),
          (current['lon'] as num).toDouble(),
          label,
          isStart ? Icons.trip_origin : Icons.flag);
      if (r == null || !mounted) return;
      final name = await _reverseName(r.$1, r.$2);
      if (!mounted) return;
      setState(() => list[i] = {'lat': r.$1, 'lon': r.$2, 'name': name});
    }
  }

  Widget _mapButton(VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: GoYo.navy,
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(Icons.pin_drop_rounded, size: 20, color: GoYo.teal),
        ),
      );

  Widget _locationSummary(IconData icon, String name) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: GoYo.teal.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: GoYo.tealDark),
            const SizedBox(width: 8),
            Expanded(
              child: Text(name.isEmpty ? 'Not set' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink)),
            ),
          ],
        ),
      );

  // ── Step 2: When ─────────────────────────────────────────────────────

  String _fmtDate(DateTime d) =>
      '${d.day} ${['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]} ${d.year}';

  Widget _stepWhen() {
    return _stepShell(
      'When are you travelling?',
      'Exact dates plus the daily window you want to be out and about — departure to wrap-up.',
      [
        _fieldLabel('Travel dates'),
        GestureDetector(
          onTap: () async {
            final picked = await showDateRangePicker(
              context: context,
              initialDateRange: s.startDate != null && s.endDate != null
                  ? DateTimeRange(start: s.startDate!, end: s.endDate!)
                  : null,
              firstDate: DateTime.now(),
              lastDate: DateTime(2100),
              builder: (context, child) => Theme(
                data: Theme.of(context).copyWith(
                  colorScheme: GoYo.dark
                      ? const ColorScheme.dark(
                          primary: GoYo.teal,
                          onPrimary: GoYo.navy,
                          surface: Color(0xFF161B28),
                        )
                      : const ColorScheme.light(
                          primary: GoYo.teal,
                          onPrimary: GoYo.navy,
                          onSurface: GoYo.navy,
                        ),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
            );
            if (picked != null) {
              setState(() {
                s.startDate = picked.start;
                s.endDate = picked.end;
                _syncDayLists();
              });
            }
          },
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: GoYo.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.calendar_month_rounded,
                    size: 20, color: GoYo.tealDark),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    s.startDate != null && s.endDate != null
                        ? '${_fmtDate(s.startDate!)}  →  ${_fmtDate(s.endDate!)}'
                        : 'Select your dates',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: s.startDate != null
                            ? GoYo.ink
                            : GoYo.textMuted),
                  ),
                ),
                Icon(Icons.edit_calendar_rounded,
                    size: 17, color: GoYo.textMuted),
              ],
            ),
          ),
        ),
        if (s.startDate != null && s.endDate != null) ...[
          const SizedBox(height: 8),
          Text(
            '$_numDays day trip',
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w700, color: GoYo.tealDark),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _fieldLabel('Times for each day'),
              const Spacer(),
              if (_numDays > 1)
                TextButton(
                  onPressed: () => setState(() {
                    for (int i = 1; i < _numDays; i++) {
                      s.dayStartTimes[i] = s.dayStartTimes[0];
                      s.dayEndTimes[i] = s.dayEndTimes[0];
                    }
                  }),
                  child: Text('Apply day 1 to all',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: GoYo.tealDark)),
                ),
            ],
          ),
          for (int i = 0; i < _numDays; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 52,
                    child: Text('Day ${i + 1}',
                        style: GoogleFonts.inter(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: GoYo.tealDark)),
                  ),
                  Expanded(child: _dayTimeChip(i, isStart: true)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.arrow_forward_rounded,
                        size: 14, color: GoYo.textMuted),
                  ),
                  Expanded(child: _dayTimeChip(i, isStart: false)),
                ],
              ),
            ),
        ] else ...[
          const SizedBox(height: 12),
          Text('Pick your dates to set the times for each day.',
              style: TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
        ],
      ],
    );
  }

  String _timeLabel(TimeOfDay t) {
    final period = t.hour >= 12 ? 'PM' : 'AM';
    int h = t.hour % 12;
    if (h == 0) h = 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} $period';
  }

  Widget _dayTimeChip(int i, {required bool isStart}) {
    final t = isStart ? s.dayStartTimes[i] : s.dayEndTimes[i];
    return GestureDetector(
      onTap: () async {
        final picked = await showTimePicker(
          context: context,
          initialTime: t,
          builder: (context, child) => Theme(
            data: Theme.of(context).copyWith(
              colorScheme: GoYo.dark
                  ? const ColorScheme.dark(
                      primary: GoYo.teal,
                      onPrimary: GoYo.navy,
                      surface: Color(0xFF161B28),
                    )
                  : const ColorScheme.light(
                      primary: GoYo.tealDark,
                      onPrimary: Colors.white,
                      onSurface: GoYo.navy,
                    ),
            ),
            child: child ?? const SizedBox.shrink(),
          ),
        );
        if (picked != null) {
          setState(() {
            if (isStart) {
              s.dayStartTimes[i] = picked;
            } else {
              s.dayEndTimes[i] = picked;
            }
          });
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: GoYo.bg,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          _timeLabel(t),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w800, color: GoYo.ink),
        ),
      ),
    );
  }

  // ── Step 3: Who ──────────────────────────────────────────────────────

  Widget _stepWho() {
    return _stepShell(
      'Who is travelling?',
      'Group size and any specific needs shape how the days are paced.',
      [
        _choiceCard(
          selected: s.party == 'solo',
          icon: Icons.person_rounded,
          title: 'Just me',
          subtitle: 'Solo adventure',
          onTap: () => setState(() => s.party = 'solo'),
        ),
        _choiceCard(
          selected: s.party == 'couple',
          icon: Icons.favorite_rounded,
          title: 'A couple',
          onTap: () => setState(() => s.party = 'couple'),
        ),
        _choiceCard(
          selected: s.party == 'family',
          icon: Icons.family_restroom_rounded,
          title: 'Family',
          subtitle: 'Traveling with children',
          onTap: () => setState(() => s.party = 'family'),
        ),
        _choiceCard(
          selected: s.party == 'group',
          icon: Icons.groups_rounded,
          title: 'Group of adults',
          onTap: () => setState(() => s.party = 'group'),
        ),
        const SizedBox(height: 8),
        _fieldLabel('Anything we should plan around? (optional)'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _needOptions
              .map((n) => _chip(n, s.travelNeeds.contains(n), () {
                    setState(() {
                      if (!s.travelNeeds.add(n)) s.travelNeeds.remove(n);
                    });
                  }))
              .toList(),
        ),
      ],
    );
  }

  // ── Step 4: Pace ─────────────────────────────────────────────────────

  Widget _stepPace() {
    return _stepShell(
      "What's the goal and pace?",
      'From aggressively seeing everything to a slow, restful getaway.',
      [
        _choiceCard(
          selected: s.pace == 'relaxed',
          icon: Icons.self_improvement_rounded,
          title: 'Slow & relaxing',
          subtitle: 'Up to 3 spots a day, plenty of breathing room',
          onTap: () => setState(() => s.pace = 'relaxed'),
        ),
        _choiceCard(
          selected: s.pace == 'balanced',
          icon: Icons.balance_rounded,
          title: 'Balanced mix',
          subtitle: 'Around 5 spots a day — see a lot, still unwind',
          onTap: () => setState(() => s.pace = 'balanced'),
        ),
        _choiceCard(
          selected: s.pace == 'packed',
          icon: Icons.bolt_rounded,
          title: 'See as much as possible',
          subtitle: 'Up to 7 spots a day, maximum coverage',
          onTap: () => setState(() => s.pace = 'packed'),
        ),
      ],
    );
  }

  // ── Step 5: Environments & interests ─────────────────────────────────

  Widget _stepInterests() {
    return _stepShell(
      'What draws you in?',
      'The surroundings you gravitate toward, and the activities you care about most.',
      [
        _fieldLabel('Daily surroundings'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _environmentOptions
              .map((e) => _chip(e.$3, s.environments.contains(e.$1), () {
                    setState(() {
                      if (!s.environments.add(e.$1)) {
                        s.environments.remove(e.$1);
                      }
                    });
                  }, icon: e.$2))
              .toList(),
        ),
        const SizedBox(height: 18),
        _fieldLabel('Core interests'),
        if (widget.categories.isEmpty)
          Text('Interests will appear once categories load.',
              style: TextStyle(fontSize: 12.5, color: GoYo.textMuted))
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: widget.categories
                .map((c) => _chip(c.name, s.interests.contains(c.name), () {
                      setState(() {
                        if (!s.interests.add(c.name)) {
                          s.interests.remove(c.name);
                        }
                      });
                    }))
                .toList(),
          ),
        const SizedBox(height: 18),
        _fieldLabel('Food & dining'),
        Row(
          children: [
            Expanded(
              child: _chip(
                'Include meal stops',
                s.includeMeals,
                () => setState(() => s.includeMeals = true),
                icon: Icons.restaurant_rounded,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _chip(
                "I'll sort food myself",
                !s.includeMeals,
                () => setState(() => s.includeMeals = false),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Step 6: Budget & transport ───────────────────────────────────────

  Widget _stepBudgetTransport() {
    return _stepShell(
      'Budget and getting around',
      'Your daily spend for activities, and how you prefer to move once you arrive.',
      [
        _fieldLabel('Daily budget for activities'),
        _choiceCard(
          selected: s.budgetLevel == 'low',
          icon: Icons.savings_rounded,
          title: 'Keep it free & public',
          subtitle: 'Free attractions, street food, public spaces',
          onTap: () => setState(() => s.budgetLevel = 'low'),
        ),
        _choiceCard(
          selected: s.budgetLevel == 'medium',
          icon: Icons.account_balance_wallet_rounded,
          title: 'Moderate mix',
          subtitle: 'A few paid attractions, casual dining',
          onTap: () => setState(() => s.budgetLevel = 'medium'),
        ),
        _choiceCard(
          selected: s.budgetLevel == 'high',
          icon: Icons.diamond_rounded,
          title: 'Premium experiences',
          subtitle: 'Guided tours, fine dining, no compromises',
          onTap: () => setState(() => s.budgetLevel = 'high'),
        ),
        const SizedBox(height: 10),
        _fieldLabel('Getting around'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _chip('Own / rental car', s.travelMode == 'driving',
                () => setState(() => s.travelMode = 'driving'),
                icon: Icons.directions_car_rounded),
            _chip('Public transit', s.travelMode == 'bus',
                () => setState(() => s.travelMode = 'bus'),
                icon: Icons.directions_bus_rounded),
            _chip('On foot', s.travelMode == 'walking',
                () => setState(() => s.travelMode = 'walking'),
                icon: Icons.directions_walk_rounded),
            _chip('Cycling', s.travelMode == 'cycling',
                () => setState(() => s.travelMode = 'cycling'),
                icon: Icons.directions_bike_rounded),
          ],
        ),
      ],
    );
  }

  // ── Step 7: Stay & structure ─────────────────────────────────────────

  Widget _stepStayStructure() {
    return _stepShell(
      'Your stay and planning style',
      'Where you sleep and how tightly you want the days scheduled.',
      [
        _fieldLabel('Accommodation'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _chip('City-centre hotel', s.accommodation == 'hotel',
                () => setState(() => s.accommodation = 'hotel'),
                icon: Icons.apartment_rounded),
            _chip('Budget hostel', s.accommodation == 'hostel',
                () => setState(() => s.accommodation = 'hostel'),
                icon: Icons.bed_rounded),
            _chip('Private rental', s.accommodation == 'rental',
                () => setState(() => s.accommodation = 'rental'),
                icon: Icons.house_rounded),
            _chip('Nature lodge', s.accommodation == 'lodge',
                () => setState(() => s.accommodation = 'lodge'),
                icon: Icons.cabin_rounded),
          ],
        ),
        const SizedBox(height: 18),
        _fieldLabel('How structured should the itinerary be?'),
        _choiceCard(
          selected: !s.structured,
          icon: Icons.explore_rounded,
          title: 'Flexible with anchors',
          subtitle:
              '70% planned, 30% left open each day for spontaneous discovery',
          onTap: () => setState(() => s.structured = false),
        ),
        _choiceCard(
          selected: s.structured,
          icon: Icons.schedule_rounded,
          title: 'Planned to the hour',
          subtitle: 'Every block scheduled — maximum sights per day',
          onTap: () => setState(() => s.structured = true),
        ),
      ],
    );
  }

  // ── Step 8: Spots ────────────────────────────────────────────────────

  /// Random-places mode: the best spots from the WHOLE map (saved or not)
  /// within the trip's relevance radius, excluding already-picked ids —
  /// top-rated first (popularity, then route-fit tiebreaks), sampled from
  /// twice the needed pool so every generation differs.
  List<int> _bestRandomPicks(int need) {
    final source = _allPlaces.isNotEmpty ? _allPlaces : widget.savedPlaces;
    final candidates = source
        .where((p) =>
            !s.selectedItineraryPlaceIds.contains(p.id) &&
            _nearestEndpointKm(p) <= maxSpotDistanceKm)
        .toList()
      ..sort((a, b) {
        final r = b.rating.compareTo(a.rating);
        if (r != 0) return r;
        final n = b.numRatings.compareTo(a.numRatings);
        if (n != 0) return n;
        return _detourKm(a).compareTo(_detourKm(b));
      });
    final pool = candidates.take(need * 2).toList()..shuffle();
    return [for (final p in pool.take(need)) p.id];
  }

  /// The "Random places" offer card at the top of the spot picker.
  Widget _randomPlacesCard() {
    final on = s.autoPickSpots;
    return GestureDetector(
      onTap: () => setState(() => s.autoPickSpots = !on),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: on ? GoYo.teal.withValues(alpha: 0.12) : GoYo.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: on ? GoYo.tealDark : GoYo.line, width: on ? 1.5 : 1),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.casino_rounded,
                  size: 21, color: GoYo.tealDark),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Random places',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const SizedBox(height: 2),
                  Text(
                    'GoYo fills your days with the best-rated spots from the '
                    'whole map — including ones you haven\'t saved.',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: GoYo.textMuted,
                        height: 1.3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              on
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: on ? GoYo.tealDark : GoYo.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepSpots() {
    final end = _tripEnd;
    final endsSame = (end['lat'] as num).toDouble() == s.stayLat &&
        (end['lon'] as num).toDouble() == s.stayLon;
    // Relevance cut-off: saved places farther than 400 km from both the
    // trip's start and end don't belong in this trip's picker at all.
    final nearby = widget.savedPlaces
        .where((p) => _nearestEndpointKm(p) <= maxSpotDistanceKm)
        .toList();
    final hiddenCount = widget.savedPlaces.length - nearby.length;
    // Rank by how well each spot sits on the route (or by distance from
    // base for round trips), so the list naturally avoids picks that drag
    // the trip across the map.
    final ranked = nearby
      ..sort((a, b) => _detourKm(a).compareTo(_detourKm(b)));

    return _stepShell(
      'Pick your spots',
      endsSame
          ? 'Your saved places within ${maxSpotDistanceKm.round()} km of your base, nearest first.'
          : 'Your saved places near your route, ranked by how neatly they fit between your start and end points.',
      [
        // Random-places offer — always available, even with nothing saved.
        _randomPlacesCard(),
        if (hiddenCount > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: GoYo.bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  Icon(Icons.visibility_off_rounded,
                      size: 15, color: GoYo.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$hiddenCount saved spot${hiddenCount == 1 ? '' : 's'} hidden — more than ${maxSpotDistanceKm.round()} km from this trip.',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: GoYo.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (ranked.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: GoYo.line),
            ),
            child: Column(
              children: [
                Icon(Icons.bookmark_border_rounded,
                    size: 34, color: GoYo.textMuted),
                const SizedBox(height: 8),
                Text('No saved spots yet',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink)),
                const SizedBox(height: 4),
                Text(
                  'Bookmark places on the Explore map first — then come back to plan.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
              ],
            ),
          )
        else ...[
          Row(
            children: [
              Text(
                '${s.selectedItineraryPlaceIds.length} of ${ranked.length} selected',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: GoYo.textMuted),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => setState(() {
                  if (s.selectedItineraryPlaceIds.length == ranked.length) {
                    s.selectedItineraryPlaceIds.clear();
                    s.mustSeePlaceIds.clear();
                  } else {
                    s.selectedItineraryPlaceIds
                        .addAll(ranked.map((p) => p.id));
                  }
                }),
                child: Text(
                  s.selectedItineraryPlaceIds.length == ranked.length
                      ? 'Clear all'
                      : 'Select all',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: GoYo.tealDark),
                ),
              ),
            ],
          ),
          ...ranked.map((p) {
            final selected = s.selectedItineraryPlaceIds.contains(p.id);
            final mustSee = s.mustSeePlaceIds.contains(p.id);
            final detour = _detourKm(p);
            final onRoute = !endsSame && detour < 12;
            return GestureDetector(
              onTap: () => setState(() {
                if (selected) {
                  s.selectedItineraryPlaceIds.remove(p.id);
                  s.mustSeePlaceIds.remove(p.id);
                } else {
                  s.selectedItineraryPlaceIds.add(p.id);
                }
              }),
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: selected ? GoYo.teal.withValues(alpha: 0.1) : GoYo.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: selected ? GoYo.tealDark : GoYo.line,
                      width: selected ? 1.5 : 1),
                ),
                child: Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 20,
                      color: selected ? GoYo.tealDark : GoYo.textMuted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.placeName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: GoYo.ink)),
                          const SizedBox(height: 2),
                          Text(
                            endsSame
                                ? '${_haversineKm(s.stayLat, s.stayLon, p.latitude, p.longitude).toStringAsFixed(1)} km from base'
                                : (onRoute
                                    ? 'On your route · +${detour.toStringAsFixed(1)} km detour'
                                    : '+${detour.toStringAsFixed(1)} km off the route'),
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color:
                                    onRoute ? GoYo.tealDark : GoYo.textMuted),
                          ),
                        ],
                      ),
                    ),
                    if (selected)
                      GestureDetector(
                        onTap: () => setState(() {
                          if (!s.mustSeePlaceIds.add(p.id)) {
                            s.mustSeePlaceIds.remove(p.id);
                          }
                        }),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            mustSee
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            size: 22,
                            color: mustSee ? GoYo.amber : GoYo.textMuted,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          }),
        ],
      ],
    );
  }
}
