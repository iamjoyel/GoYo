import 'dart:convert';
import 'package:flutter/material.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'models/place_model.dart';
import 'models/itinerary_state.dart';
import 'services/travel_prefs.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/proximity_alert_service.dart';
import 'services/guest_store.dart';
import 'services/local_itinerary_store.dart';
import 'itinerary_wizard.dart';
import 'itinerary_map_page.dart';
import 'explore_page.dart' show matchesTokenPrefixSearch;
import 'widgets/action_popover.dart';
import 'widgets/time_window.dart';
import 'widgets/trip_notes_popover.dart';
import 'widgets/place_sheet.dart';
import 'package:url_launcher/url_launcher.dart';

/// How the page is presented:
/// - [itinerary]: the trip planner, shown in the bottom-nav Itinerary tab.
/// - [savedSpots]: the saved-places grid, pushed from the Profile page.
enum SavedPageMode { itinerary, savedSpots }

class SavedPage extends StatefulWidget {
  final SavedPageMode mode;
  final VoidCallback? onBrowseMap;
  final VoidCallback? onPlanTrip;
  final VoidCallback? onBack;

  const SavedPage({
    super.key,
    this.mode = SavedPageMode.itinerary,
    this.onBrowseMap,
    this.onPlanTrip,
    this.onBack,
  });

  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  /// Anchors the clear-all confirmation to the button that raises it.
  final GlobalKey _clearAllKey = GlobalKey();

  List<PlaceModel> _savedPlaces = [];
  // Every approved place by id, not just the saved ones. The itinerary's
  // legs carry no image, description or categories (the v2 planner does not
  // send them), so a spot card has to look the place up -- and the full list
  // is already fetched below and was being thrown away. Same pattern as
  // itinerary_map_page.dart's _placesById.
  final Map<int, PlaceModel> _placesById = {};

  /// Standing travel preferences, or empty until they load. See
  /// [_seedFromTravelPreferences].
  TravelPrefs _travelPrefs = const TravelPrefs();
  bool _isLoading = true;
  // The user's star ratings, shown/edited by the shared spot sheet.
  final Map<int, double> _userRatings = {};
  List<CategoryModel> _allCategories = [];
  String? _userEmail;
  // Device-local save id for the plan on screen (null = not saved locally).
  int? _localSaveId;

  // Saved-spots search (token prefix, same matcher as the Explore page).
  final TextEditingController _savedSearchController = TextEditingController();
  String _savedSearchQuery = '';

  DateTime? get _startDate => ItineraryGlobalState.instance.startDate;
  set _startDate(DateTime? val) => ItineraryGlobalState.instance.startDate = val;

  DateTime? get _endDate => ItineraryGlobalState.instance.endDate;
  set _endDate(DateTime? val) => ItineraryGlobalState.instance.endDate = val;

  TimeOfDay get _startTime => ItineraryGlobalState.instance.startTime;

  TimeOfDay get _endTime => ItineraryGlobalState.instance.endTime;

  TextEditingController get _stayController => ItineraryGlobalState.instance.stayController;

  double get _stayLat => ItineraryGlobalState.instance.stayLat;
  double get _stayLon => ItineraryGlobalState.instance.stayLon;
  TextEditingController get _endController => ItineraryGlobalState.instance.endController;

  double? get _endLat => ItineraryGlobalState.instance.endLat;
  double? get _endLon => ItineraryGlobalState.instance.endLon;
  String get _budgetLevel => ItineraryGlobalState.instance.budgetLevel;

  Set<String> get _interests => ItineraryGlobalState.instance.interests;

  bool get _includeMeals => ItineraryGlobalState.instance.includeMeals;

  Set<int> get _completedDays => ItineraryGlobalState.instance.completedDays;

  int? get _activeHistoryId => ItineraryGlobalState.instance.activeHistoryId;
  set _activeHistoryId(int? val) =>
      ItineraryGlobalState.instance.activeHistoryId = val;

  TextEditingController get _quickLocationController =>
      ItineraryGlobalState.instance.quickLocationController;

  String get _pace => ItineraryGlobalState.instance.pace;

  String get _travelMode => ItineraryGlobalState.instance.travelMode;

  Set<int> get _selectedItineraryPlaceIds => ItineraryGlobalState.instance.selectedItineraryPlaceIds;

  Set<int> get _mustSeePlaceIds => ItineraryGlobalState.instance.mustSeePlaceIds;

  bool get _isBuildingItinerary => ItineraryGlobalState.instance.isBuildingItinerary;
  set _isBuildingItinerary(bool val) => ItineraryGlobalState.instance.isBuildingItinerary = val;

  ItineraryPlan? get _builtPlan => ItineraryGlobalState.instance.builtPlan;
  set _builtPlan(ItineraryPlan? val) => ItineraryGlobalState.instance.builtPlan = val;

  Map<String, dynamic>? get _lastPayload => ItineraryGlobalState.instance.lastPayload;
  set _lastPayload(Map<String, dynamic>? val) => ItineraryGlobalState.instance.lastPayload = val;

  int get _selectedDayIndex => ItineraryGlobalState.instance.selectedDayIndex;
  set _selectedDayIndex(int val) => ItineraryGlobalState.instance.selectedDayIndex = val;

  bool get _hasUnsavedReorder => ItineraryGlobalState.instance.hasUnsavedReorder;
  set _hasUnsavedReorder(bool val) => ItineraryGlobalState.instance.hasUnsavedReorder = val;

  String _formatDateRange(DateTime? start, DateTime? end) {
    if (start == null || end == null) return 'Select Date';
    final months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final startMonth = months[start.month - 1];
    final endMonth = months[end.month - 1];
    
    if (start.year == end.year) {
      if (start.month == end.month) {
        return '$startMonth ${start.day} - ${end.day}, ${start.year}';
      } else {
        return '$startMonth ${start.day} - $endMonth ${end.day}, ${start.year}';
      }
    } else {
      return '$startMonth ${start.day}, ${start.year} - $endMonth ${end.day}, ${end.year}';
    }
  }

