import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:latlong2/latlong.dart';

import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/time_window.dart';
import 'models/itinerary_state.dart';
import 'models/place_model.dart';
import 'widgets/action_popover.dart';
import 'services/tile_cache.dart';
import 'services/load_state.dart';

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
  static const int _stepCount = 9;
  bool _generating = false;
  late bool _onOverview;

  ItineraryGlobalState get s => ItineraryGlobalState.instance;

  // Local mirrors for controllers the wizard owns.
  late final TextEditingController _startSearch;

  // Area picker (step 0): free-text search against the backend's area
  // resolver, debounced so typing doesn't fire a request per keystroke.
  late final TextEditingController _areaSearchCtrl;
  Timer? _areaDebounce;
  List<Map<String, dynamic>> _areaResults = const [];
  bool _areaSearching = false;
  String? _areaMessage;

  /// Distance beyond which a carried-over selection or must-see (e.g. a
  /// leftover from a previous trip with a different base, or from the
  /// "Plan a trip with these spots" shortcut on Saved) is dropped before
  /// generating — see [_generate].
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

  /// Every approved spot on the map — source for the chosen area's spot
  /// suggestions (see [splitAreaSpots]). Falls back to the saved list if
  /// the fetch fails.
  List<PlaceModel> _allPlaces = [];

  @override
  void initState() {
    super.initState();
    _startSearch = TextEditingController(text: s.stayController.text);
    _areaSearchCtrl = TextEditingController(text: s.areaName ?? '');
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
    _areaDebounce?.cancel();
    _areaSearchCtrl.dispose();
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

  /// Where the trip is based. Until the traveller actually sets one, the
  /// chosen area's own centre stands in: the stay fields are seeded with an
  /// Edinburgh placeholder, and sending that unasked would put a Paris
  /// trip's base in Scotland and route every day from there.
  Map<String, dynamic> get _baseLoc {
    if (!s.stayIsSet && s.areaLat != null && s.areaLon != null) {
      return {
        'lat': s.areaLat,
        'lon': s.areaLon,
        'name': s.areaName ?? 'Base',
      };
    }
    return {
      'lat': s.stayLat,
      'lon': s.stayLon,
      'name':
          s.stayController.text.isNotEmpty ? s.stayController.text : 'Base',
    };
  }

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

  /// Kilometres from the spot to the nearer of the trip's start and end —
  /// the basis for the 400 km relevance cut-off in the picker.
  double _nearestEndpointKm(PlaceModel p) {
    final start = _baseLoc;
    final end = _tripEnd;
    final dStart = _haversineKm((start['lat'] as num).toDouble(),
        (start['lon'] as num).toDouble(), p.latitude, p.longitude);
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
      final res = await http
          .get(url, headers: {'User-Agent': ApiConfig.userAgent})
          .timeout(const Duration(seconds: 10));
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
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(GoYoRadius.card)),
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
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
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
                              tileProvider: DiskCacheTileProvider(),
                              evictErrorTileStrategy:
                                  EvictErrorTileStrategy.notVisible,
                            ),
                          )
                        else
                          TileLayer(
                            urlTemplate:
                                'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            userAgentPackageName: 'com.goyonders.goyo',
                            tileProvider: DiskCacheTileProvider(),
                            evictErrorTileStrategy:
                                EvictErrorTileStrategy.notVisible,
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
                        backgroundColor: GoYo.verdigris,
                        foregroundColor: GoYo.abyss),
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
      final res = await http
          .get(url, headers: {'User-Agent': ApiConfig.userAgent})
          .timeout(const Duration(seconds: 10));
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

  Future<void> _generate() async {
    // The v2 planner (POST /itinerary/plan) discovers spots inside a real
    // OSM boundary itself -- unlike the legacy engine, there is no
    // area-less request it understands. Step 0 already blocks navigating
    // past it without an area chosen, but _generate() is also reachable
    // from the edit-mode overview (a jump straight to the last step), so
    // it re-checks here rather than trust a validation pass that ran on a
    // different step.
    if (s.areaName == null ||
        s.areaName!.isEmpty ||
        s.areaOsmType == null ||
        s.areaOsmId == null ||
        s.areaBbox == null ||
        s.areaBbox!.length != 4) {
      _snack('Pick an area to explore before generating your trip.');
      return;
    }

    // Drop must-see/carried-over selections that fell outside the 400 km
    // relevance radius (e.g. leftovers from a previous trip with a
    // different base) before they're folded into must_see_ids below.
    final nearbyIds = widget.savedPlaces
        .where((p) => _nearestEndpointKm(p) <= maxSpotDistanceKm)
        .map((p) => p.id)
        .toSet();
    s.selectedItineraryPlaceIds.removeWhere((id) => !nearbyIds.contains(id));
    s.mustSeePlaceIds.removeWhere((id) => !nearbyIds.contains(id));

    setState(() => _generating = true);

    _syncDayLists();

    final payload = buildItineraryPlanPayload(
      areaName: s.areaName!,
      areaOsmType: s.areaOsmType!,
      areaOsmId: s.areaOsmId!,
      areaBbox: s.areaBbox!,
      startDate: s.startDate!,
      endDate: s.endDate!,
      dayStartTimes: s.dayStartTimes,
      dayEndTimes: s.dayEndTimes,
      dayStartLocs: s.dayStartLocs,
      dayEndLocs: s.dayEndLocs,
      startLocation: _baseLoc,
      endLocation: _tripEnd,
      pace: s.pace,
      travelMode: s.travelMode,
      budgetLevel: s.budgetLevel,
      interests: s.interests,
      environments: s.environments,
      environmentInterests: _environmentInterests,
      party: s.party,
      travelNeeds: s.travelNeeds,
      mustSeeIds: s.mustSeePlaceIds,
      selectedIds: s.selectedItineraryPlaceIds,
      avoidIds: s.avoidPlaceIds,
      includeMeals: s.includeMeals,
      structured: s.structured,
      extraBufferMinutes: 15,
    );

    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/itinerary/plan'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
        // Trip planning talks to OSRM, Overpass and Nominatim before it
        // answers, so it gets the longer deadline -- but it gets one.
        timeout: http.kSlowRequestTimeout,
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
        // A 400 here is itinerary/requirements.py's RequirementsError --
        // its message is already written to be shown to a human, so it's
        // surfaced as-is instead of a generic failure string.
        String detail = res.body;
        try {
          detail = jsonDecode(res.body)['detail'] ?? res.body;
        } catch (_) {}
        _snack('Could not build itinerary: $detail');
      }
    } catch (e) {
      if (mounted) _snack(LoadOutcome.failed(classifyError(e)).message);
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  // ── Navigation ───────────────────────────────────────────────────────

  bool _validateStep(int step) {
    switch (step) {
      case 0:
        if (s.areaName == null || s.areaName!.isEmpty) {
          _snack('Pick an area to explore to continue.');
          return false;
        }
        return true;
      case 1:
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
    // The keyboard belongs to the step that asked for typing. Left up, it
    // followed the traveller onto the dates page and covered the third day's
    // times.
    FocusScope.of(context).unfocus();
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
        duration: GoYoMotion.quick, curve: Curves.easeOut);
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
        duration: GoYoMotion.quick, curve: Curves.easeOut);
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
                      const AlwaysStoppedAnimation<Color>(GoYo.verdigris),
                ),
              ),
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  _stepArea(),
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
                            borderRadius: BorderRadius.circular(GoYoRadius.control)),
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
                                  strokeWidth: 2, color: GoYo.abyss))
                          : Icon(
                              widget.editMode
                                  ? Icons.check_rounded
                                  : (_step == _stepCount - 1
                                      ? Icons.auto_awesome_rounded
                                      : Icons.arrow_forward_rounded),
                              size: 18),
                      style: FilledButton.styleFrom(
                        backgroundColor: GoYo.verdigris,
                        foregroundColor: GoYo.abyss,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(GoYoRadius.control)),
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

  String _areaSummary() {
    if (s.areaName == null || s.areaName!.isEmpty) return 'Not chosen yet';
    final n = s.areaSpotCount;
    // No count when none was looked up -- say nothing rather than "0".
    if (n == null) return s.areaName!;
    return '${s.areaName} · $n approved spot${n == 1 ? '' : 's'}'
        '${n == 0 ? ' · none yet' : ''}';
  }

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
    final must = s.mustSeePlaceIds.length;
    final avoid = s.avoidPlaceIds.length;
    if (must == 0 && avoid == 0) {
      return 'Nothing flagged — GoYo picks the spots';
    }
    final parts = <String>[
      if (must > 0) '$must must-see${must == 1 ? '' : 's'}',
      if (avoid > 0) '$avoid to avoid',
    ];
    return parts.join(' · ');
  }

  Widget _buildOverview() {
    final rows = <(IconData, String, String)>[
      (Icons.map_rounded, 'Area to explore', _areaSummary()),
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
                  style: GoYoType.title),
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
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                      border: Border.all(color: GoYo.line),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: GoYo.verdigris.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(GoYoRadius.chip),
                          ),
                          child: Icon(rows[i].$1,
                              size: 18, color: GoYo.accent),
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
                            size: 16, color: GoYo.accent),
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
                          strokeWidth: 2, color: GoYo.abyss))
                  : const Icon(Icons.auto_awesome_rounded, size: 18),
              style: FilledButton.styleFrom(
                backgroundColor: GoYo.verdigris,
                foregroundColor: GoYo.abyss,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(GoYoRadius.control)),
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
            style: GoYoType.title),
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
        duration: GoYoMotion.quick,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? GoYo.ctaFill : GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(color: selected ? GoYo.ctaFill : GoYo.line),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 22, color: selected ? GoYo.onCta : GoYo.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: selected ? GoYo.onCta : GoYo.ink)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: TextStyle(
                            fontSize: 12,
                            color: selected
                                ? GoYo.onCta.withValues(alpha: 0.75)
                                : GoYo.textMuted)),
                  ],
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle_rounded, size: 20, color: GoYo.onCta),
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
        duration: GoYoMotion.quick,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? GoYo.ctaFill : GoYo.bg,
          borderRadius: BorderRadius.circular(GoYoRadius.card),
          border: Border.all(color: selected ? GoYo.ctaFill : GoYo.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon,
                  size: 14, color: selected ? GoYo.onCta : GoYo.textMuted),
              const SizedBox(width: 5),
            ],
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? GoYo.onCta : GoYo.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _fieldLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 6),
        child: Text(text,
            style: GoYoType.strongSmall),
      );

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 13, color: GoYo.textMuted),
        filled: true,
        fillColor: GoYo.card,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          borderSide: BorderSide(color: GoYo.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          borderSide: BorderSide(color: GoYo.line),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );

  // ── Step 0: Area ─────────────────────────────────────────────────────
  //
  // The city/region the rebuilt planner discovers spots inside, via its
  // real OSM boundary — calls GoYo's own backend (never Nominatim
  // directly) through the pinned `http` client, same as every other
  // network call in this file.

  void _onAreaQueryChanged(String value) {
    // A geocode plus a per-candidate polygon fetch runs behind this
    // endpoint, so it's worth waiting for a pause rather than firing one
    // request per keystroke.
    _areaDebounce?.cancel();
    final term = value.trim();
    if (term.length < 2) {
      setState(() {
        _areaResults = const [];
        _areaMessage = term.isEmpty ? null : 'Keep typing…';
      });
      return;
    }
    _areaDebounce = Timer(const Duration(milliseconds: 400), () => _searchAreas(term));
  }

  Future<void> _searchAreas(String term) async {
    setState(() {
      _areaSearching = true;
      _areaMessage = null;
    });
    try {
      final res = await http
          .get(Uri.parse(
              '${ApiConfig.baseUrl}/api/app/areas/search?q=${Uri.encodeComponent(term)}'))
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      // The traveller may have chosen an area while this was in flight. The
      // reply then repopulated the list and their own choice reappeared
      // underneath its confirmation card as something still to pick.
      if (isStaleAreaResponse(term, _areaSearchCtrl.text)) return;
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final list = (data['areas'] as List).cast<Map<String, dynamic>>();
        setState(() {
          _areaResults = list;
          _areaMessage = list.isEmpty ? 'No areas found for "$term".' : null;
        });
      } else {
        setState(() {
          _areaResults = const [];
          _areaMessage = "Couldn't search just now. Please try again.";
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _areaResults = const [];
          _areaMessage = 'No connection. Please try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _areaSearching = false);
    }
  }

  void _selectArea(Map<String, dynamic> area) {
    final name = area['name'] as String?;
    final spotCount = (area['spot_count'] as num?)?.toInt() ?? 0;
    // Nothing typed before this choice should still be on its way.
    _areaDebounce?.cancel();
    setState(() {
      s.areaName = name;
      s.areaOsmType = area['osm_type'] as String?;
      s.areaOsmId = (area['osm_id'] as num?)?.toInt();
      s.areaBbox = (area['bbox'] as List?)
          ?.map((e) => (e as num).toDouble())
          .toList();
      s.areaLat = (area['lat'] as num?)?.toDouble();
      s.areaLon = (area['lon'] as num?)?.toDouble();
      s.areaSpotCount = spotCount;
      _areaSearchCtrl.text = name ?? '';
      _areaResults = const [];
      _areaMessage = null;
    });
    // Production has almost no approved places yet, so an empty area is the
    // common case, not an edge case — warn now rather than let the trip
    // silently come back empty at the end of the wizard.
    if (spotCount == 0) {
      _snack(
          '$name has no approved spots yet — this trip may come back empty.');
    }
  }

  Widget _stepArea() {
    return _stepShell(
      'Where do you want to explore?',
      'Pick a real place — a city or region — and GoYo discovers spots inside its actual boundary.',
      [
        _fieldLabel('Search for an area'),
        TextField(
          controller: _areaSearchCtrl,
          style: TextStyle(fontSize: 13.5, color: GoYo.ink),
          decoration: _dec('e.g. Edinburgh, Glasgow…').copyWith(
            suffixIcon: _areaSearching
                ? Padding(
                    padding: EdgeInsets.all(15),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.accent),
                    ),
                  )
                : null,
          ),
          onChanged: _onAreaQueryChanged,
        ),
        const SizedBox(height: 10),
        if (s.areaName != null && s.areaName!.isNotEmpty) ...[
          _areaSelectedCard(),
          const SizedBox(height: 10),
        ],
        if (_areaMessage != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(_areaMessage!,
                style: TextStyle(fontSize: 12.5, color: GoYo.textMuted)),
          ),
        ..._areaResults.map(_areaResultRow),
      ],
    );
  }

  Widget _areaSelectedCard() {
    // Only a COUNTED zero is empty. An unknown count is not a warning.
    final empty = s.areaSpotCount == 0;
    final counted = s.areaSpotCount != null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: empty
            ? GoYo.brass.withValues(alpha: 0.12)
            : GoYo.verdigris.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(GoYoRadius.chip),
        border:
            empty ? Border.all(color: GoYo.brass.withValues(alpha: 0.4)) : null,
      ),
      child: Row(
        children: [
          Icon(empty ? Icons.warning_amber_rounded : Icons.check_circle_rounded,
              size: 18, color: empty ? GoYo.brass : GoYo.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.areaName!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink)),
                const SizedBox(height: 2),
                if (counted)
                  Text(
                    empty
                        ? 'No approved spots here yet — this trip may come back empty.'
                        : '${s.areaSpotCount} approved spot'
                            '${s.areaSpotCount == 1 ? '' : 's'} inside this area',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: empty ? GoYo.brass : GoYo.accent),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _areaResultRow(Map<String, dynamic> area) {
    final name = area['name'] as String? ?? '';
    final spotCount = (area['spot_count'] as num?)?.toInt() ?? 0;
    final empty = spotCount == 0;
    final selected =
        s.areaName == name && s.areaOsmId == (area['osm_id'] as num?)?.toInt();
    return GestureDetector(
      onTap: () => _selectArea(area),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? GoYo.verdigris.withValues(alpha: 0.1) : GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(
              color: selected ? GoYo.accent : GoYo.line,
              width: selected ? 1.5 : 1),
        ),
        child: Row(
          children: [
            Icon(Icons.location_city_rounded, size: 20, color: GoYo.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink)),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: empty
                    ? GoYo.brass.withValues(alpha: 0.15)
                    : GoYo.verdigris.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (empty) ...[
                    Icon(Icons.warning_amber_rounded,
                        size: 12, color: GoYo.brass),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    empty
                        ? 'No spots yet'
                        : '$spotCount spot${spotCount == 1 ? '' : 's'}',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: empty ? GoYo.brass : GoYo.accent),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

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
                    s.stayIsSet = true;
                    _startSearch.text = r.$3;
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            _mapButton(() async {
              // Open the map where the TRIP is. Before the base is set,
              // stayLat/stayLon are still the Edinburgh placeholder, so a
              // Paris traveller was dropped in Scotland to pick their hotel.
              final r = await _pickOnMap(
                  s.stayIsSet ? s.stayLat : (s.areaLat ?? s.stayLat),
                  s.stayIsSet ? s.stayLon : (s.areaLon ?? s.stayLon),
                  'Set base', Icons.hotel);
              if (r == null || !mounted) return;
              s.stayLat = r.$1;
              s.stayLon = r.$2;
              s.stayIsSet = true;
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
        // What will actually be used, not what happens to be in the field:
        // an unset base plans from the chosen area's centre.
        _locationSummary(
            Icons.hotel_rounded,
            effectiveBaseName(
                stayIsSet: s.stayIsSet,
                stayName: s.stayController.text,
                areaName: s.areaName)),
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
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Day ${i + 1}',
              style: GoYoType.strongSmall.copyWith(color: GoYo.accent)),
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
            size: 15, color: isStart ? GoYo.accent : GoYo.brass),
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
                Icon(Icons.edit_rounded, size: 16, color: GoYo.accent),
          ),
        ),
      ],
    );
  }

  Future<void> _editDayLocation(int i, {required bool isStart}) async {
    final list = isStart ? s.dayStartLocs : s.dayEndLocs;
    final label = 'Day ${i + 1} ${isStart ? 'start' : 'end'}';
    // Three ways to answer one question — a menu, not a sheet. The choice is
    // read after the await, so the card is gone before anything it opens
    // (a search dialog, the map picker) is pushed.
    String? action;
    await ActionPopover.show(
      context: context,
      header: Text(label, style: GoYoType.heading),
      actions: [
        PopoverAction(
          icon: Icons.hotel_rounded,
          label: 'Use base',
          onSelected: () => action = 'base',
        ),
        PopoverAction(
          icon: Icons.search_rounded,
          label: 'Search a place',
          onSelected: () => action = 'search',
        ),
        PopoverAction(
          icon: Icons.pin_drop_rounded,
          label: 'Pick on the map',
          onSelected: () => action = 'map',
        ),
      ],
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
              borderRadius: BorderRadius.circular(GoYoRadius.card)),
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
                  backgroundColor: GoYo.verdigris, foregroundColor: GoYo.abyss),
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
            color: GoYo.ctaFill,
            borderRadius: BorderRadius.circular(GoYoRadius.control),
          ),
          child: Icon(Icons.pin_drop_rounded, size: 20, color: GoYo.onCta),
        ),
      );

  Widget _locationSummary(IconData icon, String name) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: GoYo.verdigris.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: GoYo.accent),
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
                data: goYoPickerTheme(context),
                child: child ?? const SizedBox.shrink(),
              ),
            );
            if (picked != null && mounted) {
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
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.line),
            ),
            child: Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: 20, color: GoYo.accent),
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
                fontSize: 12, fontWeight: FontWeight.w700, color: GoYo.accent),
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
                          color: GoYo.accent)),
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
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                border: Border.all(color: GoYo.line),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 52,
                    child: Text('Day ${i + 1}',
                        style: GoYoType.strongSmall.copyWith(color: GoYo.accent)),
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

  // Both of these now live in widgets/time_window.dart, so Quick Build asks
  // the same question with the same control and the two cannot drift.
  String _timeLabel(TimeOfDay t) => timeLabel(t);

  Widget _dayTimeChip(int i, {required bool isStart}) {
    final t = isStart ? s.dayStartTimes[i] : s.dayEndTimes[i];
    return GestureDetector(
      onTap: () async {
        final picked = await pickGoYoTime(context, t);
        if (picked != null && mounted) {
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
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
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
  //
  // The rebuilt planner discovers and scores places inside the chosen area
  // on its own, so this step is no longer "pick every spot for the trip".
  // It only lets the traveller flag the rare exceptions — somewhere they
  // must not miss, or somewhere to steer clear of. Leaving everything
  // untouched is the common, fully-supported case.

  /// Approved places inside the chosen area's bounding box — what this step
  /// suggests, and (since the legacy scheduler still needs an explicit
  /// list) the pool [_generate] fills the trip from by default.
  /// This step's two lists, split so nothing is offered twice.
  AreaSpots get _spots => splitAreaSpots(
        savedPlaces: widget.savedPlaces,
        areaPlaces: _allPlaces.isNotEmpty ? _allPlaces : widget.savedPlaces,
        bbox: s.areaBbox,
      );

  /// Opens the must-see / avoid options for one suggested place — the
  /// single control each row offers, in the manner of an iOS context menu
  /// rather than a bottom sheet. A place can only hold one flag at a time,
  /// so choosing either one clears the other.
  void _showSpotOptions(PlaceModel p, Offset anchor) {
    final mustSee = s.mustSeePlaceIds.contains(p.id);
    final avoided = s.avoidPlaceIds.contains(p.id);
    ActionPopover.show(
      context: context,
      anchorPoint: anchor,
      actions: [
        PopoverAction(
          icon: mustSee ? Icons.star_rounded : Icons.star_border_rounded,
          label: mustSee ? 'Remove must-see' : 'Mark must-see',
          onSelected: () => setState(() {
            if (mustSee) {
              s.mustSeePlaceIds.remove(p.id);
            } else {
              s.mustSeePlaceIds.add(p.id);
              s.avoidPlaceIds.remove(p.id);
            }
          }),
        ),
        PopoverAction(
          icon: avoided ? Icons.block_rounded : Icons.not_interested_rounded,
          label: avoided ? 'Remove avoid' : 'Mark avoid',
          onSelected: () => setState(() {
            if (avoided) {
              s.avoidPlaceIds.remove(p.id);
            } else {
              s.avoidPlaceIds.add(p.id);
              s.mustSeePlaceIds.remove(p.id);
            }
          }),
        ),
      ],
    );
  }

  Widget _spotSuggestionRow(PlaceModel p, {bool saved = false}) {
    final mustSee = s.mustSeePlaceIds.contains(p.id);
    final avoided = s.avoidPlaceIds.contains(p.id);
    final accent = mustSee ? GoYo.brass : (avoided ? GoYo.danger : GoYo.line);
    return GestureDetector(
      onTapUp: (details) => _showSpotOptions(p, details.globalPosition),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: mustSee
              ? GoYo.brass.withValues(alpha: 0.1)
              : (avoided ? GoYo.danger.withValues(alpha: 0.08) : GoYo.card),
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border:
              Border.all(color: accent, width: mustSee || avoided ? 1.5 : 1),
        ),
        child: Row(
          children: [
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
                          color: avoided ? GoYo.textMuted : GoYo.ink)),
                  const SizedBox(height: 2),
                  Text(
                    mustSee
                        ? 'Must-see'
                        : (avoided
                            ? 'Won\'t be included'
                            : (saved
                                ? 'Saved by you'
                                : (p.rating > 0
                                    ? 'Rated ${p.rating.toStringAsFixed(1)} · ${p.numRatings} review${p.numRatings == 1 ? '' : 's'}'
                                    : 'Suggested in this area'))),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: mustSee
                            ? GoYo.brass
                            : (avoided ? GoYo.danger : GoYo.textMuted)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              mustSee
                  ? Icons.star_rounded
                  : (avoided
                      ? Icons.block_rounded
                      : Icons.more_horiz_rounded),
              size: 20,
              color:
                  mustSee ? GoYo.brass : (avoided ? GoYo.danger : GoYo.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepSpots() {
    final spots = _spots;
    final saved = spots.saved;
    final suggestions = spots.rest;
    final allMustSee = saved.isNotEmpty &&
        saved.every((p) => s.mustSeePlaceIds.contains(p.id));
    return _stepShell(
      'Must-see or must-skip?',
      saved.isEmpty
          ? 'GoYo already plans your days from the approved spots inside '
              "${shortPlaceLabel(s.areaName ?? 'your area')} — you don't have to pick "
              "anything here. Flag a place only if there's one you can't miss, "
              'or one to leave out.'
          : 'You have ${saved.length} saved spot${saved.length == 1 ? '' : 's'} in '
              '${shortPlaceLabel(s.areaName ?? 'this area')}. Mark the ones the trip '
              'has to include — anything you leave alone can still be chosen, it '
              "just isn't guaranteed.",
      [
        if (saved.isEmpty && suggestions.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: GoYo.line),
            ),
            child: Column(
              children: [
                Icon(Icons.explore_off_rounded,
                    size: 34, color: GoYo.textMuted),
                const SizedBox(height: 8),
                Text('No approved spots here yet',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink)),
                const SizedBox(height: 4),
                Text(
                  "That's fine — GoYo still plans the trip around the area itself.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: GoYo.textMuted),
                ),
              ],
            ),
          ),
        if (saved.isNotEmpty) ...[
          Row(
            children: [
              Expanded(child: _fieldLabel('Your saved spots')),
              // One tap for the common case. Reversible, and labelled with
              // what it will do rather than with what is currently true.
              TextButton(
                onPressed: () => setState(() {
                  if (allMustSee) {
                    s.mustSeePlaceIds
                        .removeAll(saved.map((p) => p.id).toSet());
                  } else {
                    for (final p in saved) {
                      s.mustSeePlaceIds.add(p.id);
                      s.avoidPlaceIds.remove(p.id);
                    }
                  }
                }),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  allMustSee ? 'Clear all' : 'Make all must-see',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.accent),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...saved.map((p) => _spotSuggestionRow(p, saved: true)),
        ],
        if (suggestions.isNotEmpty) ...[
          if (saved.isNotEmpty) const SizedBox(height: 10),
          _fieldLabel(saved.isEmpty
              ? 'Spots in this area'
              : 'More in this area'),
          const SizedBox(height: 6),
          ...suggestions.map(_spotSuggestionRow),
        ],
      ],
    );
  }
}

// ── The spot step's two lists ───────────────────────────────────────────
//
// Top-level and side-effect-free for the same reason the payload mapping
// below is: lists in, lists out, no `this` and no BuildContext, so the rule
// about what appears where is unit-testable without building a wizard.
// See test/itinerary_plan_payload_test.dart.

/// What the spot step offers, in two parts.
typedef AreaSpots = ({List<PlaceModel> saved, List<PlaceModel> rest});

/// Split the places inside [bbox] into the traveller's own saved spots and
/// everything else.
///
/// Saved spots used to be mixed into one rating-sorted list with every other
/// approved place, so in an area holding two hundred of them a saved one sat
/// somewhere down the list with nothing marking it — even though it is the
/// reason the traveller opened the planner.
///
/// Two rules this holds to:
///  * **Saved order is the traveller's own**, not by rating. It is their
///    shelf; re-sorting it by a number they did not choose makes it harder to
///    find what they put there.
///  * **No place appears in both lists.** A place listed twice reads as a bug
///    whichever copy you tap, and flagging one copy would leave the other
///    looking unflagged.
AreaSpots splitAreaSpots({
  required List<PlaceModel> savedPlaces,
  required List<PlaceModel> areaPlaces,
  required List<double>? bbox,
}) {
  if (bbox == null || bbox.length < 4) {
    return (saved: const [], rest: const []);
  }
  bool inside(PlaceModel p) =>
      p.latitude >= bbox[0] &&
      p.latitude <= bbox[1] &&
      p.longitude >= bbox[2] &&
      p.longitude <= bbox[3];

  final saved = savedPlaces.where(inside).toList();
  final savedIds = savedPlaces.map((p) => p.id).toSet();
  final rest = areaPlaces
      .where((p) => inside(p) && !savedIds.contains(p.id))
      .toList()
    ..sort((a, b) {
      final r = b.rating.compareTo(a.rating);
      return r != 0 ? r : b.numRatings.compareTo(a.numRatings);
    });
  return (saved: saved, rest: rest);
}

// ── v2 planner payload mapping (Task D7) ────────────────────────────────
//
// Split out as top-level, side-effect-free functions (state in, JSON-ready
// map out — no `this`, no BuildContext, no network) so the mapping itself
// is unit-testable without a widget tree. See test/itinerary_plan_payload_test.dart.

/// Chip labels from [_ItineraryWizardPageState._needOptions] that describe a
/// mobility need, vs. a dietary one — build_requirements (backend) wants
/// these as two separate lists. Kept in sync by hand with `_needOptions`;
/// a chip added there needs a home in one of these two sets too.
const _mobilityNeedOptions = {
  'Traveling with kids',
  'Wheelchair accessible',
  'No long walks',
};
const _dietaryNeedOptions = {'Vegetarian', 'Vegan', 'Halal'};

String _fmtIsoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _fmtHHMM(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Maps the wizard's collected state onto the v2 planner's request shape —
/// see `backend/itinerary/requirements.py`'s `build_requirements` for the
/// field-by-field contract this mirrors, and `itinerary/types.py`'s
/// `TripRequirements` for what each field feeds downstream.
Map<String, dynamic> buildItineraryPlanPayload({
  required String areaName,
  required String areaOsmType,
  required int areaOsmId,
  required List<double> areaBbox,
  required DateTime startDate,
  required DateTime endDate,
  required List<TimeOfDay> dayStartTimes,
  required List<TimeOfDay> dayEndTimes,
  required List<Map<String, dynamic>?> dayStartLocs,
  required List<Map<String, dynamic>?> dayEndLocs,
  required Map<String, dynamic> startLocation,
  required Map<String, dynamic> endLocation,
  required String pace,
  required String travelMode,
  required String budgetLevel,
  required Set<String> interests,
  required Set<String> environments,
  required Map<String, List<String>> environmentInterests,
  required String party,
  required Set<String> travelNeeds,
  required Set<int> mustSeeIds,
  required Set<int> selectedIds,
  required Set<int> avoidIds,
  required bool includeMeals,
  required bool structured,
  required int extraBufferMinutes,
}) {
  // Environments widen the engine's interest bias — same merge the legacy
  // engine's payload used.
  final mergedInterests = <String>{...interests};
  for (final env in environments) {
    mergedInterests.addAll(environmentInterests[env] ?? const []);
  }

  final n = math.min(dayStartTimes.length, dayEndTimes.length);
  final dayWindows = [
    for (int i = 0; i < n; i++) [_fmtHHMM(dayStartTimes[i]), _fmtHHMM(dayEndTimes[i])],
  ];

  // Parallel to day_windows, one entry per day: null when the traveller
  // left both start and end on the base (plan.py falls back to the
  // whole-trip start_location/end_location convention for that day), else
  // an object carrying whichever side(s) they overrode in step "Where" --
  // see backend/itinerary/requirements.py's _build_day_locations.
  final dayLocations = [
    for (int i = 0; i < n; i++)
      () {
        final start = i < dayStartLocs.length ? dayStartLocs[i] : null;
        final end = i < dayEndLocs.length ? dayEndLocs[i] : null;
        if (start == null && end == null) return null;
        return {
          'start': ?start,
          'end': ?end,
        };
      }(),
  ];

  // "Plan a trip with these spots" (Saved page) pre-selects places into
  // selectedIds without marking them must-see. The v2 planner has no
  // middle ground between "pinned" and "just another candidate" the way
  // v1's flat place_ids list did (every id in it was a real candidate,
  // must-see or not) — so a carried-over selection is folded into
  // must_see_ids too, otherwise that shortcut's promise ("these exact
  // spots make the trip") would silently stop being kept once this wizard
  // drives the new engine.
  final mustSeeIdList = ({...mustSeeIds, ...selectedIds}..removeAll(avoidIds)).toList();

  return {
    'area': {
      'name': areaName,
      'osm_type': areaOsmType,
      'osm_id': areaOsmId,
      'bbox': areaBbox,
    },
    'start_date': _fmtIsoDate(startDate),
    'end_date': _fmtIsoDate(endDate),
    'day_windows': dayWindows,
    'day_locations': dayLocations,
    'start_location': startLocation,
    'end_location': endLocation,
    'pace': pace,
    'travel_mode': travelMode,
    'budget_level': budgetLevel,
    'interests': mergedInterests.toList(),
    // party is a shallow passthrough dict on the backend (no fixed shape
    // yet) — {'type': ...} carries the wizard's solo/couple/family/group
    // answer without inventing head-count fields the wizard never asks for.
    'party': {'type': party},
    'mobility_needs': travelNeeds.where(_mobilityNeedOptions.contains).toList(),
    'dietary_needs': travelNeeds.where(_dietaryNeedOptions.contains).toList(),
    'must_see_ids': mustSeeIdList,
    'avoid_ids': avoidIds.toList(),
    'include_meals': includeMeals,
    // Rigid plans use the whole day; flexible ones keep 30% open for
    // spontaneous discovery — same split the legacy engine's payload used.
    'free_time_ratio': structured ? 0.0 : 0.3,
    'extra_buffer_minutes': extraBufferMinutes,
  };
}