  Future<void> _selectDateRange(BuildContext context) async {
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      initialDateRange: _startDate != null && _endDate != null
          ? DateTimeRange(start: _startDate!, end: _endDate!)
          : null,
      firstDate: DateTime.now(),
      lastDate: DateTime(2100),
      builder: (context, child) {
        return Theme(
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
        );
      },
    );
    if (picked != null) {
      setState(() {
        _startDate = picked.start;
        _endDate = picked.end;
      });
      if (_builtPlan != null) _rebuildTripItinerary();
    }
  }

  /// Looks across every approved place, not just the saved ones -- an
  /// itinerary spot the traveller never bookmarked still needs its photo and
  /// description when they tap it.
  PlaceModel? _findPlace(int? placeId) {
    if (placeId == null) return null;
    return _placesById[placeId];
  }

  Future<void> _launchNavigation(double lat, double lon) async {
    final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lon');
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  /// THE one spot popup: the shared Explore sheet (image, rating, save,
  /// photos, server-verified slide-to-complete, navigate). When opened from
  /// a timeline spot, [day]+[leg] link a successful completion back to the
  /// itinerary strike.
  void _openSpotSheet(PlaceModel place, {ItineraryDay? day, ItineraryLeg? leg}) {
    showPlaceSheet(
      context,
      place,
      PlaceSheetDeps.standalone(
        context: context,
        userEmail: _userEmail ?? '',
        savedPlaceIds: _savedPlaces.map((p) => p.id).toSet(),
        userRatings: _userRatings,
        onChanged: () {
          if (day != null &&
              leg != null &&
              leg.placeId != null &&
              ProgressSync.instance.completedPlaceIds.contains(leg.placeId)) {
            _markSpotDone(day, leg);
          }
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// Quick-build spots may not be in the saved list; the leg carries enough
  /// data for the sheet, and the real place id keeps rating/photos/claims
  /// wired to the right endpoints.
  PlaceModel? _placeFromLeg(ItineraryLeg leg) {
    if (leg.placeId == null || leg.latitude == null || leg.longitude == null) {
      return null;
    }
    return PlaceModel(
      id: leg.placeId!,
      latitude: leg.latitude!,
      longitude: leg.longitude!,
      placeName: leg.name ?? 'Spot',
      imageUrl: leg.imageUrl,
      categories: leg.categories,
    );
  }

  String _formatDuration(int? minutes) {
    // An unknown duration is unknown -- printing a plausible "1 hr 00 mins"
    // put a number on every card that no one had calculated.
    if (minutes == null) return '—';
    final hrs = minutes ~/ 60;
    final mins = minutes % 60;
    if (hrs == 0) return '$mins mins';
    final hrStr = hrs == 1 ? 'hr' : 'hrs';
    // "4 hrs", not "4 hrs 00 mins" -- the empty half was long enough to be
    // ellipsised away on a spot card, leaving "4 hrs 00 m...".
    if (mins == 0) return '$hrs $hrStr';
    return '$hrs $hrStr $mins mins';
  }

  IconData getTravelIcon(String? mode) {
    switch (mode?.toLowerCase()) {
      case 'walking':
      case 'walk':
        return Icons.directions_walk;
      case 'cycling':
      case 'bike':
        return Icons.directions_bike;
      case 'bus':
        return Icons.directions_bus;
      case 'train':
        return Icons.directions_railway;
      case 'driving':
      case 'drive':
      default:
        return Icons.directions_car;
    }
  }

  String formatTravelMode(String? mode) {
    switch (mode?.toLowerCase()) {
      case 'walking':
      case 'walk':
        return 'walk';
      case 'cycling':
      case 'bike':
        return 'cycle';
      case 'bus':
        return 'bus';
      case 'train':
        return 'train';
      case 'driving':
      case 'drive':
      default:
        return 'Drive';
    }
  }

  String _formatTime(TimeOfDay time) {
    final h = time.hour.toString().padLeft(2, '0');
    final m = time.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _fmtIsoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ── Quick build ────────────────────────────────────────────────────────

  /// One-tap planner, now on the v2 engine: resolve the typed location the
  /// same way the wizard's own area step does (`GET /api/app/areas/search`,
  /// best-ranked candidate — quick build has no picker to ask the traveller
  /// to choose among several), then POST a v2 payload to
  /// `/api/app/itinerary/plan`. See the report this task produced for what
  /// happened to `saved_place_ids` and `trip_type`, the two old inputs
  /// v2 has no direct field for.
  Future<void> _quickBuildItinerary() async {
    final location = _quickLocationController.text.trim();
    if (location.isEmpty || _startDate == null || _endDate == null) return;
    setState(() => _isBuildingItinerary = true);

    try {
      final areaRes = await http
          .get(Uri.parse(
              '${ApiConfig.baseUrl}/api/app/areas/search?q=${Uri.encodeComponent(location)}'))
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (areaRes.statusCode != 200) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text("Couldn't search just now. Please try again.")));
        return;
      }
      final areaData = jsonDecode(areaRes.body) as Map<String, dynamic>;
      final areas =
          ((areaData['areas'] as List?) ?? const []).cast<Map<String, dynamic>>();
      if (areas.isEmpty) {
        // The previous one-tap flow 404'd with this same message on an
        // unresolvable location -- surfaced here instead of failing
        // silently now that this screen does the resolving itself.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not find "$location". Try a different search.')));
        return;
      }
      final area = areas.first;
      final areaName = area['name'] as String? ?? location;
      final spotCount = (area['spot_count'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      if (spotCount == 0) {
        // Production has almost no approved places yet, so an empty area
        // is the common case, not an edge case -- the same warning the
        // wizard's own area step gives, so this doesn't read as a broken
        // app when the trip comes back with nothing in it. The build still
        // goes ahead: v2 always returns a valid (if empty) plan.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                '$areaName has no approved spots yet — this trip may come back empty.')));
      }

      var numDays = _endDate!.difference(_startDate!).inDays + 1;
      if (numDays < 1) numDays = 1;
      final window = [_formatTime(_startTime), _formatTime(_endTime)];

      // The closest v2 equivalent of this one-tap flow's old "auto-pick my
      // saved spots first, then top up with the best-rated unsaved ones" --
      // must_see_ids asks v2 to prioritise and protect these from being
      // dropped, while its own discovery/scoring still fills the rest of
      // the trip exactly as before. _savedPlaces already covers both a
      // signed-in account's server-side list and a guest's device-local one
      // (see _fetchSavedPlaces), so no separate guest/account branch is
      // needed here the way the old payload's saved_place_ids/email pair
      // needed one.
      final savedIds = _savedPlaces.map((p) => p.id).toList();

      final payload = {
        'area': {
          'name': areaName,
          'osm_type': area['osm_type'],
          'osm_id': area['osm_id'],
          'bbox': area['bbox'],
        },
        'start_date': _fmtIsoDate(_startDate!),
        'end_date': _fmtIsoDate(_endDate!),
        'day_windows': [for (int i = 0; i < numDays; i++) window],
        'pace': _pace,
        'travel_mode': _travelMode,
        'budget_level': _budgetLevel,
        'interests': _interests.toList(),
        // Quick build asks nothing, so the standing preferences are the only
        // thing steering meal stops -- the wizard collects these per trip.
        'dietary_needs': _travelPrefs.dietary.toList(),
        'must_see_ids': savedIds,
        'include_meals': _includeMeals,
        // One tap, nothing stated: rank on how established and distinctive
        // a place is rather than on its star average, which is all the
        // guided weights have to bite on when interests are empty.
        'mode': 'quick',
      };

      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/itinerary/plan'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      if (!mounted) return;
      if (res.statusCode == 200) {
        final plan = ItineraryPlan.fromJson(jsonDecode(res.body));
        final scheduledIds = <int>{
          for (final day in plan.days)
            for (final leg in day.legs)
              if (leg.type == 'spot' && leg.placeId != null) leg.placeId!,
        };
        final savedScheduled = scheduledIds.where(savedIds.contains).toSet();

        setState(() {
          _builtPlan = plan;
          _lastPayload = payload;
          _selectedDayIndex = 0;
          _hasUnsavedReorder = false;
          _completedDays.clear();
          _activeHistoryId = null;
          // Reflect the auto-picked spots in the manual selector too, so
          // Regenerate and reordering keep working on the same trip.
          _selectedItineraryPlaceIds
            ..clear()
            ..addAll(scheduledIds);
          _mustSeePlaceIds
            ..clear()
            ..addAll(savedScheduled);
          _localSaveId = null;
        });
        ProximityAlertService.instance.syncWithPlan();
        _autoSaveToHistory(quickDestination: areaName);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Trip to $areaName: ${savedScheduled.length} saved + ${scheduledIds.length - savedScheduled.length} suggested spots'),
        ));
      } else {
        // A 400 here is itinerary/requirements.py's RequirementsError --
        // its message is already written to be shown to a human.
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_errorDetail(res))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Network error: $e')));
      }
    } finally {
      if (mounted) setState(() => _isBuildingItinerary = false);
    }
  }

  // ── Day completion ─────────────────────────────────────────────────────

  void _toggleDayComplete(int dayIndex) {
    setState(() {
      if (!_completedDays.add(dayIndex)) {
        _completedDays.remove(dayIndex);
      }
    });
    _syncCompletedDays();
  }

  Future<void> _syncCompletedDays() async {
    // Keep the locally saved copy's ticks in step too.
    if (_localSaveId != null) {
      await LocalItineraryStore.updateCompletedDays(
          _localSaveId!, _completedDays.toList());
    }
    final id = _activeHistoryId;
    if (id == null) return;
    if (id < 0) {
      // Negative ids are device-local guest records.
      await GuestStore.updateCompletedDays(id, _completedDays.toList());
      return;
    }
    try {
      await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/app/itineraries/$id/completed-days'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'completed_days': _completedDays.toList()}),
      );
      await ApiCache.instance.invalidate('/itineraries');
    } catch (e) {
      debugPrint('Error syncing completed days: $e');
    }
  }

  // ── Spot completion (shared with the full view) ────────────────────────

  Set<String> get _completedSpots =>
      ItineraryGlobalState.instance.completedSpots;

  String _spotKey(int dayIndex, ItineraryLeg leg) =>
      '$dayIndex:${leg.placeId ?? leg.name}';

  /// Only spots the user personally marked visited count as done —
  /// completing a whole day does NOT strike its spots.
  bool _isSpotDone(int dayIndex, ItineraryLeg leg) =>
      _completedSpots.contains(_spotKey(dayIndex, leg));

  List<ItineraryLeg> _daySpotLegs(ItineraryDay day) =>
      day.legs.where((l) => l.type == 'spot').toList();

  void _markSpotDone(ItineraryDay day, ItineraryLeg leg) {
    _completedSpots.add(_spotKey(day.dayIndex, leg));
    ItineraryGlobalState.instance.persistCompletedSpots();
    // Last spot marked — the whole day is done.
    final allDone = _daySpotLegs(day)
        .every((l) => _completedSpots.contains(_spotKey(day.dayIndex, l)));
    if (allDone && !_completedDays.contains(day.dayIndex)) {
      _toggleDayComplete(day.dayIndex);
    }
    if (mounted) setState(() {});
  }

  // ── Itinerary history (max 10) ─────────────────────────────────────────

  String _autoHistoryName({String? quickDestination}) {
    final dates = _startDate != null && _endDate != null
        ? _formatDateRange(_startDate, _endDate)
        : '';
    return [
      tripHistoryLabel(
        quickDestination: quickDestination,
        stayName: _stayController.text,
        areaName: ItineraryGlobalState.instance.areaName,
      ),
      if (dates.isNotEmpty) dates,
    ].join(' · ');
  }

  /// Every successful build (quick or normal) lands in History
  /// automatically; the log rolls at 10, dropping the oldest.
  Future<void> _autoSaveToHistory({String? quickDestination}) async {
    if (_builtPlan == null) return;
    final name = _autoHistoryName(quickDestination: quickDestination);

    if (_userEmail == null) {
      final rec = await GuestStore.addHistory(
        name: name,
        payload: _lastPayload ?? {},
        plan: _builtPlan!.toJson(),
        evictOldest: true,
      );
      if (mounted && rec != null) {
        setState(() => _activeHistoryId = rec['id'] as int);
      }
      return;
    }
    try {
      final res = await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/app/users/$_userEmail/itineraries?evict_oldest=true'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': name,
          'payload': _lastPayload ?? {},
          'plan': _builtPlan!.toJson(),
        }),
      );
      if (mounted && res.statusCode == 200) {
        setState(() => _activeHistoryId = jsonDecode(res.body)['id']);
        await ApiCache.instance.invalidate('/itineraries');
      }
    } catch (e) {
      debugPrint('Auto history save failed: $e');
    }
  }

  /// The Save button: keeps the itinerary on this device so it opens
  /// without internet — separate from the rolling History log.
  Future<void> _saveCurrentLocally() async {
    if (_builtPlan == null) return;

    final nameController =
        TextEditingController(text: _autoHistoryName());
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GoYo.card,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(GoYoRadius.card)),
        title: Text('Save itinerary',
            style: TextStyle(
                fontSize: 17, fontWeight: FontWeight.w800, color: GoYo.ink)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              style: TextStyle(fontSize: 14, color: GoYo.ink),
              decoration: InputDecoration(
                hintText: 'Itinerary name',
                hintStyle: TextStyle(color: GoYo.textMuted),
                filled: true,
                fillColor: GoYo.bg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(GoYoRadius.chip),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Saved on this device — opens without internet.',
              style: TextStyle(fontSize: 11.5, color: GoYo.textMuted),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: GoYo.textMuted)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, nameController.text.trim()),
            style: FilledButton.styleFrom(
                backgroundColor: GoYo.teal, foregroundColor: GoYo.navy),
            child: const Text('Save',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;

    final rec = await LocalItineraryStore.save(
      name: name,
      payload: _lastPayload ?? {},
      plan: _builtPlan!.toJson(),
      completedDays: _completedDays.toList(),
    );
    if (!mounted) return;
    setState(() => _localSaveId = rec['id'] as int);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Saved on this device — available offline.')));
  }

  /// Guided questionnaire flow ("Generate itinerary"). With [edit] it opens
  /// on the point-by-point answers overview instead of page one.
  Future<void> _openWizard({bool edit = false}) async {
    final built = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ItineraryWizardPage(
          savedPlaces: _savedPlaces,
          categories: _allCategories,
          editMode: edit && _builtPlan != null,
        ),
      ),
    );
    if (built == true && mounted) {
      setState(() => _localSaveId = null);
      ProximityAlertService.instance.syncWithPlan();
      await _autoSaveToHistory();
    }
  }

  /// Quick build in a bottom sheet — same one-tap flow as before.
  void _showQuickBuildSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                24, 18, 24, 24 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.bolt_rounded,
                        size: 20, color: GoYo.amber),
                    const SizedBox(width: 8),
                    Text('Quick build',
                        style: GoYoType.heading),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Nearest saved spots are picked automatically, topped up with the best-rated places nearby.',
                  style: TextStyle(
                      fontSize: 12, color: GoYo.textMuted, height: 1.35),
                ),
                const SizedBox(height: 14),
                Container(
                  decoration: BoxDecoration(
                    color: GoYo.bg,
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.travel_explore_rounded,
                          size: 18, color: GoYo.tealDark),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _quickLocationController,
                          onChanged: (_) => setSheet(() {}),
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: GoYo.ink),
                          decoration: InputDecoration(
                            hintText: 'Where to? e.g. Edinburgh',
                            hintStyle: TextStyle(
                                fontSize: 13,
                                color: GoYo.textMuted,
                                fontWeight: FontWeight.w400),
                            border: InputBorder.none,
                            isCollapsed: true,
                            contentPadding:
                                EdgeInsets.symmetric(vertical: 13),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () async {
                    await _selectDateRange(context);
                    setSheet(() {});
                  },
                  child: Container(
                    padding: const EdgeInsets.all(13),
                    decoration: BoxDecoration(
                      color: GoYo.teal.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.calendar_month_rounded,
                            size: 16, color: GoYo.tealDark),
                        const SizedBox(width: 8),
                        Text(
                          _startDate != null && _endDate != null
                              ? _formatDateRange(_startDate, _endDate)
                              : 'Select dates',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: GoYo.ink),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // The hours to be out. Quick Build could say WHERE and WHEN
                // but not what time of day, so a one-tap traveller was always
                // given 09:00-18:00 -- a setting only the guided wizard could
                // reach. Two tap targets, one per end, so changing the finish
                // never disturbs the start.
                Row(
                  children: [
                    Expanded(
                      child: _quickTimeField(
                        label: 'From',
                        time: _startTime,
                        onPicked: (picked) {
                          final next = windowWithStart(
                              TimeWindow(_startTime, _endTime), picked);
                          ItineraryGlobalState.instance.startTime = next.start;
                          ItineraryGlobalState.instance.endTime = next.end;
                        },
                        setSheet: setSheet,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _quickTimeField(
                        label: 'To',
                        time: _endTime,
                        onPicked: (picked) {
                          final next = windowWithEnd(
                              TimeWindow(_startTime, _endTime), picked);
                          ItineraryGlobalState.instance.startTime = next.start;
                          ItineraryGlobalState.instance.endTime = next.end;
                        },
                        setSheet: setSheet,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _quickLocationController.text
                                .trim()
                                .isNotEmpty &&
                            _startDate != null &&
                            _endDate != null
                        ? () {
                            Navigator.pop(ctx);
                            _quickBuildItinerary();
                          }
                        : null,
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    style: FilledButton.styleFrom(
                      backgroundColor: GoYo.navy,
                      foregroundColor: GoYo.teal,
                      disabledBackgroundColor: GoYo.line,
                      disabledForegroundColor: GoYo.textMuted,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(GoYoRadius.control)),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    label: const Text('Build my trip in one tap',
                        style: TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 14)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Saved itineraries — device-local, opens offline.
  Future<void> _showSavedSheet() async {
    final records = await LocalItineraryStore.list();
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.bookmark_rounded,
                        size: 20, color: GoYo.tealDark),
                    const SizedBox(width: 8),
                    Text('Saved itineraries',
                        style: GoYoType.heading),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: GoYo.bg,
                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                      ),
                      child: Text('offline',
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: GoYo.tealDark)),
                    ),
                    const Spacer(),
                    if (records.isNotEmpty)
                      TextButton.icon(
                        onPressed: () async {
                          await LocalItineraryStore.clear();
                          setSheetState(() => records.clear());
                          if (mounted) {
                            setState(() => _localSaveId = null);
                          }
                        },
                        icon: Icon(Icons.delete_sweep_rounded,
                            size: 16, color: GoYo.danger),
                        label: Text('Clear all',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: GoYo.danger)),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                if (records.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    child: Center(
                      child: Text(
                        'Nothing saved yet.\nBuild a trip and tap Save to keep it on this device.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: GoYo.textMuted,
                            fontSize: 13,
                            height: 1.4),
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(ctx).size.height * 0.55),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: records.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final rec = records[i];
                        final plan = rec['plan'] ?? {};
                        final days = (plan['days'] as List? ?? []);
                        int spotCount = 0;
                        for (final d in days) {
                          spotCount += ((d['legs'] as List? ?? [])
                              .where((l) => l['type'] == 'spot')
                              .length);
                        }
                        final isActive = rec['id'] == _localSaveId;
                        return GestureDetector(
                          onTap: () {
                            Navigator.pop(ctx);
                            _loadHistoryItinerary(rec, fromLocal: true);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: GoYo.bg,
                              borderRadius: BorderRadius.circular(GoYoRadius.control),
                              border: Border.all(
                                  color:
                                      isActive ? GoYo.teal : GoYo.line,
                                  width: isActive ? 1.5 : 1),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color:
                                        GoYo.teal.withValues(alpha: 0.13),
                                    borderRadius:
                                        BorderRadius.circular(GoYoRadius.chip),
                                  ),
                                  child: const Icon(
                                      Icons.offline_pin_rounded,
                                      size: 20,
                                      color: GoYo.tealDark),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        rec['name'] ?? 'Itinerary',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            color: GoYo.ink),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${days.length} day${days.length == 1 ? '' : 's'} · $spotCount spots · ${rec['created_at'] ?? ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: GoYo.textMuted),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  onPressed: () async {
                                    await LocalItineraryStore.delete(
                                        rec['id']);
                                    setSheetState(() =>
                                        records.removeAt(i));
                                    if (mounted &&
                                        _localSaveId == rec['id']) {
                                      setState(
                                          () => _localSaveId = null);
                                    }
                                  },
                                  icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 19,
                                      color: GoYo.danger),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Planner header widgets ────────────────────────────────────────────

  Widget _creationTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.card),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
              child: Icon(icon, size: 19, color: iconColor),
            ),
            const SizedBox(height: 10),
            Text(title,
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink)),
            const SizedBox(height: 2),
            Text(subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: GoYo.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _shortcutButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          color: GoYo.bg,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(color: GoYo.line),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: GoYo.tealDark),
            const SizedBox(width: 7),
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: GoYo.ink)),
          ],
        ),
      ),
    );
  }

  /// One end of the Quick Build touring window.
  ///
  /// Deliberately the same shape as the date row above it -- same container,
  /// same radius, same icon-then-text -- because it answers the same kind of
  /// question and should not look like a different kind of control.
  Widget _quickTimeField({
    required String label,
    required TimeOfDay time,
    required ValueChanged<TimeOfDay> onPicked,
    required StateSetter setSheet,
  }) {
    return GestureDetector(
      onTap: () async {
        final picked = await pickGoYoTime(context, time);
        if (picked == null) return;
        onPicked(picked);
        setSheet(() {});
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: GoYo.teal.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(GoYoRadius.control),
        ),
        child: Row(
          children: [
            const Icon(Icons.schedule_rounded, size: 16, color: GoYo.tealDark),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          color: GoYo.textMuted)),
                  Text(timeLabel(time),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.ink)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _planAction(IconData icon, String label, VoidCallback onTap,
      {bool highlighted = false, Key? key}) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: highlighted
              ? GoYo.teal.withValues(alpha: 0.15)
              : GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
          border:
              Border.all(color: highlighted ? GoYo.tealDark : GoYo.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: GoYo.tealDark),
            // An empty label makes this icon-only. A fourth action in this
            // row left the title no room and "Your trip" ellipsised to
            // "Your...", so Notes carries its meaning in the icon alone.
            if (label.isNotEmpty) ...[
              const SizedBox(width: 5),
              Text(label,
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink)),
            ],
          ],
        ),
      ),
    );
  }

  void _loadHistoryItinerary(Map<String, dynamic> rec,
      {bool fromLocal = false}) {
    final plan = ItineraryPlan.fromJson(
        Map<String, dynamic>.from(rec['plan'] ?? {}));
    final payload = rec['payload'] != null
        ? Map<String, dynamic>.from(rec['payload'])
        : null;

    setState(() {
      _builtPlan = plan;
      _lastPayload = payload;
      _selectedDayIndex = 0;
      _hasUnsavedReorder = false;
      _completedDays
        ..clear()
        ..addAll((rec['completed_days'] as List? ?? []).cast<int>());
      _activeHistoryId = fromLocal ? null : rec['id'];
      _localSaveId = fromLocal ? rec['id'] : null;
      // Restore trip dates so rebuild/reorder keep working.
      final start =
          tripDateFromPayload(payload, 'start_datetime', 'start_date');
      final end = tripDateFromPayload(payload, 'end_datetime', 'end_date');
      if (start != null) _startDate = start;
      if (end != null) _endDate = end;

      // ...and the answers the WIZARD reads, which live only in memory. A
      // trip reloaded after a restart opened "Edit trip" saying "Area to
      // explore: Not chosen yet" for a trip plainly built for Edinburgh, and
      // it had to be picked again before it would regenerate. The stored
      // request already holds it.
      final g = ItineraryGlobalState.instance;
      final area = areaFromPayload(payload);
      if (area != null) {
        g.areaName = area.name;
        g.areaOsmType = area.osmType;
        g.areaOsmId = area.osmId;
        g.areaBbox = area.bbox;
        g.areaLat = area.lat;
        g.areaLon = area.lon;
      }
      final window = touringWindowFromPayload(payload);
      if (window != null) {
        g.startTime = window.start;
        g.endTime = window.end;
      }
    });
    ProximityAlertService.instance.syncWithPlan();
  }

  Future<void> _showHistorySheet() async {
    List<Map<String, dynamic>> records = [];
    int maxCount = 10;
    if (_userEmail == null) {
      // Guest history lives on this device.
      records = await GuestStore.history();
      maxCount = GuestStore.maxHistory;
    } else {
      try {
        // Opened all the time — serve from the persisted cache so the sheet
        // appears instantly; mutations below invalidate it.
        final cached = await ApiCache.instance.get(
          Uri.parse(
              '${ApiConfig.baseUrl}/api/app/users/$_userEmail/itineraries'),
          ttl: const Duration(minutes: 5),
          persist: true,
        );
        if (cached != null) {
          final body = jsonDecode(cached);
          maxCount = body['max'] ?? 10;
          records = (body['itineraries'] as List? ?? [])
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Network error: $e')));
        }
        return;
      }
    }
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> deleteRecord(int id) async {
            if (id < 0) {
              await GuestStore.deleteHistory(id);
              setSheetState(() => records.removeWhere((r) => r['id'] == id));
              if (_activeHistoryId == id) {
                setState(() => _activeHistoryId = null);
              }
              return;
            }
            try {
              final res = await http.delete(
                  Uri.parse('${ApiConfig.baseUrl}/api/app/itineraries/$id'));
              if (res.statusCode == 200) {
                await ApiCache.instance.invalidate('/itineraries');
                setSheetState(
                    () => records.removeWhere((r) => r['id'] == id));
                if (_activeHistoryId == id) {
                  setState(() => _activeHistoryId = null);
                }
              }
            } catch (_) {}
          }

          Future<void> clearAll() async {
            if (_userEmail == null) {
              await GuestStore.clearHistory();
              setSheetState(() => records.clear());
              setState(() => _activeHistoryId = null);
              return;
            }
            try {
              final res = await http.delete(Uri.parse(
                  '${ApiConfig.baseUrl}/api/app/users/$_userEmail/itineraries'));
              if (res.statusCode == 200) {
                await ApiCache.instance.invalidate('/itineraries');
                setSheetState(() => records.clear());
                setState(() => _activeHistoryId = null);
              }
            } catch (_) {}
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.history_rounded,
                          size: 20, color: GoYo.tealDark),
                      const SizedBox(width: 8),
                      Text(
                        'Itinerary history',
                        style: GoYoType.heading,
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: GoYo.bg,
                          borderRadius: BorderRadius.circular(GoYoRadius.chip),
                        ),
                        child: Text(
                          '${records.length}/$maxCount',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: GoYo.textMuted,
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (records.isNotEmpty)
                        TextButton.icon(
                          onPressed: clearAll,
                          icon: Icon(Icons.delete_sweep_rounded,
                              size: 16, color: GoYo.danger),
                          label: Text('Clear all',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: GoYo.danger)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (records.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 30),
                      child: Center(
                        child: Text(
                          'No saved itineraries yet.\nBuild a trip and tap Save to keep it here.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: GoYo.textMuted,
                              fontSize: 13,
                              height: 1.4),
                        ),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: BoxConstraints(
                          maxHeight:
                              MediaQuery.of(ctx).size.height * 0.55),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: records.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final rec = records[i];
                          final plan = rec['plan'] ?? {};
                          final days = (plan['days'] as List? ?? []);
                          int spotCount = 0;
                          for (final d in days) {
                            spotCount += ((d['legs'] as List? ?? [])
                                .where((l) => l['type'] == 'spot')
                                .length);
                          }
                          final completed =
                              (rec['completed_days'] as List? ?? []).length;
                          final isActive = rec['id'] == _activeHistoryId;

                          return GestureDetector(
                            onTap: () {
                              Navigator.pop(ctx);
                              _loadHistoryItinerary(rec);
                            },
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: GoYo.bg,
                                borderRadius: BorderRadius.circular(GoYoRadius.control),
                                border: Border.all(
                                    color:
                                        isActive ? GoYo.teal : GoYo.line,
                                    width: isActive ? 1.5 : 1),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color:
                                          GoYo.teal.withValues(alpha: 0.13),
                                      borderRadius:
                                          BorderRadius.circular(GoYoRadius.chip),
                                    ),
                                    child: const Icon(Icons.route_rounded,
                                        size: 20, color: GoYo.tealDark),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          rec['name'] ?? 'Itinerary',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            color: GoYo.ink,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${days.length} day${days.length == 1 ? '' : 's'} · $spotCount spots'
                                          '${completed > 0 ? ' · $completed/${days.length} done' : ''}'
                                          ' · ${rec['created_at'] ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 11,
                                              color: GoYo.textMuted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () =>
                                        deleteRecord(rec['id']),
                                    icon: Icon(Icons.delete_outline_rounded,
                                        size: 19, color: GoYo.danger),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _fetchSavedPlaces();
    _fetchCategories();
    // Per-spot "visited" marks survive restarts (device-local).
    ItineraryGlobalState.instance.loadCompletedSpots().then((_) {
      if (mounted) setState(() {});
    });
    _seedFromTravelPreferences();
    // Live updates: refresh the grid + itinerary picker the moment a spot
    // is saved or unsaved anywhere else in the app.
    SavedSpotsSync.instance.addListener(_onSavedSpotsSync);
  }

  /// Start both builders from what the traveller already told us.
  ///
  /// Interests and food choices were collected in the wizard and forgotten
  /// on close, so the same questions came back every trip -- and quick build,
  /// which asks nothing, had nothing to work with at all. The saved answers
  /// seed the shared state both builders read.
  ///
  /// Additive, never overwriting: anything picked for THIS trip stays, and a
  /// standing preference is a starting point rather than a cage.
  Future<void> _seedFromTravelPreferences() async {
    final global = ItineraryGlobalState.instance;
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    final saved = await loadTravelPrefs(email: email);
    if (!mounted || saved.isEmpty) return;
    // Seed the shared state ONCE per session. This screen is torn down and
    // rebuilt every time the itinerary closes, and the seed is additive, so
    // repeating it resurrected any interest the traveller had deselected for
    // this particular trip. _travelPrefs itself is refreshed either way --
    // it only ever reads the standing answers, never the per-trip ones.
    setState(() {
      _travelPrefs = saved;
      if (!global.travelPrefsSeeded) {
        global.travelPrefsSeeded = true;
        global.interests.addAll(saved.interests);
        global.travelNeeds.addAll(saved.dietary);
      }
    });
  }

  void _onSavedSpotsSync() {
    if (mounted) _fetchSavedPlaces();
  }

  Future<void> _fetchCategories() async {
    try {
      // Same persisted cache entry the Explore page uses.
      final body = await ApiCache.instance.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/categories'),
        ttl: const Duration(hours: 6),
        persist: true,
      );
      if (body != null && mounted) {
        final List<dynamic> data = jsonDecode(body);
        setState(() {
          _allCategories =
              data.map((e) => CategoryModel.fromJson(e)).toList();
        });
      }
    } catch (e) {
      debugPrint('Error fetching categories: $e');
    }
  }

  @override
  void dispose() {
    SavedSpotsSync.instance.removeListener(_onSavedSpotsSync);
    _savedSearchController.dispose();
    super.dispose();
  }

  Future<void> _fetchSavedPlaces() async {
    setState(() => _isLoading = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email');
      _userEmail = email;

      // Fetch all places — cached (shared with Explore/wizard) so revisits
      // of the itinerary tab don't re-download the whole list.
      final placesBody = await ApiCache.instance.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places'),
        ttl: const Duration(minutes: 2),
        persist: true,
      );

      // Saved ids: from the account, or from the device for guests.
      Set<int> savedIds;
      if (email == null) {
        savedIds = await GuestStore.savedPlaceIds();
      } else {
        final savedRes = await http.get(Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/saved-places'));
        if (savedRes.statusCode != 200) {
          setState(() => _isLoading = false);
          return;
        }
        savedIds = (jsonDecode(savedRes.body) as List).cast<int>().toSet();
      }

      // The user's star ratings power the shared spot sheet.
      if (email != null) {
        try {
          final ratingsRes = await http.get(Uri.parse(
              '${ApiConfig.baseUrl}/api/app/users/$email/ratings'));
          if (ratingsRes.statusCode == 200) {
            _userRatings
              ..clear()
              ..addEntries([
                for (final r in jsonDecode(ratingsRes.body) as List)
                  MapEntry(
                      r['place_id'] as int, (r['rating'] as num).toDouble()),
              ]);
          }
        } catch (_) {}
      }

      if (placesBody != null) {
        final List<dynamic> placesData = jsonDecode(placesBody);

        final allPlaces = placesData.map((e) => PlaceModel.fromJson(e)).toList();

        setState(() {
          _savedPlaces = allPlaces.where((p) => savedIds.contains(p.id)).toList();
          _placesById
            ..clear()
            ..addEntries(allPlaces.map((p) => MapEntry(p.id, p)));
          // Spots start unselected — the user picks the ones they want.
          // Drop selections for places that are no longer saved.
          _selectedItineraryPlaceIds.removeWhere((id) => !savedIds.contains(id));
          _mustSeePlaceIds.removeWhere((id) => !savedIds.contains(id));
        });
      }
    } catch (e) {
      debugPrint('Error fetching saved places: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _clearAllSaved() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (email == null) {
      await GuestStore.clearSavedPlaces();
      setState(() {
        _savedPlaces.clear();
      });
      SavedSpotsSync.instance.bump(); // sync explore bookmarks + profile count
      return;
    }

    try {
      final res = await http.delete(Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/saved-places/clear'));
      if (res.statusCode == 200) {
        setState(() {
          _savedPlaces.clear();
        });
        SavedSpotsSync.instance.bump(); // sync explore bookmarks + profile count
      }
    } catch (e) {
      debugPrint('Error clearing saved places: $e');
    }
  }

  Future<void> _unsavePlace(int placeId) async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email');
    if (email == null) {
      await GuestStore.removeSavedPlace(placeId);
      setState(() {
        _savedPlaces.removeWhere((p) => p.id == placeId);
      });
      SavedSpotsSync.instance.bump(); // sync explore bookmarks + profile count
      return;
    }
    try {
      final res = await http.delete(Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/saved-places/$placeId'));
      if (res.statusCode == 200) {
        setState(() {
          _savedPlaces.removeWhere((p) => p.id == placeId);
        });
        SavedSpotsSync.instance.bump(); // sync explore bookmarks + profile count
      }
    } catch (e) {
      debugPrint('Error unsaving place: $e');
    }
  }

  Widget _buildSavedGrid() {
    if (_isLoading) {
      return const Center(
          child: CircularProgressIndicator(color: GoYo.tealDark));
    }
    if (_savedPlaces.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.13),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.bookmark_border_rounded,
                  size: 38, color: GoYo.tealDark),
            ),
            const SizedBox(height: 18),
            Text(
              'No saved spots yet',
              style: GoYoType.heading,
            ),
            const SizedBox(height: 6),
            Text(
              'Bookmark places on the map and\nthey will show up here.',
              textAlign: TextAlign.center,
              style: TextStyle(color: GoYo.textMuted, fontSize: 13.5, height: 1.4),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: widget.onBrowseMap,
              style: FilledButton.styleFrom(
                backgroundColor: GoYo.navy,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(GoYoRadius.control)),
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 13),
              ),
              icon: const Icon(Icons.explore_rounded, size: 18),
              label: const Text('Browse the map',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
            ),
          ],
        ),
      );
    }
    final visiblePlaces = _savedPlaces
        .where((p) => matchesTokenPrefixSearch(p, _savedSearchQuery))
        .toList();

    if (visiblePlaces.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.search_off_rounded, size: 40, color: GoYo.textMuted),
            const SizedBox(height: 12),
            Text(
              'No saved spots match "${_savedSearchQuery.trim()}".',
              style: TextStyle(color: GoYo.textMuted, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 110),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
        childAspectRatio: 0.68,
      ),
      itemCount: visiblePlaces.length,
      itemBuilder: (context, index) {
        return _buildPlaceCardGrid(visiblePlaces[index]);
      },
    );
  }

  Widget _buildPlaceCardGrid(PlaceModel place) {
    return GestureDetector(
      onTap: () => _openSpotSheet(place),
      child: Container(
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.card),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 5,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  place.imageUrl != null && place.imageUrl!.isNotEmpty
                      ? Image.network(
                          '${ApiConfig.baseUrl}${place.imageUrl}',
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: GoYo.bg,
                            child: Icon(Icons.landscape_rounded,
                                color: GoYo.textMuted, size: 34),
                          ),
                        )
                      : Container(
                          color: GoYo.bg,
                          child: Icon(Icons.landscape_rounded,
                              color: GoYo.textMuted, size: 34),
                        ),
                  if (place.rating > 0)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: GoYo.card.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(GoYoRadius.card),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.star_rounded,
                                color: GoYo.amber, size: 13),
                            const SizedBox(width: 2),
                            Text(
                              place.rating.toStringAsFixed(1),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: GoYo.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: GestureDetector(
                      onTap: () => _unsavePlace(place.id),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: const BoxDecoration(
                          color: GoYo.teal,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.bookmark_rounded,
                            color: GoYo.navy, size: 16),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 4,
              child: Padding(
                padding: const EdgeInsets.all(11.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          place.placeName,
                          style: GoYoType.strong,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          (place.categories ?? []).isNotEmpty
                              ? place.categories!.map((c) => c.name).join(' · ')
                              : (place.description?.isNotEmpty == true
                                  ? place.description!
                                  : 'Saved location'),
                          style: TextStyle(
                              color: GoYo.textMuted, fontSize: 11.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () =>
                            _launchNavigation(place.latitude, place.longitude),
                        style: FilledButton.styleFrom(
                          backgroundColor: GoYo.teal,
                          foregroundColor: GoYo.navy,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(GoYoRadius.chip)),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          minimumSize: const Size(0, 34),
                        ),
                        icon: const Icon(Icons.navigation_rounded, size: 15),
                        label: const Text('Navigate',
                            style: TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 13)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Trip preference helpers ──────────────────────────────────────────

  Widget _buildItineraryTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 110),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Planner header: two ways to create + saved/history shortcuts ──
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_builtPlan == null) ...[
                  Text(
                    'Plan your next trip',
                    style: GoYoType.title,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Build it in one tap, or answer a few questions for a tailored plan.',
                    style: TextStyle(
                        fontSize: 12.5, color: GoYo.textMuted, height: 1.35),
                  ),
                  const SizedBox(height: 14),
                ],
                Row(
                  children: [
                    Expanded(
                      child: _creationTile(
                        icon: Icons.bolt_rounded,
                        iconColor: GoYo.amber,
                        title: 'Quick build',
                        subtitle: 'Destination + dates',
                        onTap: _showQuickBuildSheet,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _creationTile(
                        icon: Icons.auto_awesome_rounded,
                        iconColor: GoYo.tealDark,
                        title: 'Generate itinerary',
                        subtitle: 'Guided questionnaire',
                        onTap: _openWizard,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _shortcutButton(
                        icon: Icons.bookmark_rounded,
                        label: 'Saved',
                        onTap: _showSavedSheet,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _shortcutButton(
                        icon: Icons.history_rounded,
                        label: 'History',
                        onTap: _showHistorySheet,
                      ),
                    ),
                  ],
                ),
                if (_isBuildingItinerary && _builtPlan == null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: GoYo.teal.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                    ),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: GoYo.tealDark),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Building your trip…',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: GoYo.ink),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),

          // ── Result: the itinerary gets the rest of the page ──
          if (_builtPlan != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 18,
                    decoration: BoxDecoration(
                      color: GoYo.teal,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Your trip',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.heading,
                    ),
                  ),
                  // Only when there is something to read. A plan with nothing
                  // to report says nothing, which is the clean case and the
                  // common one.
                  if (_tripNotes().isNotEmpty) ...[
                    _planAction(
                      Icons.info_outline_rounded,
                      '',
                      () => TripNotesPopover.show(
                        context: context,
                        notes: _tripNotes(),
                        anchorKey: _notesAnchorKey,
                      ),
                      key: _notesAnchorKey,
                    ),
                    const SizedBox(width: 8),
                  ],
                  _planAction(
                    _localSaveId != null
                        ? Icons.bookmark_added_rounded
                        : Icons.bookmark_add_outlined,
                    _localSaveId != null ? 'Saved' : 'Save',
                    _saveCurrentLocally,
                    highlighted: _localSaveId != null,
                  ),
                  const SizedBox(width: 8),
                  _planAction(
                      Icons.edit_rounded, 'Edit', () => _openWizard(edit: true)),
                  const SizedBox(width: 8),
                  // The map is the full-trip view now that the timeline
                  // itself handles visits, travel legs and completion.
                  _planAction(Icons.map_rounded, 'Full', () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ItineraryMapPage(
                          plan: _builtPlan!,
                          userEmail: _userEmail ?? '',
                          completedPlaceIds:
                              ProgressSync.instance.completedPlaceIds,
                          completedDays: _completedDays,
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
            if (_builtPlan!.warning != null)
              Container(
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: GoYo.amber.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(GoYoRadius.control),
                  border:
                      Border.all(color: GoYo.amber.withValues(alpha: 0.5)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        size: 18, color: GoYo.amber),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _builtPlan!.warning!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: GoYo.ink,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            // The notes these used to stack here -- repairs, must-sees that
            // would not fit, what the destination could not fill -- now live
            // behind the header's notes button (see _tripNotes). Four cards,
            // two of them amber, pushed the trip itself off the first screen
            // and made an ordinary outcome look like a failure.
            if (_builtPlan!.summary != null)
              _buildTripSummaryCard(_builtPlan!.summary!),
            _buildTimelineDayTabs(),
            if (_isBuildingItinerary)
              Container(
                margin: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(
                  color: GoYo.teal.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(GoYoRadius.chip),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: GoYo.tealDark),
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Recalculating route times…',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: GoYo.ink,
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text(
                'Hold & drag to reorder · swipe left to remove · drop on a day tab to move',
                style: TextStyle(fontSize: 11, color: GoYo.textMuted),
              ),
            ),
            if (_builtPlan!.days.isEmpty)
              Center(
                child: Padding(
                  padding: EdgeInsets.all(40),
                  child: Text('No route legs generated.',
                      style: TextStyle(color: GoYo.textMuted)),
                ),
              )
            else
              Builder(
                builder: (context) {
                  final safeIndex = (_selectedDayIndex >= 0 &&
                          _selectedDayIndex < _builtPlan!.days.length)
                      ? _selectedDayIndex
                      : 0;
                  final currentDay = _builtPlan!.days[safeIndex];
                  final startStay = currentDay.legs.isNotEmpty &&
                          currentDay.legs.first.type == 'stay'
                      ? currentDay.legs.first
                      : null;
                  final endStay = currentDay.legs.length > 1 &&
                          currentDay.legs.last.type == 'stay'
                      ? currentDay.legs.last
                      : null;
                  final spotLegs = currentDay.legs
                      .where((l) => l.type == 'spot')
                      .toList();
                  final travelLegs = currentDay.legs
                      .where((l) => l.type == 'travel')
                      .toList();

                  // A spot's time is visit_duration_minutes on a v1 leg and
                  // duration_minutes on a v2 one -- whichever is set, never
                  // both added, since a v1 leg often carries the same figure
                  // in each and adding them doubled every visit. Travel and
                  // meal legs only ever have duration_minutes.
                  final int totalDayMins = dayWallClockMinutes(currentDay.legs);

                  // Meal legs sit between spots in the leg sequence; map
                  // each lunch to the spot it follows, dinner to the day end.
                  // Free-time (spontaneous discovery) blocks come after the
                  // last visit, before the return leg.
                  final layout = layoutDayLegs(currentDay.legs);
                  final dinnerLeg = layout.dinner;
                  final freeLeg = layout.trailingFree;

                  final dayNum = currentDay.dayIndex;
                  // Same 0-based index, spoken the way a traveller counts.
                  final dayLabel = dayNum + 1;
                  final isDayDone = _completedDays.contains(dayNum);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Where this day actually is. "Day 1" answers when;
                      // this answers where, which is the more useful half
                      // once a trip has several days in one city.
                      if (currentDay.theme != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 2),
                          child: Row(
                            children: [
                              Icon(Icons.place_rounded,
                                  size: 15, color: GoYo.teal),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  currentDay.theme!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: GoYo.ink,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14.5,
                                    letterSpacing: 0.1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      // v2-only: this day's own warnings (a stop that
                      // wouldn't fit, a meal with no room). Always empty on
                      // a v1 plan, so nothing renders here for one.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                        child: GestureDetector(
                          onTap: () => _toggleDayComplete(dayNum),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: isDayDone
                                  ? GoYo.tealDark.withValues(alpha: 0.12)
                                  : GoYo.card,
                              borderRadius: BorderRadius.circular(GoYoRadius.control),
                              border: Border.all(
                                  color:
                                      isDayDone ? GoYo.tealDark : GoYo.line),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  isDayDone
                                      ? Icons.check_circle_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  size: 18,
                                  color: isDayDone
                                      ? GoYo.tealDark
                                      : GoYo.textMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isDayDone
                                        ? 'Day $dayLabel completed — nice one!'
                                        : 'Mark day $dayLabel as complete',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: isDayDone
                                          ? GoYo.tealDark
                                          : GoYo.ink,
                                    ),
                                  ),
                                ),
                                if (isDayDone)
                                  Text(
                                    'undo',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: GoYo.textMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (startStay != null)
                        _buildTimelineStayCard(startStay, true, totalDayMins),
                      // Anything happening before the first stop -- on a day
                      // with no stops at all, this is the whole day.
                      ...layout.leading.map(_buildDayLegBadge),
                      // Leaving-base leg: travel method · distance · time,
                      // same as the full view's first connector.
                      if (spotLegs.isNotEmpty && travelLegs.isNotEmpty)
                        _buildTimelineTravelBadge(travelLegs.first),
                      ReorderableListView.builder(
                        padding: const EdgeInsets.only(top: 4, bottom: 4),
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        buildDefaultDragHandles: false,
                        itemCount: spotLegs.length,
                        onReorder: (oldIdx, newIdx) =>
                            _onReorderSpots(oldIdx, newIdx, spotLegs),
                        itemBuilder: (context, idx) {
                          final spot = spotLegs[idx];
                          final nextTravelIdx = idx + 1;
                          final travelToNext = nextTravelIdx < travelLegs.length
                              ? travelLegs[nextTravelIdx]
                              : null;
                          final spotNumber = idx + 1;

                          return ReorderableDelayedDragStartListener(
                            key: ValueKey(
                                'spot_${spot.placeId ?? spot.name}_$idx'),
                            index: idx,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildTimelineSpotCard(
                                    currentDay, spot, spotNumber, idx),
                                ...(layout.afterSpot[idx] ?? [])
                                    .map(_buildDayLegBadge),
                                if (travelToNext != null &&
                                    idx < spotLegs.length - 1)
                                  _buildTimelineTravelBadge(travelToNext),
                              ],
                            ),
                          );
                        },
                      ),
                      if (freeLeg != null) _buildFreeTimeBadge(freeLeg),
                      if (dinnerLeg != null) _buildMealBadge(dinnerLeg),
                      // Return-to-base leg (last travel leg), like the
                      // full view's closing connector.
                      if (endStay != null &&
                          spotLegs.isNotEmpty &&
                          travelLegs.length > spotLegs.length)
                        _buildTimelineTravelBadge(travelLegs.last),
                      if (endStay != null)
                        _buildTimelineStayCard(endStay, false, totalDayMins),
                    ],
                  );
                },
              ),
          ] else ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 30),
              child: Column(
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: GoYo.teal.withValues(alpha: 0.13),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.auto_awesome_rounded,
                        size: 34, color: GoYo.tealDark),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Ready to plan your trip?',
                    style: GoYoType.heading,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Quick build gets you a trip in one tap.\nGenerate itinerary asks a few questions and tailors every day to you.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12.5, color: GoYo.textMuted, height: 1.4),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Builds the v2 rebuild-in-place payload for a manual edit on the plan
  /// already on screen — drag-reorder, cross-day move, or delete — none of
  /// which touch anything about the trip except which spots appear where.
  /// `must_see_ids` carries that on-screen order, walked day by day in
  /// order (skipping [excludeSpotId], when given, for a spot the caller is
  /// in the middle of removing), together with `respect_order: true` —
  /// that's how v2 learns "keep exactly this order" instead of
  /// re-clustering or re-scoring from scratch. must_see_ids is the only
  /// ordered list TripRequirements carries (see
  /// backend/itinerary/plan.py's RESPECT_ORDER section), so it's also the
  /// only place this reads order from.
  ///
  /// Trip-wide settings this screen lets the traveller edit directly
  /// (dates, times, pace, travel mode, budget, interests, meals) always
  /// come from the screen's own live state, the same as every rebuild
  /// already did before v2. The base/end location is the one exception --
  /// it is only live state once the traveller has actually chosen one, for
  /// the reason spelled out at `startLocation` below. Settings with no editor
  /// here at all (area, per-day location overrides, party, mobility/
  /// dietary needs, avoid list, free-time ratio, extra buffer) come from
  /// whatever v2 payload is already on file — `_lastPayload` — when the
  /// plan on screen is itself v2 (`_builtPlan.schemaVersion == 2`, written
  /// by [buildItineraryPlanPayload] or a previous call to this function).
  /// An older saved trip built by the legacy engine (`schemaVersion == 1`)
  /// never had a v2 payload at all — `place_ids`/`stay_location`/... share
  /// almost no field names with `area`/`day_windows`/... — so those fall
  /// back to the same `ItineraryGlobalState` area fields the wizard's own
  /// area step populates. Either way, only ever a v2-shaped payload comes
  /// out of this function.
  Map<String, dynamic> _buildV2RebuildPayload({int? excludeSpotId}) {
    final orderedIds = <int>[
      for (final day in _builtPlan?.days ?? const <ItineraryDay>[])
        for (final leg in day.legs)
          if (leg.type == 'spot' && leg.placeId != null && leg.placeId != excludeSpotId)
            leg.placeId!,
    ];

    final storedIsV2 =
        (_builtPlan?.schemaVersion ?? 1) == 2 && _lastPayload?['area'] is Map;
    final stored = storedIsV2 ? _lastPayload! : null;
    final g = ItineraryGlobalState.instance;

    final area = stored != null
        ? Map<String, dynamic>.from(stored['area'] as Map)
        : {
            'name': g.areaName ??
                (g.stayIsSet && _stayController.text.isNotEmpty
                    ? _stayController.text
                    : 'Base'),
            'osm_type': g.areaOsmType,
            'osm_id': g.areaOsmId,
            'bbox': g.areaBbox,
          };

    final numDays = _builtPlan?.days.length ?? 1;
    final window = [_formatTime(_startTime), _formatTime(_endTime)];

    // Where the trip is based. The stay fields are SEEDED with an Edinburgh
    // placeholder that only the wizard's location step ever replaces, so a
    // quick-built trip has never set one -- sending them regardless moved
    // the base of every rebuilt trip to Edinburgh, whatever city it was in,
    // and recomputed the whole schedule around that. Only a base the
    // traveller actually chose is used; otherwise the trip's own payload
    // supplies it, and failing that it is left out entirely so the engine
    // falls back to the area centre, exactly as it did on the first build.
    final storedEnd = stored?['end_location'];
    final startLocation = rebuildStartLocation(
      stayIsSet: g.stayIsSet,
      stayLat: _stayLat,
      stayLon: _stayLon,
      stayName: _stayController.text,
      storedStartLocation: stored?['start_location'],
    );

    return {
      'area': area,
      'start_date': _fmtIsoDate(_startDate ?? DateTime.now()),
      'end_date': _fmtIsoDate(_endDate ?? DateTime.now()),
      'day_windows': [for (int i = 0; i < numDays; i++) window],
      if (stored?['day_locations'] != null) 'day_locations': stored!['day_locations'],
      'start_location': ?startLocation,
      if (_endLat != null && _endLon != null)
        'end_location': {
          'lat': _endLat,
          'lon': _endLon,
          'name': _endController.text.isNotEmpty
              ? _endController.text
              : 'Ending Point',
        }
      else if (startLocation != null)
        'end_location': startLocation
      else if (storedEnd is Map)
        'end_location': Map<String, dynamic>.from(storedEnd),
      'pace': _pace,
      'travel_mode': _travelMode,
      'budget_level': _budgetLevel,
      'interests': _interests.toList(),
      'party': stored?['party'] ?? {'type': 'solo'},
      'mobility_needs': stored?['mobility_needs'] ?? const [],
      'dietary_needs': stored?['dietary_needs'] ?? const [],
      'must_see_ids': orderedIds,
      'avoid_ids': stored?['avoid_ids'] ?? const [],
      'include_meals': _includeMeals,
      'free_time_ratio': stored?['free_time_ratio'] ?? 0.0,
      'extra_buffer_minutes': stored?['extra_buffer_minutes'] ?? 15,
      'respect_order': true,
    };
  }

  /// Rebuilds the trip on screen around its current spot order. [excludeSpotId],
  /// when given, drops that one spot from the order before asking v2 to
  /// replan — used by the swipe-to-delete handler, which (like every other
  /// manual edit here) doesn't touch `_builtPlan` locally and instead waits
  /// for this call's own response to reflect the change.
  Future<void> _rebuildTripItinerary({int? excludeSpotId}) async {
    if (_builtPlan == null || _startDate == null || _endDate == null) return;
    setState(() => _isBuildingItinerary = true);

    final payload = _buildV2RebuildPayload(excludeSpotId: excludeSpotId);

    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/itinerary/plan'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      if (res.statusCode == 200) {
        final plan = ItineraryPlan.fromJson(jsonDecode(res.body));
        setState(() {
          _builtPlan = plan;
          _lastPayload = payload;
          _hasUnsavedReorder = false;
          if (_selectedDayIndex >= _builtPlan!.days.length) _selectedDayIndex = 0;
        });
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Itinerary recalculated & times updated!')));
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_errorDetail(res))));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _isBuildingItinerary = false);
    }
  }

  void _onReorderSpots(int oldIndex, int newIndex, List<ItineraryLeg> spotLegs) {
    if (_builtPlan == null) return;
    if (oldIndex < newIndex) newIndex -= 1;
    if (oldIndex < 0 || oldIndex >= spotLegs.length || newIndex < 0 || newIndex > spotLegs.length) return;
    final movedSpot = spotLegs.removeAt(oldIndex);
    spotLegs.insert(newIndex, movedSpot);

    final safeIndex = (_selectedDayIndex >= 0 && _selectedDayIndex < _builtPlan!.days.length) ? _selectedDayIndex : 0;
    final currentDay = _builtPlan!.days[safeIndex];
    final startStay = currentDay.legs.isNotEmpty && currentDay.legs.first.type == 'stay' ? currentDay.legs.first : null;
    final endStay = currentDay.legs.length > 1 && currentDay.legs.last.type == 'stay' ? currentDay.legs.last : null;
    final travelLegs = currentDay.legs.where((l) => l.type == 'travel').toList();

    final newLegs = <ItineraryLeg>[];
    if (startStay != null) newLegs.add(startStay);
    for (int i = 0; i < spotLegs.length; i++) {
      if (i < travelLegs.length) newLegs.add(travelLegs[i]);
      newLegs.add(spotLegs[i]);
    }
    if (spotLegs.length < travelLegs.length) newLegs.add(travelLegs.last);
    if (endStay != null) newLegs.add(endStay);

    final newDays = <ItineraryDay>[];
    for (int d = 0; d < _builtPlan!.days.length; d++) {
      if (d == _selectedDayIndex) {
        newDays.add(ItineraryDay(dayIndex: currentDay.dayIndex, date: currentDay.date, legs: newLegs));
      } else {
        newDays.add(_builtPlan!.days[d]);
      }
    }

    // No payload bookkeeping needed here -- _buildV2RebuildPayload (see its
    // doc comment) reads the on-screen spot order straight off _builtPlan
    // at rebuild time, so setting it below is enough to carry this reorder
    // into the debounced rebuild call.
    setState(() {
      // copyWith, not a fresh ItineraryPlan: the constructor defaults
      // schemaVersion to 1, which would make the next rebuild treat this
      // v2 trip as legacy and take its area from global state.
      _builtPlan = _builtPlan!.copyWith(days: newDays);
      _hasUnsavedReorder = true;
    });
    Future.delayed(const Duration(milliseconds: 350), () {
      if (mounted && _hasUnsavedReorder) {
        _rebuildTripItinerary();
      }
    });
  }

  String _formatDayTabDate(String isoDate) {
    final parsed = DateTime.tryParse(isoDate);
    if (parsed == null) return isoDate;
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${months[parsed.month - 1]} ${parsed.day}';
  }

  Widget _buildTimelineDayTabs() {
    if (_builtPlan == null || _builtPlan!.days.isEmpty) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: _builtPlan!.days.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final day = _builtPlan!.days[index];
          final isSelected = _selectedDayIndex == index;
          return DragTarget<Object>(
            onWillAcceptWithDetails: (details) {
              final data = details.data;
              if (data is ItineraryLeg) {
                return data.type == 'spot' && index != _selectedDayIndex;
              }
              return false;
            },
            onAcceptWithDetails: (details) {
              final data = details.data;
              if (data is ItineraryLeg) {
                _moveLegToDay(data, _selectedDayIndex, index);
              }
            },
            builder: (context, candidateData, rejectedData) {
              final isOver = candidateData.isNotEmpty;
              return GestureDetector(
                onTap: () => setState(() => _selectedDayIndex = index),
                child: AnimatedContainer(
                  duration: GoYoMotion.quick,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  decoration: BoxDecoration(
                    color: isOver
                        ? GoYo.teal.withValues(alpha: 0.3)
                        : (isSelected ? GoYo.navy : GoYo.card),
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
                    border: Border.all(
                      color: isOver
                          ? GoYo.tealDark
                          : (isSelected ? GoYo.navy : GoYo.line),
                      width: isOver ? 2.0 : 1.0,
                    ),
                    boxShadow: isSelected ? null : GoYo.softShadow,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_completedDays.contains(day.dayIndex)) ...[
                            Icon(
                              Icons.check_circle_rounded,
                              size: 12,
                              color: isSelected ? GoYo.teal : GoYo.tealDark,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            // day_index is 0-based on the wire; travellers
                            // count from one, and the engine's own repair
                            // notes already say "day 2 (2026-08-26)".
                            'Day ${day.dayIndex + 1}',
                            style: TextStyle(
                              color: isOver
                                  ? GoYo.ink
                                  : (isSelected ? GoYo.teal : GoYo.ink),
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        _formatDayTabDate(day.date),
                        style: TextStyle(
                          color: isOver
                              ? GoYo.ink
                              : (isSelected
                                  ? Colors.white.withValues(alpha: 0.75)
                                  : GoYo.textMuted),
                          fontWeight: FontWeight.w600,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _summaryStatChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: GoYo.bg,
        borderRadius: BorderRadius.circular(GoYoRadius.chip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: GoYo.tealDark),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: GoYo.ink,
            ),
          ),
        ],
      ),
    );
  }

  /// A quiet notice card for a v2-only plan detail -- repair notes, spots
  /// that didn't fit, or a day's own warnings. All three sources are always
  /// empty on a v1 plan (see place_model.dart's ItineraryPlan/ItineraryDay
  /// doc comments), so [lines] is empty and this renders nothing -- not an
  /// empty card -- which is what keeps a v1 trip looking exactly as it
  /// always has.
  /// The human sentence out of an error response.
  ///
  /// The backend's 4xx bodies are `{"detail": "..."}` -- requirements.py
  /// writes those messages for a traveller to read. Showing the raw body
  /// instead puts JSON on screen.
  String _errorDetail(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return res.body;
  }

  /// The places the traveller explicitly pinned that the planner could not
  /// fit, ready to show.
  ///
  /// Deliberately NOT every unscheduled place: the engine reports each one it
  /// left out, and a normal trip drops a couple of dozen with reasons like
  /// "exceeded the trip's pace limit" -- that is the planner working, not
  /// something a traveller needs to read. A must-see is different: they asked
  /// for it by name and deserve to know it did not make the trip.
  ///
  /// v2's unscheduled entries carry no place name (only an id and a reason),
  /// so the name comes from the same place lookup the spot cards use.
  List<String> _missedMustSeeLines() {
    final plan = _builtPlan;
    if (plan == null) return const [];
    final requested = <int>{
      ..._mustSeePlaceIds,
      ...?(_lastPayload?['must_see_ids'] as List?)?.whereType<int>(),
    };
    if (requested.isEmpty) return const [];
    return [
      for (final u in plan.unscheduled)
        if (requested.contains(u.placeId))
          (() {
            final name = _placesById[u.placeId]?.placeName ?? u.name;
            return u.reason.isNotEmpty ? '$name — ${u.reason}' : name;
          })(),
    ];
  }

  /// Everything the trip has to say about itself, gathered for the notes
  /// popover. Empty groups are dropped, so a plan with nothing to report shows
  /// no button at all rather than an empty sheet.
  /// Anchors the notes popover to the button that opens it, so it grows out
  /// of the control rather than the middle of the screen.
  final GlobalKey _notesAnchorKey = GlobalKey();

  List<TripNote> _tripNotes() {
    final plan = _builtPlan;
    if (plan == null) return const [];
    final capacity = plan.summary?['capacity_note'];
    final dayWarnings = [
      for (final day in plan.days)
        if (day.warnings.isNotEmpty)
          TripNote(
            icon: Icons.info_outline_rounded,
            tint: GoYo.tealDark,
            title: 'Day ${day.dayIndex + 1}',
            lines: day.warnings,
          ),
    ];
    return [
      TripNote(
        icon: Icons.auto_fix_high_rounded,
        tint: GoYo.tealDark,
        title: 'Your plan was adjusted',
        lines: plan.repairs,
      ),
      TripNote(
        icon: Icons.event_busy_rounded,
        tint: GoYo.amber,
        title: "Couldn't fit your must-sees",
        lines: _missedMustSeeLines(),
      ),
      TripNote(
        icon: Icons.explore_off_rounded,
        tint: GoYo.tealDark,
        title: 'About this destination',
        lines: [if (capacity is String && capacity.isNotEmpty) capacity],
      ),
      ...dayWarnings,
    ].where((note) => note.lines.isNotEmpty).toList();
  }

  Widget _buildTripSummaryCard(Map<String, dynamic> summary) {
    final cost = summary['estimated_cost'] as Map<String, dynamic>?;
    final travelMins = summary['total_travel_minutes'] as int? ?? 0;
    // v2's summary carries only num_days, spots_scheduled, distance and
    // travel time -- no visiting total, meal count or left-out count -- so
    // every v2 trip read "0 mins visiting" and lost the other two chips.
    // The plan itself already knows all three, so count them from it and
    // keep the summary's own figure when a v1 trip supplies one.
    final visitMins =
        summary['total_visit_minutes'] as int? ?? _builtPlan?.visitMinutes ?? 0;
    final mealCount =
        summary['meals_included'] as int? ?? _builtPlan?.mealCount ?? 0;
    final leftOut =
        summary['spots_unscheduled'] as int? ?? _builtPlan?.unscheduled.length ?? 0;

    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.insights_rounded,
                  size: 16, color: GoYo.tealDark),
              const SizedBox(width: 6),
              Text(
                'Trip summary',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink,
                ),
              ),
              const Spacer(),
              if (cost != null)
                Text(
                  'est £${(cost['total'] as num? ?? 0).toStringAsFixed(0)} pp',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: GoYo.tealDark,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _summaryStatChip(Icons.place_rounded,
                  countLabel(summary['spots_scheduled'] as int? ?? 0, 'spot')),
              _summaryStatChip(Icons.route_rounded,
                  '${summary['total_distance_km'] ?? 0} km'),
              _summaryStatChip(
                  Icons.schedule_rounded, '${_formatDuration(travelMins)} travel'),
              _summaryStatChip(Icons.hourglass_bottom_rounded,
                  '${_formatDuration(visitMins)} visiting'),
              if (mealCount > 0)
                _summaryStatChip(
                    Icons.restaurant_rounded, countLabel(mealCount, 'meal')),
              if (leftOut > 0)
                _summaryStatChip(
                    Icons.error_outline_rounded, '$leftOut left out'),
            ],
          ),
          if (cost != null) ...[
            const SizedBox(height: 8),
            Text(
              'Est. food £${(cost['food'] as num? ?? 0).toStringAsFixed(0)} · attractions £${(cost['attractions'] as num? ?? 0).toStringAsFixed(0)} · transport £${(cost['transport'] as num? ?? 0).toStringAsFixed(0)} — per person, rough guide.',
              style: TextStyle(fontSize: 10.5, color: GoYo.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  /// The deliberately unplanned 30% of a flexible day.
  Widget _buildFreeTimeBadge(ItineraryLeg leg) {
    final timeStr = _formatTime12Hour(leg.arrivalTime);
    final mins = leg.durationMinutes ?? 0;
    return Padding(
      padding: const EdgeInsets.only(left: 20, right: 20, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: GoYo.line)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: GoYo.tealDark.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(GoYoRadius.card),
                border: Border.all(
                    color: GoYo.tealDark.withValues(alpha: 0.35)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.explore_rounded, size: 14, color: GoYo.tealDark),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      freeTimeLabel(timeStr, mins),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: GoYo.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The right badge for a meal, a break or a block of free time.
  Widget _buildDayLegBadge(ItineraryLeg leg) {
    switch (leg.type) {
      case 'meal':
        return _buildMealBadge(leg);
      case 'break':
        return _buildBreakBadge(leg);
      default:
        return _buildFreeTimeBadge(leg);
    }
  }

  /// A pause at the stop just visited -- a coffee, a rest, time to sit and
  /// look at the view. The planner adds these when a day has time to spare,
  /// instead of sending the traveller to another place to fill it.
  Widget _buildBreakBadge(ItineraryLeg breakLeg) {
    final timeStr = _formatTime12Hour(breakLeg.arrivalTime);
    return Padding(
      padding: const EdgeInsets.only(left: 20, right: 20, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: GoYo.line)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: GoYo.tealDark.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(GoYoRadius.card),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.local_cafe_rounded,
                      size: 14, color: GoYo.tealDark),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      // No place name: the break sits directly beneath the
                      // stop it belongs to, and including it ellipsised away
                      // the two values that matter -- "Break at Camera
                      // Obscura & World of Illusions · 12..." lost both the
                      // time and the length. (The meal badge keeps ITS name,
                      // because a meal venue is a different place.)
                      'Break · $timeStr · '
                      '${breakLeg.durationMinutes ?? 0} min',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: GoYo.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMealBadge(ItineraryLeg mealLeg) {
    final timeStr = _formatTime12Hour(mealLeg.arrivalTime);
    return Padding(
      padding: const EdgeInsets.only(left: 20, right: 20, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: GoYo.line)),
          ),
          const SizedBox(width: 14),
          // Flexible bounds the pill to the leftover row width so a long meal
          // name ellipsizes instead of overflowing the timeline row.
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: GoYo.amber.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(GoYoRadius.card),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    mealLeg.meal == 'dinner'
                        ? Icons.dinner_dining_rounded
                        : Icons.lunch_dining_rounded,
                    size: 14,
                    color: GoYo.amber,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '${mealLeg.name ?? 'Meal'} · $timeStr · ${mealLeg.durationMinutes ?? 60} min',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: GoYo.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimelineTravelBadge(ItineraryLeg travelLeg) {
    final icon = getTravelIcon(travelLeg.mode);
    final modeName = formatTravelMode(travelLeg.mode).toLowerCase();
    final badgeText = travelBadgeText(
      distanceKm: travelLeg.distanceKm,
      durationMinutes: travelLeg.durationMinutes,
      modeName: modeName,
    );
    final walkable =
        isWalkableHop(distanceKm: travelLeg.distanceKm, mode: travelLeg.mode);

    return Padding(
      padding: const EdgeInsets.only(left: 20, right: 20, top: 2, bottom: 2),
      child: Row(
        children: [
          // Continue the timeline rail
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: GoYo.line)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: GoYo.teal.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(GoYoRadius.card),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: GoYo.tealDark),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    badgeText,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: GoYo.ink,
                    ),
                  ),
                ),
                if (walkable) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: GoYo.tealDark.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(GoYoRadius.chip),
                    ),
                    child: Text(
                      'walkable',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: GoYo.tealDark,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime12Hour(String? timeStr) {
    if (timeStr == null || timeStr.isEmpty) return '10:00 am';
    if (timeStr.toLowerCase().contains('am') || timeStr.toLowerCase().contains('pm')) {
      return timeStr;
    }
    final parts = timeStr.split(':');
    if (parts.length >= 2) {
      final hour = int.tryParse(parts[0]);
      final min = int.tryParse(parts[1]);
      if (hour != null && min != null) {
        final period = hour >= 12 ? 'pm' : 'am';
        int displayHour = hour % 12;
        if (displayHour == 0) displayHour = 12;
        final minStr = min.toString().padLeft(2, '0');
        return '$displayHour:$minStr $period';
      }
    }
    return timeStr;
  }

  Widget _buildTimelineStayCard(ItineraryLeg stayLeg, bool isStart, [int? totalDayMins]) {
    final timeStr = _formatTime12Hour(
      isStart ? (stayLeg.departureTime ?? '10:00') : (stayLeg.arrivalTime ?? '18:00'),
    );

    String titleStr = 'Your base';
    if (stayLeg.name != null &&
        stayLeg.name!.isNotEmpty &&
        stayLeg.name != 'Base Accommodation' &&
        stayLeg.name != 'Base Hotel' &&
        !stayLeg.name!.startsWith('Map Base')) {
      titleStr = shortPlaceLabel(stayLeg.name!);
    }

    final hrs = (totalDayMins ?? 0) ~/ 60;
    final mins = (totalDayMins ?? 0) % 60;
    final dayTotalStr =
        !isStart && totalDayMins != null && totalDayMins > 0
            ? 'Full day · ${hrs}h ${mins.toString().padLeft(2, '0')}m'
            : null;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 20),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [GoYo.navy, Color(0xFF1D2E5C)],
        ),
        borderRadius: BorderRadius.circular(GoYoRadius.card),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: GoYo.teal.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(GoYoRadius.control),
            ),
            child: Icon(
              isStart ? Icons.flag_rounded : Icons.night_shelter_rounded,
              color: GoYo.teal,
              size: 21,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isStart ? 'START FROM' : 'RETURN TO',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  titleStr,
                  style: GoYoType.strong.copyWith(color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: GoYo.teal,
                  borderRadius: BorderRadius.circular(GoYoRadius.card),
                ),
                child: Text(
                  timeStr,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: GoYo.navy,
                  ),
                ),
              ),
              if (dayTotalStr != null) ...[
                const SizedBox(height: 4),
                Text(
                  dayTotalStr,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTimelineSpotCard(
      ItineraryDay day, ItineraryLeg spotLeg, int spotNumber, int idx) {
    // The v2 planner's legs carry no image or categories, so prefer the real
    // place when it is known; a v1 plan still has them on the leg itself.
    final place = _placesById[spotLeg.placeId];
    final imageUrl = place?.imageUrl ?? spotLeg.imageUrl;
    final categories = place?.categories ?? spotLeg.categories;
    // v2 names this duration_minutes, so visitDurationMinutes is always null
    // there and every card printed the same fabricated "1 hr 00 mins".
    final durationStr =
        compactDuration(spotLeg.visitDurationMinutes ?? spotLeg.durationMinutes);
    final arrival = _formatTime12Hour(spotLeg.arrivalTime);
    final done = _isSpotDone(day.dayIndex, spotLeg);

    final cardContent = Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.card),
        border: Border.all(color: GoYo.line),
        boxShadow: GoYo.softShadow,
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(GoYoRadius.control),
            child: imageUrl != null && imageUrl.isNotEmpty
                ? Image.network(
                    ApiConfig.mediaUrl(imageUrl)!,
                    width: 78,
                    height: 78,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 78,
                      height: 78,
                      color: GoYo.bg,
                      child: Icon(Icons.landscape_rounded,
                          color: GoYo.textMuted, size: 26),
                    ),
                  )
                : Container(
                    width: 78,
                    height: 78,
                    color: GoYo.bg,
                    child: Icon(Icons.landscape_rounded,
                        color: GoYo.textMuted, size: 26),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: GoYo.teal.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                      ),
                      child: Text(
                        arrival,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: GoYo.tealDark,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        durationStr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: GoYo.textMuted,
                        ),
                      ),
                    ),
                    // v2-only: the schedule padding folded into this stop's
                    // arrival time -- traffic, parking, the walk from the
                    // car, a queue to get in. Always empty on a v1 leg, so
                    // this never appears on an older saved trip.
                    if (spotLeg.buffers.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      _BufferChip(buffers: spotLeg.buffers),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  spotLeg.name ?? 'Spot',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoYoType.strong.copyWith(
                    // Visited spots strike through, like the full view.
                    decoration: done
                        ? TextDecoration.lineThrough
                        : TextDecoration.none,
                    decorationColor: GoYo.tealDark,
                    decorationThickness: 2.2,
                  ),
                ),
                if (categories != null &&
                    categories.isNotEmpty &&
                    categories.first.name.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    categories.map((c) => c.name).join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: GoYo.textMuted,
                    ),
                  ),
                ],
                // v2-only: why the scorer picked this stop. Quiet and
                // secondary -- it explains, it does not shout. Always
                // empty (and therefore invisible) on a v1 plan.
                if (spotLeg.reasons.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(Icons.tips_and_updates_rounded,
                          size: 11, color: GoYo.textMuted),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          spotLeg.reasons.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            color: GoYo.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (done) ...[
            Icon(Icons.check_circle_rounded, size: 18, color: GoYo.tealDark),
            const SizedBox(width: 4),
          ],
          Icon(Icons.drag_indicator_rounded,
              size: 18, color: GoYo.line),
        ],
      ),
    );

    final interactiveCard = Dismissible(
      key: ValueKey('dismiss_spot_${spotLeg.placeId ?? spotLeg.name}_$idx'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 22),
        decoration: BoxDecoration(
          color: GoYo.danger,
          borderRadius: BorderRadius.circular(GoYoRadius.card),
        ),
        child:
            const Icon(Icons.delete_rounded, color: Colors.white, size: 24),
      ),
      onDismissed: (direction) {
        setState(() {
          if (spotLeg.placeId != null) {
            _selectedItineraryPlaceIds.remove(spotLeg.placeId);
            _mustSeePlaceIds.remove(spotLeg.placeId);
          }
        });
        // _builtPlan itself isn't touched here -- _rebuildTripItinerary's
        // excludeSpotId drops this one spot from the order it sends,
        // and its own response is what actually removes the leg.
        _rebuildTripItinerary(excludeSpotId: spotLeg.placeId);
      },
      child: GestureDetector(
        onTap: () {
          final place = _findPlace(spotLeg.placeId) ?? _placeFromLeg(spotLeg);
          if (place == null) return;
          _openSpotSheet(place, day: day, leg: spotLeg);
        },
        child: Opacity(opacity: done ? 0.62 : 1, child: cardContent),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 6.0),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 20,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  Align(
                    alignment: Alignment.center,
                    child: Container(width: 2, color: GoYo.line),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 32.0),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: done ? GoYo.tealDark : GoYo.navy,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: Center(
                        child: done
                            ? const Icon(Icons.check_rounded,
                                size: 12, color: Colors.white)
                            : Text(
                                '$spotNumber',
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: GoYo.teal,
                                ),
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(child: interactiveCard),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.mode == SavedPageMode.savedSpots) {
      return _buildSavedSpotsScaffold(context);
    }
    return Scaffold(
      backgroundColor: GoYo.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              child: Row(
                children: [
                  const Icon(Icons.route_rounded,
                      color: Color(0xFF17BBAE), size: 24),
                  const SizedBox(width: 10),
                  Text(
                    'Itinerary',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: GoYo.bg,
                      borderRadius: BorderRadius.circular(GoYoRadius.card),
                    ),
                    child: Text(
                      '${_savedPlaces.length} saved spots',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: GoYo.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: _buildItineraryTab()),
          ],
        ),
      ),
    );
  }

  /// Standalone saved-spots page, shown as an overlay from the Profile page
  /// (the bottom navigation stays visible underneath).
  Widget _buildSavedSpotsScaffold(BuildContext context) {
    return Container(
      color: GoYo.bg,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: widget.onBack ?? () => Navigator.pop(context),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: GoYo.card,
                        borderRadius: BorderRadius.circular(GoYoRadius.control),
                        border: Border.all(color: GoYo.line),
                        boxShadow: GoYo.softShadow,
                      ),
                      child: Icon(Icons.arrow_back_rounded,
                          color: GoYo.ink, size: 20),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Text(
                    'Saved spots',
                    style: GoYoType.title,
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(
                      color: GoYo.teal.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(GoYoRadius.card),
                    ),
                    child: Text(
                      '${_savedPlaces.length}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: GoYo.tealDark,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_savedPlaces.isNotEmpty)
                    GestureDetector(
                      key: _clearAllKey,
                      onTap: () => _confirmClearAll(context),
                      child: Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: GoYo.dangerTint,
                          borderRadius: BorderRadius.circular(GoYoRadius.control),
                        ),
                        child: Icon(Icons.delete_sweep_rounded,
                            color: GoYo.danger, size: 20),
                      ),
                    ),
                ],
              ),
            ),
            if (_savedPlaces.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: GoYo.card,
                    borderRadius: BorderRadius.circular(GoYoRadius.control),
                    border: Border.all(color: GoYo.line),
                    boxShadow: GoYo.softShadow,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded,
                          size: 18, color: GoYo.tealDark),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _savedSearchController,
                          onChanged: (value) =>
                              setState(() => _savedSearchQuery = value),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: GoYo.ink,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Search your saved spots…',
                            hintStyle: TextStyle(
                              fontSize: 13.5,
                              color: GoYo.textMuted,
                              fontWeight: FontWeight.w400,
                            ),
                            border: InputBorder.none,
                            isCollapsed: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 13),
                          ),
                        ),
                      ),
                      if (_savedSearchQuery.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _savedSearchController.clear();
                            setState(() => _savedSearchQuery = '');
                          },
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: GoYo.bg,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.close_rounded,
                                size: 15, color: GoYo.ink),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (_savedPlaces.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      // "With these spots": pre-select everything saved so
                      // the planner starts ready to generate.
                      setState(() {
                        _selectedItineraryPlaceIds
                          ..clear()
                          ..addAll(_savedPlaces.map((p) => p.id));
                      });
                      widget.onPlanTrip?.call();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: GoYo.teal,
                      foregroundColor: GoYo.navy,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(GoYoRadius.control)),
                    ),
                    icon: const Icon(Icons.route_rounded, size: 19),
                    label: const Text(
                      'Plan a trip with these spots',
                      style:
                          TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                    ),
                  ),
                ),
              ),
            Expanded(child: _buildSavedGrid()),
          ],
        ),
      ),
    );
  }

  /// Irreversible, so the question and its consequence stay — but as the
  /// card's header rather than a sheet. "Keep them" was only ever a way to
  /// dismiss, which the backdrop already does.
  void _confirmClearAll(BuildContext context) {
    ActionPopover.show(
      context: context,
      anchorKey: _clearAllKey,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Clear all saved spots?', style: GoYoType.heading),
          const SizedBox(height: 4),
          Text(
            'This removes every place from your saved list. You can always '
            'save them again from the map.',
            style: GoYoType.caption,
          ),
        ],
      ),
      actions: [
        PopoverAction(
          icon: Icons.delete_sweep_rounded,
          label: 'Clear all',
          destructive: true,
          onSelected: _clearAllSaved,
        ),
      ],
    );
  }

  void _moveLegToDay(ItineraryLeg spotLeg, int fromDayIdx, int toDayIdx) {
    if (_builtPlan == null) return;
    if (fromDayIdx == toDayIdx) return;

    final fromDay = _builtPlan!.days[fromDayIdx];
    final fromLegs = List<ItineraryLeg>.from(fromDay.legs);
    fromLegs.removeWhere((l) => l.type == 'spot' && l.placeId == spotLeg.placeId);

    final toDay = _builtPlan!.days[toDayIdx];
    final toLegs = List<ItineraryLeg>.from(toDay.legs);
    if (toLegs.isNotEmpty && toLegs.last.type == 'stay') {
      toLegs.insert(toLegs.length - 1, spotLeg);
    } else {
      toLegs.add(spotLeg);
    }

    final newDays = <ItineraryDay>[];
    for (int d = 0; d < _builtPlan!.days.length; d++) {
      if (d == fromDayIdx) {
        newDays.add(ItineraryDay(dayIndex: fromDay.dayIndex, date: fromDay.date, legs: fromLegs));
      } else if (d == toDayIdx) {
        newDays.add(ItineraryDay(dayIndex: toDay.dayIndex, date: toDay.date, legs: toLegs));
      } else {
        newDays.add(_builtPlan!.days[d]);
      }
    }

    // No payload bookkeeping needed here -- _buildV2RebuildPayload reads
    // the on-screen spot order straight off _builtPlan at rebuild time
    // (see its doc comment), so setting it below is enough to carry this
    // move into the rebuild call scheduled just after.
    setState(() {
      // copyWith, not a fresh ItineraryPlan: the constructor defaults
      // schemaVersion to 1, which would make the next rebuild treat this
      // v2 trip as legacy and take its area from global state.
      _builtPlan = _builtPlan!.copyWith(days: newDays);
      _hasUnsavedReorder = true;
    });

    Future.delayed(const Duration(milliseconds: 100), () {
      if (mounted) _rebuildTripItinerary();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Moved "${spotLeg.name}" to Day ${toDayIdx + 1}')),
    );
  }
}

/// The schedule padding [ItineraryLeg.buffers] folds into a spot's arrival
/// time, shown as a small "+Nm" indicator on its timeline card. Tapping it
/// opens a quiet popover naming what actually ate the minutes -- rather than
/// permanently expanding the breakdown on every card that has one.
///
/// The traffic figure is always labelled an estimate: GoYo has no live
/// traffic feed, and the UI must never imply it does (see
/// backend/itinerary/scheduling.py's module docstring).
class _BufferChip extends StatefulWidget {
  final Map<String, int> buffers;
  const _BufferChip({required this.buffers});

  @override
  State<_BufferChip> createState() => _BufferChipState();
}

class _BufferChipState extends State<_BufferChip> {
  final GlobalKey _key = GlobalKey();

  static const _labels = {
    'traffic': 'traffic (estimate)',
    'parking': 'finding parking',
    'walk': 'walk from parking',
    'queue': 'queue to get in',
  };

  @override
  Widget build(BuildContext context) {
    final total = widget.buffers.values.fold<int>(0, (a, b) => a + b);
    if (total <= 0) return const SizedBox.shrink();

    return GestureDetector(
      key: _key,
      behavior: HitTestBehavior.opaque,
      onTap: () => ActionPopover.show(
        context: context,
        anchorKey: _key,
        actions: const [],
        header: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$total extra minutes', style: GoYoType.heading),
            const SizedBox(height: 6),
            for (final entry in widget.buffers.entries)
              if (entry.value > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    '${entry.value} min · ${_labels[entry.key] ?? entry.key}',
                    style: GoYoType.caption,
                  ),
                ),
          ],
        ),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: GoYo.bg,
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
          border: Border.all(color: GoYo.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.more_time_rounded, size: 11, color: GoYo.textMuted),
            const SizedBox(width: 3),
            Text(
              '+${total}m',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: GoYo.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The line on an open-time block: "1:32 pm * 2h 24m free to explore".
///
/// The old wording ended "-- spontaneous discovery", which did not fit the
/// row and arrived on the device as "spontaneo...". A sentence that stops
/// mid-word reads as a glitch rather than as a flourish, so this says the
/// same thing in words that fit.
String freeTimeLabel(String timeText, int? minutes) {
  final length = minutes == null ? null : compactDuration(minutes);
  const dot = '\u00b7';
  return length == null
      ? '$timeText $dot free to explore'
      : '$timeText $dot $length free to explore';
}

/// Where each of a day's non-travel legs belongs on the timeline.
///
/// Meals, breaks and free time hang off the stop they follow. Anything before
/// the FIRST stop has no stop to hang off, and used to land in a bucket keyed
/// -1 that no render path ever visited -- so on a day with no stops at all
/// (an area with no approved places yet) the plan showed "START FROM 9:00 am"
/// and then nothing until an "Open time" block in the afternoon, with the
/// morning's free time and the whole lunch silently dropped. `leading` is
/// where those go.
class DayLegLayout {
  /// Before the first stop, in the order they happen.
  final List<ItineraryLeg> leading;

  /// Spot index -> the legs that follow it, in the order they happen. Order
  /// matters: a break at a stop comes before the meal after it, and the
  /// engine already emits them that way.
  final Map<int, List<ItineraryLeg>> afterSpot;

  /// The closing free block, and dinner, which both belong at the day's end
  /// rather than against any one stop.
  final ItineraryLeg? trailingFree;
  final ItineraryLeg? dinner;

  const DayLegLayout({
    required this.leading,
    required this.afterSpot,
    this.trailingFree,
    this.dinner,
  });
}

DayLegLayout layoutDayLegs(List<ItineraryLeg> legs) {
  final leading = <ItineraryLeg>[];
  final afterSpot = <int, List<ItineraryLeg>>{};
  ItineraryLeg? trailingFree;
  ItineraryLeg? dinner;
  var spotIndex = -1;

  for (final leg in legs) {
    if (leg.type == 'spot') {
      spotIndex++;
      continue;
    }
    // Travel and the base bookends are drawn by the timeline itself.
    if (leg.type != 'meal' && leg.type != 'break' && leg.type != 'free') {
      continue;
    }
    if (leg.type == 'meal' && leg.meal == 'dinner') {
      dinner = leg;
      continue;
    }
    if (leg.type == 'free' && spotIndex >= 0) {
      // The last free block after a stop closes the day.
      trailingFree = leg;
      continue;
    }
    if (spotIndex < 0) {
      leading.add(leg);
    } else {
      (afterSpot[spotIndex] ??= []).add(leg);
    }
  }

  return DayLegLayout(
    leading: leading,
    afterSpot: afterSpot,
    trailingFree: trailingFree,
    dinner: dinner,
  );
}

/// A visit length short enough to sit on a timeline card: "2h 15m", "45m".
///
/// The card packs an arrival chip, the duration and a buffer chip onto one
/// row, and the long form did not fit -- "2 hrs 15 mins" reached the device as
/// "2 hrs 15 mi...". A truncated duration is worse than a terse one, because
/// the reader cannot tell whether the missing characters mattered.
///
/// The long form is still used where there is room for it, in the trip
/// summary chips.
/// "1 meal", "2 meals" -- the summary chips read "1 meals" without this.
/// Top-level and pure so the pluralisation is testable on its own.
String countLabel(int count, String noun) =>
    '$count $noun${count == 1 ? '' : 's'}';

/// Minutes from the day's first arrival to its last departure -- what a clock
/// on the wall would show.
///
/// Summing the legs instead read "Full day · 7h 32m" for a day running 9:00am
/// to 5:58pm, because the per-stop buffers (the "+27m" on each card) sit
/// BETWEEN legs and belong to none of them. The label says "full day", so it
/// should agree with the times printed at the top and bottom of that day.
///
/// Returns 0 rather than guessing when either end is missing or unparseable.
int dayWallClockMinutes(List<ItineraryLeg> legs) {
  int? first;
  int? last;
  for (final leg in legs) {
    final arrival = hhmmToMinutes(leg.arrivalTime);
    final departure = hhmmToMinutes(leg.departureTime);
    for (final value in [arrival, departure]) {
      if (value == null) continue;
      if (first == null || value < first) first = value;
      if (last == null || value > last) last = value;
    }
  }
  if (first == null || last == null) return 0;
  return last - first;
}

/// "09:39" or "9:39" -> minutes since midnight. Null for anything else --
/// these strings come off the wire and a malformed one must not throw.
int? hhmmToMinutes(String? value) {
  if (value == null) return null;
  final match = RegExp(r'^\s*(\d{1,2}):(\d{2})').firstMatch(value);
  if (match == null) return null;
  final hours = int.parse(match.group(1)!);
  final minutes = int.parse(match.group(2)!);
  if (hours > 23 || minutes > 59) return null;
  return hours * 60 + minutes;
}

String compactDuration(int? minutes) {
  // An unknown length is unknown. Printing a plausible one puts a number on
  // the card that nobody calculated.
  if (minutes == null) return '—';
  final hours = minutes ~/ 60;
  final mins = minutes % 60;
  if (hours == 0) return '${mins}m';
  if (mins == 0) return '${hours}h';
  return '${hours}h ${mins}m';
}

/// What a travel card says between two stops: "5.5 km * 10 min drive".
///
/// The distance used to exist only as prose inside the leg's `note`, so the
/// card had no number to read and printed the duration alone. Either figure
/// may be missing -- an older v1 leg, or a hop the router could not measure --
/// and the mode name alone is still a truthful chip.
String travelBadgeText({
  double? distanceKm,
  int? durationMinutes,
  required String modeName,
}) {
  final parts = [
    if (distanceKm != null) '${distanceKm.toStringAsFixed(1)} km',
    if (durationMinutes != null) '$durationMinutes min',
  ];
  if (parts.isEmpty) return modeName;
  return '${parts.join(' · ')} $modeName';
}

/// Whether a travel leg is short enough to walk instead.
///
/// The card used to print the word "walkable" on every leg that carried a
/// note, and on a v2 plan every leg does -- so a 5.5 km drive advertised
/// itself as walkable. It is only worth saying when the hop really is short
/// AND the traveller is not already on foot, where it would be noise.
bool isWalkableHop({double? distanceKm, String? mode}) {
  if (distanceKm == null || distanceKm > _walkableKm) return false;
  final m = (mode ?? '').toLowerCase();
  return m != 'walking' && m != 'walk' && m != 'foot';
}

/// Roughly fifteen minutes on foot -- far enough to be worth flagging, close
/// enough that the suggestion is realistic.
const double _walkableKm = 1.2;

/// Which base a rebuild should send as `start_location`, or null to send none.
///
/// [ItineraryGlobalState]'s stay fields are SEEDED with an Edinburgh
/// placeholder that only the wizard's location step ever replaces, so a
/// quick-built trip has never chosen one. Sending them regardless moved the
/// base of every rebuilt trip to Edinburgh whatever city it was in, and
/// recomputed the entire schedule around that — the same "silently rebuilds
/// somewhere else" failure the `area` field used to have.
///
/// So: a base the traveller actually chose wins; otherwise the trip's own
/// stored payload supplies one; otherwise null, and leaving the key out lets
/// the planner fall back to the area centre exactly as it did on the first
/// build.
Map<String, dynamic>? rebuildStartLocation({
  required bool stayIsSet,
  required double stayLat,
  required double stayLon,
  required String stayName,
  required Object? storedStartLocation,
}) {
  if (stayIsSet) {
    return {
      'lat': stayLat,
      'lon': stayLon,
      'name': stayName.isNotEmpty ? stayName : 'Base',
    };
  }
  if (storedStartLocation is Map) {
    return Map<String, dynamic>.from(storedStartLocation);
  }
  return null;
}

/// One trip date out of a stored itinerary payload, whichever engine wrote it.
///
/// Quick-build and every legacy record store v1's `start_datetime`/
/// `end_datetime` as full ISO timestamps; the rebuilt planner stores v2's
/// `start_date`/`end_date` as bare `YYYY-MM-DD`. Reading only the v1 keys left
/// a reopened v2 trip with no dates at all — and because the rebuild path
/// early-returns without them, Recalculate and drag-reorder both silently did
/// nothing until the traveller re-picked dates by hand.
///
/// Returns null rather than throwing: a payload that cannot give up a date is
/// a trip shown without one, never a screen that fails to open.
DateTime? tripDateFromPayload(
    Map<String, dynamic>? payload, String v1Key, String v2Key) {
  if (payload == null) return null;
  for (final key in [v1Key, v2Key]) {
    final raw = payload[key];
    if (raw is! String || raw.isEmpty) continue;
    // v1 carries a time component, v2 does not; splitting handles both.
    final parsed = DateTime.tryParse(raw.split('T')[0]);
    if (parsed != null) return parsed;
  }
  return null;
}
