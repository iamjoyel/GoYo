import 'dart:convert';
import 'package:flutter/material.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/place_image.dart';
import 'widgets/soft.dart';
import 'models/place_model.dart';
import 'models/itinerary_state.dart';
import 'services/travel_prefs.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/proximity_alert_service.dart';
import 'services/guest_store.dart';
import 'services/saved_spots_store.dart';
import 'services/local_itinerary_store.dart';
import 'services/plurals.dart';
import 'itinerary_wizard.dart';
import 'itinerary_map_page.dart';
import 'explore_page.dart' show matchesTokenPrefixSearch;
import 'widgets/action_popover.dart';
import 'widgets/time_window.dart';
import 'widgets/trip_notes_popover.dart';
import 'widgets/place_sheet.dart';
import 'services/map_chooser.dart';
import 'services/load_state.dart';
import 'trips/share_trip_page.dart';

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

/// The itinerary's "Your trip" heading and its actions.
///
/// A `Row` of [Expanded] title plus fixed-width buttons made the title the only
/// thing that could give: on a 360 dp phone it read "Your…" while every button
/// kept its label (QA A-11). A `Wrap` puts the actions on their own line when
/// they do not fit beside the title instead, which holds at any text size.
class TripHeaderBar extends StatelessWidget {
  const TripHeaderBar({
    super.key,
    required this.hasNotes,
    required this.saved,
    required this.onNotes,
    required this.onSave,
    required this.onShare,
    required this.onEdit,
    required this.onFullMap,
    this.notesAnchorKey,
  });

  /// Whether the plan has anything to report (repairs, must-sees left out).
  final bool hasNotes;

  /// Whether this trip is already saved on the device.
  final bool saved;

  final VoidCallback onNotes;
  final VoidCallback onSave;
  final VoidCallback onShare;
  final VoidCallback onEdit;
  final VoidCallback onFullMap;

  /// Anchors the notes popover to its button.
  final Key? notesAnchorKey;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 4,
              height: 18,
              decoration: BoxDecoration(
                color: GoYo.verdigris,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'Your trip',
              style: GoYoType.heading,
            ),
          ],
        ),
        // A Wrap as well: at the largest text sizes four labelled buttons are
        // wider than a 360 dp phone's line on their own.
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (hasNotes)
              // Icon-only: the row has three other actions. It says what it
              // is to a screen reader like every other button here.
              _action(Icons.info_outline_rounded, 'Trip notes', onNotes,
                  showLabel: false, key: notesAnchorKey),
            _action(
              saved
                  ? Icons.bookmark_added_rounded
                  : Icons.bookmark_add_outlined,
              saved ? 'Saved' : 'Save',
              onSave,
              highlighted: saved,
            ),
            _action(Icons.send_rounded, 'Share', onShare),
            _action(Icons.edit_rounded, 'Edit', onEdit),
            _action(Icons.map_rounded, 'Full', onFullMap),
          ],
        ),
      ],
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap,
      {bool highlighted = false, bool showLabel = true, Key? key}) {
    return SoftPressable(
      key: key,
      onTap: onTap,
      selected: highlighted,
      semanticLabel: label,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.chip,
        pressed: s.pressed,
        selected: highlighted,
        lite: true,
        ring: s.focused ? GoYo.accent : null,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
            if (showLabel) ...[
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
}

/// The trip summary's notice that something the traveller named did not fit.
///
/// The chip here counted `spots_unscheduled` -- every place the planner
/// considered and passed over, a couple of dozen on a normal trip -- in
/// `Icons.error_outline_rounded`, and could not be opened (QA A-04).
/// [_missedMustSeeLines]'s own comment says why that number is not for
/// reading: it is the planner working. What a traveller can act on is the
/// places they asked for by name, which the trip notes already list with the
/// planner's reason for each. This counts those, and opens that.
class MissedMustSeesChip extends StatelessWidget {
  const MissedMustSeesChip({
    super.key,
    required this.count,
    required this.onTap,
  });

  /// Must-sees the plan could not fit. Nothing renders at zero.
  final int count;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final label = "${countLabel(count, 'must-see')} didn't fit";
    return SoftPressable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, s) => SoftPill(
        label: label,
        // The icon and tint of the note it opens, not an error's.
        icon: Icons.event_busy_rounded,
        tone: SoftTone.brass,
      ),
    );
  }
}

class _SavedPageState extends State<SavedPage> {
  /// Anchors the clear-all confirmation to the button that raises it.
  final GlobalKey _clearAllKey = GlobalKey();

  /// The saved spots on screen: [SavedSpotsStore.ids] looked up in
  /// [_placesById], approved only. Worked out again on every store change.
  List<PlaceModel> _savedPlaces = [];

  /// A mirror of [SavedSpotsStore.ids] for the spot sheet, which is handed
  /// this set by reference and fills or empties it at the tap. A copy made
  /// at open went stale the moment the store moved on.
  final Set<int> _savedIds = {};

  // Every place in the signed-in list by id, not just the saved ones: the
  // approved places plus this traveller's own pending spots. The itinerary's
  // legs carry no image, description or categories (the v2 planner does not
  // send them), so a spot card has to look the place up -- and the full list
  // is already fetched below and was being thrown away. Same pattern as
  // itinerary_map_page.dart's _placesById.
  final Map<int, PlaceModel> _placesById = {};

  /// True once [_placesById] holds a real list: an answer, or the copy
  /// ApiCache kept from one.
  bool _placesKnown = false;

  /// Standing travel preferences, or empty until they load. See
  /// [_seedFromTravelPreferences].
  TravelPrefs _travelPrefs = const TravelPrefs();

  /// The places request is out and nothing is on screen yet. Never set again
  /// once something is: a store change used to put the full-page spinner
  /// over the grid on every bookmark anywhere in the app.
  bool _isLoading = true;
  // The user's star ratings, shown/edited by the shared spot sheet.
  final Map<int, double> _userRatings = {};
  List<CategoryModel> _allCategories = [];
  String? _userEmail;
  // Device-local save id for the plan on screen (null = not saved locally).
  // Global, like the History id: the Home card opens trips too, and a copy
  // kept here outlived the trip it belonged to.
  int? get _localSaveId => ItineraryGlobalState.instance.activeLocalSaveId;
  set _localSaveId(int? val) =>
      ItineraryGlobalState.instance.activeLocalSaveId = val;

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
          data: goYoPickerTheme(context),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
    if (picked != null) {
      // showDateRangePicker is an await like any other; the page can be gone
      // by the time it returns.
      if (!mounted) return;
      setState(() {
        _startDate = picked.start;
        _endDate = picked.end;
      });
      if (_builtPlan != null) _rebuildTripItinerary();
    }
  }

  /// Looks across the whole list, not just the saved spots -- an itinerary
  /// spot the traveller never bookmarked still needs its photo and
  /// description when they tap it. The list also holds their own pending
  /// spots, but the lookups come from plan legs, which the planner fills
  /// with approved places only.
  PlaceModel? _findPlace(int? placeId) {
    if (placeId == null) return null;
    return _placesById[placeId];
  }

  /// Say something went wrong, rather than leaving the screen unchanged.
  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// One per card, so the maps chooser unfolds from the Navigate that was
  /// pressed. Kept rather than made per build: a new GlobalKey each build
  /// would rebuild the button from scratch every time the grid redraws.
  final _navigateKeys = <int, GlobalKey>{};

  Future<void> _launchNavigation(PlaceModel place, GlobalKey anchorKey) async {
    // Was: `if (await canLaunchUrl(url)) launchUrl(...)` and nothing else --
    // so when canLaunchUrl answered false from an undeclared <queries> intent,
    // the Navigate button did nothing and said nothing. See openInMaps.
    final result = await chooseAndNavigate(
      context,
      place.latitude,
      place.longitude,
      title: place.placeName,
      anchorKey: anchorKey,
      onChosen: (app) => _snack('Opening $app…'),
    );
    if (result is MapFailed) _snack('Could not open Maps');
  }

  /// THE one spot popup: the shared Explore sheet (image, rating, save,
  /// photos, server-verified slide-to-complete, navigate). When opened from
  /// a timeline spot, [day]+[leg] link a successful completion back to the
  /// itinerary strike.
  void _openSpotSheet(PlaceModel place, {ItineraryDay? day, ItineraryLeg? leg}) {
    // Only a check-in made in THIS sheet ticks the stop. The account-wide set
    // also holds places checked in on earlier trips, and onChanged fires for
    // a save or a rating too -- so bookmarking such a place here struck it.
    final checkedInBefore =
        ProgressSync.instance.completedPlaceIds.contains(place.id);
    showPlaceSheet(
      context,
      place,
      PlaceSheetDeps.standalone(
        context: context,
        userEmail: _userEmail ?? '',
        savedPlaceIds: _savedIds,
        userRatings: _userRatings,
        onChanged: () {
          if (day != null &&
              leg != null &&
              leg.placeId != null &&
              !checkedInBefore &&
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
      // A walking trip's long hops are timed by transit when the traveller
      // asked for no long walks; showing them as a drive would be wrong.
      case 'transit':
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
      case 'transit':
        return 'transit';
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
      } else if (areaNameWasCorrected(location, areaName)) {
        // Area search forgives typos and Quick Build has no picker, so say
        // which place "edinbrugh" became. (The empty-area warning above
        // already names it.)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('Building your trip for ${shortPlaceLabel(areaName)}.')));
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
      // (both come through SavedSpotsStore), so no separate guest/account branch is
      // needed here the way the old payload's saved_place_ids/email pair
      // needed one.
      final savedIds = _savedPlaces.map((p) => p.id).toList();

      final payload = {
        'area': {
          'name': areaName,
          'osm_type': area['osm_type'],
          'osm_id': area['osm_id'],
          'bbox': area['bbox'],
          // The search result's own point for the area. Quick build sets no
          // base, so this is where every day starts -- without it the planner
          // used the bbox midpoint, 7 km outside Edinburgh.
          'lat': ?(area['lat'] as num?)?.toDouble(),
          'lon': ?(area['lon'] as num?)?.toDouble(),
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
        // Trip planning talks to OSRM, Overpass and Nominatim before it
        // answers, so it gets the longer deadline -- but it gets one.
        timeout: http.kSlowRequestTimeout,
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

        // A new trip: no record yet, nothing ticked.
        ItineraryGlobalState.instance.beginTrip();
        setState(() {
          _builtPlan = plan;
          _lastPayload = payload;
          // Quick build never told the wizard where it went, so opening
          // "Edit trip" straight after one offered "Area to explore: Not
          // chosen yet" -- the same gap the two reload paths had. The
          // payload holds it either way.
          restoreTripAnswers(payload);
          _selectedDayIndex = 0;
          _hasUnsavedReorder = false;
          // Reflect the auto-picked spots in the manual selector too, so
          // Regenerate and reordering keep working on the same trip.
          _selectedItineraryPlaceIds
            ..clear()
            ..addAll(scheduledIds);
          _mustSeePlaceIds
            ..clear()
            ..addAll(savedScheduled);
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
            .showSnackBar(SnackBar(
                content: Text(LoadOutcome.failed(classifyError(e)).message)));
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

  /// Only spots the user personally marked visited count as done —
  /// completing a whole day does NOT strike its spots. Per trip: see
  /// spotCompletionKey.
  bool _isSpotDone(ItineraryDay day, ItineraryLeg leg) =>
      ItineraryGlobalState.instance.isSpotDone(day, leg);

  void _markSpotDone(ItineraryDay day, ItineraryLeg leg) {
    // Last spot marked — the whole day is done.
    final allDone = ItineraryGlobalState.instance.markSpotDone(day, leg);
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
    final generation = ItineraryGlobalState.instance.tripGeneration;

    if (_userEmail == null) {
      final rec = await GuestStore.addHistory(
        name: name,
        payload: _lastPayload ?? {},
        plan: _builtPlan!.toJson(),
        evictOldest: true,
      );
      if (rec != null) _adoptHistoryId(rec['id'] as int, generation);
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
      if (res.statusCode == 200) {
        _adoptHistoryId(jsonDecode(res.body)['id'] as int, generation);
        await ApiCache.instance.invalidate('/itineraries');
      }
    } catch (e) {
      debugPrint('Auto history save failed: $e');
    }
  }

  /// The History save of the trip that was on screen at [generation] came
  /// back with its record id. If the traveller has opened another trip since,
  /// that trip is not this record and must not take its id -- or its ticks.
  void _adoptHistoryId(int id, int generation) {
    final g = ItineraryGlobalState.instance;
    if (g.tripGeneration != generation) return;
    g.activeHistoryId = id;
    // Ticks made while the save was out had no record to go to until now.
    g.persistCompletedSpots();
    if (_completedDays.isNotEmpty) _syncCompletedDays();
    if (mounted) setState(() {});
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
        title: Text('Save itinerary',
            style: GoYoType.heading),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SoftField(
              controller: nameController,
              autofocus: true,
              hint: 'Itinerary name',
            ),
            const SizedBox(height: 8),
            Text(
              'Saved on this device — opens without internet.',
              style: GoYoType.caption,
            ),
          ],
        ),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx),
          ),
          SoftButton.primary(
            label: 'Save',
            compact: true,
            onPressed: () => Navigator.pop(ctx, nameController.text.trim()),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || _builtPlan == null) return;

    // The record holds the trip on screen now; only that trip adopts it.
    final generation = ItineraryGlobalState.instance.tripGeneration;
    final rec = await LocalItineraryStore.save(
      name: name,
      payload: _lastPayload ?? {},
      plan: _builtPlan!.toJson(),
      completedDays: _completedDays.toList(),
      sharedRef: ItineraryGlobalState.instance.activeSharedRef,
    );
    if (ItineraryGlobalState.instance.tripGeneration != generation) return;
    _localSaveId = rec['id'] as int;
    // The device copy starts with the ticks the trip already has.
    ItineraryGlobalState.instance.persistCompletedSpots();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Saved on this device — available offline.')));
  }

  void _shareTrip() {
    final plan = _builtPlan;
    if (plan == null) return;
    final email = _userEmail;
    if (email == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Sign in to share trips with friends')));
      return;
    }
    // The one the server takes: the first place everybody may see.
    final cover = plan.days
        .expand((day) => day.legs)
        .map((leg) => _placesById[leg.placeId])
        .where((place) => place?.status == 'approved')
        .firstOrNull;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShareTripPage(
          email: email,
          plan: plan,
          payload: _lastPayload,
          coverUrl: cover?.imageUrl,
        ),
      ),
    );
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
    // The wizard built a new trip: no record yet, nothing ticked -- except
    // after Edit trip, which is the same journey and keeps the stops already
    // visited (the old record keeps its own copy).
    if (built == true) {
      final g = ItineraryGlobalState.instance;
      g.beginTrip(completedSpots: edit ? g.completedSpots.toList() : const []);
    }
    if (built == true && mounted) {
      setState(() {});
      ProximityAlertService.instance.syncWithPlan();
      await _autoSaveToHistory();
    }
  }

  /// Quick build in a bottom sheet — same one-tap flow as before.
  void _showQuickBuildSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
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
                    Icon(Icons.bolt_rounded,
                        size: GoYoIconSize.regular, color: GoYo.brassInk),
                    const SizedBox(width: 8),
                    Text('Quick build',
                        style: GoYoType.heading),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Nearest saved spots are picked automatically, topped up with the best-rated places nearby.',
                  style: GoYoType.caption.copyWith(height: 1.35),
                ),
                const SizedBox(height: 14),
                SoftSurface(
                  depth: GoYoDepth.inset,
                  edge: true,
                  radius: GoYoRadius.control,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Icon(Icons.travel_explore_rounded,
                          size: GoYoIconSize.regular, color: GoYo.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _quickLocationController,
                          onChanged: (_) => setSheet(() {}),
                          style: GoYoType.strongSmall,
                          decoration: InputDecoration(
                            hintText: 'Where to? e.g. Edinburgh',
                            hintStyle: GoYoType.subtle,
                            border: InputBorder.none,
                            isCollapsed: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 13),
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
                  child: SoftSurface(
                    depth: GoYoDepth.inset,
                    edge: true,
                    radius: GoYoRadius.control,
                    padding: const EdgeInsets.all(13),
                    child: Row(
                      children: [
                        Icon(Icons.calendar_month_rounded,
                            size: GoYoIconSize.small, color: GoYo.accent),
                        const SizedBox(width: 8),
                        Text(
                          _startDate != null && _endDate != null
                              ? _formatDateRange(_startDate, _endDate)
                              : 'Select dates',
                          style: GoYoType.strongSmall,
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
                SoftButton.primary(
                  label: 'Build my trip in one tap',
                  icon: Icons.bolt_rounded,
                  expand: true,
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
                ),
              ],
            ),
          ),
        ),
      )),
    );
  }

  /// Saved itineraries — device-local, opens offline.
  Future<void> _showSavedSheet() async {
    final records = await LocalItineraryStore.list();
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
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
                        size: GoYoIconSize.regular, color: GoYo.accent),
                    const SizedBox(width: 8),
                    Text('Saved itineraries',
                        style: GoYoType.heading),
                    const SizedBox(width: 8),
                    const SoftPill(label: 'offline', tone: SoftTone.accent),
                    const Spacer(),
                    if (records.isNotEmpty)
                      SoftButton.tertiary(
                        label: 'Clear all',
                        icon: Icons.delete_sweep_rounded,
                        danger: true,
                        compact: true,
                        onPressed: () async {
                          await LocalItineraryStore.clear();
                          await ItineraryGlobalState.instance
                              .forgetTripMarks(isLocalTripKey);
                          setSheetState(() => records.clear());
                          // Global now, so even with this page gone.
                          _localSaveId = null;
                          if (mounted) setState(() {});
                        },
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
                        style: GoYoType.subtle.copyWith(height: 1.4),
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
                          // The open itinerary is the selected row: recessed
                          // and ringed, not only a greener border.
                          child: SoftSurface(
                            depth: GoYoDepth.inset,
                            lite: true,
                            selected: isActive,
                            radius: GoYoRadius.control,
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                const SoftIconTile(
                                    icon: Icons.offline_pin_rounded),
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
                                        style: GoYoType.strongSmall,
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
                                  tooltip: 'Delete saved itinerary',
                                  onPressed: () async {
                                    await LocalItineraryStore.delete(
                                        rec['id']);
                                    await ItineraryGlobalState.instance
                                        .forgetTripMarks((key) =>
                                            key ==
                                            localTripKey(rec['id'] as int));
                                    setSheetState(() =>
                                        records.removeAt(i));
                                    // Global now, so even with this page
                                    // gone.
                                    if (_localSaveId == rec['id']) {
                                      _localSaveId = null;
                                      if (mounted) setState(() {});
                                    }
                                  },
                                  icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: GoYoIconSize.regular,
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
      )),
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
    return SoftPressable(
      onTap: onTap,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: SoftSurface(
                depth: GoYoDepth.inset,
                lite: true,
                radius: GoYoRadius.chip,
                child: Icon(icon, size: GoYoIconSize.regular, color: iconColor),
              ),
            ),
            const SizedBox(height: 10),
            Text(title,
                style: GoYoType.strongSmall),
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
    return SoftPressable(
      onTap: onTap,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.control,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
            const SizedBox(width: 7),
            Text(label,
                style: GoYoType.strongSmall),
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
      child: SoftSurface(
        depth: GoYoDepth.inset,
        edge: true,
        radius: GoYoRadius.control,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            Icon(Icons.schedule_rounded, size: GoYoIconSize.small, color: GoYo.accent),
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
                      style: GoYoType.strongSmall),
                ],
              ),
            ),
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

    // This record's ids and day ticks; its stop ticks follow from prefs.
    final id = rec['id'] as int?;
    final ticksLoaded = ItineraryGlobalState.instance.beginTrip(
      historyId: fromLocal ? null : id,
      localSaveId: fromLocal ? id : null,
      sharedRef: rec['shared_ref'] as String?,
      completedDays: (rec['completed_days'] as List? ?? []).cast<int>(),
    );
    ticksLoaded.then((_) {
      if (mounted) setState(() {});
    });
    setState(() {
      _builtPlan = plan;
      _lastPayload = payload;
      _selectedDayIndex = 0;
      _hasUnsavedReorder = false;
      // The trip's own answers -- dates so rebuild/reorder keep working, and
      // the area and daily window so "Edit trip" shows what it was built
      // from. Shared with the Home screen's card, which restores the same
      // trip by a different route.
      if (rec['shared_ref'] != null) forgetTripAnswers();
      restoreTripAnswers(payload);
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
        // appears instantly; mutations below invalidate it. Encoded as Home
        // encodes it: a raw `@` was a second entry beside Home's `%40`.
        final cached = await ApiCache.instance.get(
          Uri.parse(
              '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(_userEmail!)}/itineraries'),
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
              .showSnackBar(SnackBar(
                content: Text(LoadOutcome.failed(classifyError(e)).message)));
        }
        return;
      }
    }
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: GoYo.floatSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet))),
      builder: (ctx) => SoftGround(floating: true, child: StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> deleteRecord(int id) async {
            if (id < 0) {
              await GuestStore.deleteHistory(id);
              await ItineraryGlobalState.instance
                  .forgetTripMarks((key) => key == historyTripKey(id));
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
                await ItineraryGlobalState.instance
                    .forgetTripMarks((key) => key == historyTripKey(id));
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
              // Guest History ids are the negative ones.
              await ItineraryGlobalState.instance
                  .forgetTripMarks(isGuestHistoryKey);
              setSheetState(() => records.clear());
              setState(() => _activeHistoryId = null);
              return;
            }
            try {
              final res = await http.delete(Uri.parse(
                  '${ApiConfig.baseUrl}/api/app/users/$_userEmail/itineraries'));
              if (res.statusCode == 200) {
                await ApiCache.instance.invalidate('/itineraries');
                // Server History ids are the positive ones.
                await ItineraryGlobalState.instance
                    .forgetTripMarks(isServerHistoryKey);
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
                          size: GoYoIconSize.regular, color: GoYo.accent),
                      const SizedBox(width: 8),
                      Text(
                        'Itinerary history',
                        style: GoYoType.heading,
                      ),
                      const SizedBox(width: 8),
                      SoftPill(label: '${records.length}/$maxCount'),
                      const Spacer(),
                      if (records.isNotEmpty)
                        SoftButton.tertiary(
                          label: 'Clear all',
                          icon: Icons.delete_sweep_rounded,
                          danger: true,
                          compact: true,
                          onPressed: clearAll,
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
                          style: GoYoType.subtle.copyWith(height: 1.4),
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
                            child: SoftSurface(
                              depth: GoYoDepth.inset,
                              lite: true,
                              selected: isActive,
                              radius: GoYoRadius.control,
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  const SoftIconTile(icon: Icons.route_rounded),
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
                                          style: GoYoType.strongSmall,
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
                                    tooltip: 'Delete from history',
                                    onPressed: () =>
                                        deleteRecord(rec['id']),
                                    icon: Icon(Icons.delete_outline_rounded,
                                        size: GoYoIconSize.regular, color: GoYo.danger),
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
      )),
    );
  }

  @override
  void initState() {
    super.initState();
    // Live updates: the grid and the itinerary picker follow the moment a
    // spot is saved or unsaved anywhere in the app -- from the store, which
    // already holds the change, not from a fresh /saved-places of our own.
    SavedSpotsStore.instance.addListener(_onSavedSpotsChanged);
    _loadSaved();
    _fetchCategories();
    // Per-spot "visited" marks survive restarts (device-local).
    ItineraryGlobalState.instance.loadCompletedSpots().then((_) {
      if (mounted) setState(() {});
    });
    _seedFromTravelPreferences();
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

  /// A bookmark anywhere, a load landing, or a refusal rolled back. Never the
  /// spinner: each bookmark used to refetch everything and put it over the
  /// grid until the answer came.
  void _onSavedSpotsChanged() {
    if (mounted) setState(_showSaved);
  }

  /// The store's IDs are a real answer for whoever is signed in here: right
  /// after sign-in it still holds the guest's until its first load.
  bool get _idsKnown {
    final store = SavedSpotsStore.instance;
    return store.status == SavedSpotsStatus.loaded &&
        store.isGuest == (_userEmail ?? '').isEmpty;
  }

  /// Works out [_savedPlaces] and the sheet's mirror from the store's IDs and
  /// the list. Call inside setState.
  void _showSaved() {
    final ids = SavedSpotsStore.instance.ids;
    _savedIds
      ..clear()
      ..addAll(ids);
    // The signed-in list carries the traveller's own pending spots; the saved
    // list and the trips built from it stay approved-only, as they were when
    // this read the guest list.
    _savedPlaces = _placesById.values
        .where((p) => ids.contains(p.id) && !p.isPending)
        .toList();
    // Spots start unselected — the user picks the ones they want. Drop
    // selections for places that are no longer saved, but only on a real
    // answer: the selections live on in ItineraryGlobalState, and an IDs set
    // not yet loaded would have dropped every one of them. A spot goes only
    // once the server has it unsaved too: dropped on the tap, a refused
    // unsave (or Clear all) brought the spot back unticked.
    if (!_idsKnown) return;
    final confirmed = SavedSpotsStore.instance.confirmedIds;
    bool gone(int id) => !ids.contains(id) && !confirmed.contains(id);
    _selectedItineraryPlaceIds.removeWhere(gone);
    _mustSeePlaceIds.removeWhere(gone);
  }

  /// The places body [_placesById] was last filled from.
  String? _placesBody;

  /// Puts a places body in [_placesById]. Call inside setState.
  ///
  /// The same body twice is skipped: an open paints the copy on disk, then
  /// get() hands back that same list from memory or a 304, and each decode
  /// of the whole list ran on the UI thread.
  void _applyPlaces(String body) {
    if (body == _placesBody) return;
    _placesBody = body;
    final List<dynamic> placesData = jsonDecode(body);
    _placesById
      ..clear()
      ..addEntries(placesData
          .map((e) => PlaceModel.fromJson(e))
          .map((p) => MapEntry(p.id, p)));
    _placesKnown = true;
    _showSaved();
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
    SavedSpotsStore.instance.removeListener(_onSavedSpotsChanged);
    _savedSearchController.dispose();
    super.dispose();
  }

  /// Saved IDs from [SavedSpotsStore], the list from ApiCache, ratings once.
  ///
  /// This fetched /saved-places itself (email unencoded) on every open and
  /// on every bookmark anywhere, and on a non-200, or no list, fell through
  /// to "No saved spots yet": a failed request shown as a fact about the
  /// traveller. The store paints its copy on disk at once and shares one
  /// request with Explore and Profile; the list paints from its own copy
  /// before the network is asked. [force] is the failure state's "Try
  /// again".
  Future<void> _loadSaved({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email');
      if (!mounted) return;
      setState(() {
        _userEmail = email;
        _showSaved();
      });
      // Try again always asks; an open takes an answer under half a minute
      // old, as Profile, which opened this page, usually has one.
      final storeLoad = SavedSpotsStore.instance
          .load(maxAge: force ? Duration.zero : SavedSpotsStore.fresh);
      if (email != null && !force) _fetchRatings(email);

      // Fetch all places — cached (shared with Explore/wizard) so revisits
      // of the itinerary tab don't re-download the whole list. It used to
      // leave the email off, so signed in it was a second copy of the list.
      if (!_placesKnown) {
        // The copy on disk first: an expired one sent get to the network
        // before it answered, and offline that was a spinner for 30 s over
        // a list the phone already had.
        final cached = await ApiCache.instance
            .peek(ApiConfig.placesUri(email).toString());
        if (cached != null && mounted && !_placesKnown) {
          setState(() {
            _applyPlaces(cached);
            _isLoading = false;
          });
        }
      }
      final placesBody = await ApiCache.instance.get(
        ApiConfig.placesUri(email),
        ttl: const Duration(minutes: 2),
        persist: true,
        force: force,
        onRefresh: (fresh) {
          if (mounted) setState(() => _applyPlaces(fresh));
        },
      );
      if (placesBody != null && mounted) {
        setState(() => _applyPlaces(placesBody));
      }
      await storeLoad;
    } catch (e) {
      debugPrint('Error fetching saved places: $e');
    } finally {
      // `finally` runs on the way out of an early return too, and this method
      // starts from initState while three un-timed GETs are in flight. SavedPage
      // is built and thrown away by the overlay stack in main.dart, so pressing
      // Back inside that window called setState on a defunct State -- a red
      // screen in debug, and in release a null check on a null value inside
      // State.setState, which is a crash.
      if (mounted && _isLoading) setState(() => _isLoading = false);
    }
  }

  /// The traveller's star ratings, for the shared spot sheet. Once per open:
  /// this went out again on every bookmark anywhere in the app.
  Future<void> _fetchRatings(String email) async {
    try {
      final res = await http.get(Uri.parse('${ApiConfig.baseUrl}/api/app/users/'
          '${Uri.encodeComponent(email)}/ratings'));
      if (res.statusCode != 200 || !mounted) return;
      _userRatings
        ..clear()
        ..addEntries([
          for (final r in jsonDecode(res.body) as List)
            MapEntry(r['place_id'] as int, (r['rating'] as num).toDouble()),
        ]);
    } catch (_) {}
  }

  /// Through the store, a guest's too: the grid empties at once and comes
  /// back if the server refuses.
  Future<void> _clearAllSaved() async {
    final outcome = await SavedSpotsStore.instance.clearAll();
    if (outcome.ok) return;
    // Anything but 200 used to fall out of the `if` and leave the spots on
    // screen with no explanation -- the same shape as the Navigate button
    // that did nothing: the app knew it had failed and kept it to itself.
    _snack("Couldn't clear your saved spots. Try again.");
  }

  /// Through the store, a guest's too: gone from the grid at once, back with
  /// a snack if the server refuses.
  Future<void> _unsavePlace(int placeId) async {
    final outcome = await SavedSpotsStore.instance.unsave(placeId);
    if (!outcome.ok) _snack("Couldn't remove that spot. Try again.");
  }

  /// Never "No saved spots yet" on a failure: that is a claim about the
  /// traveller, and the server was never heard from. Laid out like the
  /// empty state, so the two read as the same place saying different things.
  Widget _savedFailed() => Center(
        child: SoftEmptyState(
          icon: Icons.cloud_off_rounded,
          title: "Couldn't load your saved spots",
          message: 'Check your connection and try again.\n'
              'Nothing has been lost.',
          action: SoftButton.primary(
            label: 'Try again',
            icon: Icons.refresh_rounded,
            onPressed: () {
              setState(() => _isLoading = true);
              _loadSaved(force: true);
            },
          ),
        ),
      );

  Widget _buildSavedGrid() {
    if (_savedPlaces.isEmpty) {
      final store = SavedSpotsStore.instance;
      // Empty is an answer: the store's IDs for this traveller, and either
      // none of them or the list that shows none of them is still a place.
      final empty = _idsKnown && (store.ids.isEmpty || _placesKnown);
      if (!empty) {
        if (_isLoading) {
          return Center(
              child: CircularProgressIndicator(color: GoYo.accent));
        }
        // Done asking, and IDs to show with no list to show them from, or
        // no IDs at all and nothing on disk to stand in for them.
        if (_idsKnown || store.status == SavedSpotsStatus.failed) {
          return _savedFailed();
        }
        // The store's own request is still out.
        return Center(
            child: CircularProgressIndicator(color: GoYo.accent));
      }
      return Center(
        child: SoftEmptyState(
          icon: Icons.bookmark_border_rounded,
          tone: SoftTone.accent,
          title: 'No saved spots yet',
          message: 'Bookmark places on the map and\nthey will show up here.',
          action: SoftButton.primary(
            label: 'Browse the map',
            icon: Icons.explore_rounded,
            onPressed: widget.onBrowseMap,
          ),
        ),
      );
    }
    final visiblePlaces = _savedPlaces
        .where((p) => matchesTokenPrefixSearch(p, _savedSearchQuery))
        .toList();

    if (visiblePlaces.isEmpty) {
      return Center(
        child: SoftEmptyState(
          icon: Icons.search_off_rounded,
          title: 'No saved spots match "${_savedSearchQuery.trim()}".',
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 110),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
        // A touch taller than 0.68: the Navigate button is now a real 44px
        // target rather than a 34px strip.
        childAspectRatio: 0.63,
      ),
      itemCount: visiblePlaces.length,
      itemBuilder: (context, index) {
        return _buildPlaceCardGrid(visiblePlaces[index]);
      },
    );
  }

  Widget _buildPlaceCardGrid(PlaceModel place) {
    final navigateKey = _navigateKeys.putIfAbsent(place.id, GlobalKey.new);
    return SoftPressable(
      onTap: () => _openSpotSheet(place),
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        // The photo is clipped inside, so the card's shadow still shows.
        clipChild: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 5,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  place.imageUrl != null && place.imageUrl!.isNotEmpty
                      ? PlaceImage(
                          path: place.imageUrl,
                          size: ImageVariant.medium,
                        )
                      : Container(
                          color: GoYo.surfaceInset,
                          child: Icon( // ignore: soft-depth -- placeholder art in the photo slot
                              Icons.landscape_rounded,
                              color: GoYo.textMuted, size: 34),
                        ),
                  if (place.hasRating)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: GoYo.floatSurface.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(GoYoRadius.card),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.star_rounded,
                                color: GoYo.brass, size: GoYoIconSize.small),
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
                    child: SoftIconButton(
                      icon: Icons.bookmark_rounded,
                      tooltip: 'Remove from saved',
                      floating: true,
                      filled: true,
                      circle: true,
                      size: 36,
                      onPressed: () => _unsavePlace(place.id),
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
                    SoftButton.secondary(
                      key: navigateKey,
                      label: 'Navigate',
                      icon: Icons.navigation_rounded,
                      compact: true,
                      expand: true,
                      onPressed: () => _launchNavigation(place, navigateKey),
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

  /// The side padding that holds the itinerary to Home's 840 dp column on a
  /// tablet: 20 dp on a phone. Padding rather than a box, so the day tabs
  /// still scroll to the screen's edge. The sheets this page opens keep their
  /// own 20 dp; Material already caps their width.
  double get _gutter => GoYoLayout.sideGutterOf(context);

  Widget _buildItineraryTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 110),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Planner header: two ways to create + saved/history shortcuts ──
          Padding(
            padding: EdgeInsets.fromLTRB(_gutter, 4, _gutter, 0),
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
                    style: GoYoType.caption.copyWith(height: 1.35),
                  ),
                  const SizedBox(height: 14),
                ],
                Row(
                  children: [
                    Expanded(
                      child: _creationTile(
                        icon: Icons.bolt_rounded,
                        iconColor: GoYo.brass,
                        title: 'Quick build',
                        subtitle: 'Destination + dates',
                        onTap: _showQuickBuildSheet,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _creationTile(
                        icon: Icons.auto_awesome_rounded,
                        iconColor: GoYo.accent,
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
                      color: GoYo.verdigris.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: GoYo.accent),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Building your trip…',
                          style: GoYoType.strongSmall,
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
              padding: EdgeInsets.fromLTRB(_gutter, 16, _gutter, 10),
              child: TripHeaderBar(
                // Only when there is something to read. A plan with nothing
                // to report says nothing, which is the clean case and the
                // common one.
                hasNotes: _tripNotes().isNotEmpty,
                saved: _localSaveId != null,
                notesAnchorKey: _notesAnchorKey,
                onNotes: () => TripNotesPopover.show(
                  context: context,
                  notes: _tripNotes(),
                  anchorKey: _notesAnchorKey,
                ),
                onSave: _saveCurrentLocally,
                onShare: _shareTrip,
                onEdit: () => _openWizard(edit: true),
                // The map is the full-trip view now that the timeline itself
                // handles visits, travel legs and completion.
                onFullMap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ItineraryMapPage(
                        plan: _builtPlan!,
                        travelMode: tripTravelMode(
                            _builtPlan!.summary, _lastPayload),
                        userEmail: _userEmail ?? '',
                        completedPlaceIds:
                            ProgressSync.instance.completedPlaceIds,
                        completedDays: _completedDays,
                      ),
                    ),
                  );
                },
              ),
            ),
            if (_builtPlan!.warning != null)
              Padding(
                padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, 10),
                child: SoftNotice.warning(message: _builtPlan!.warning!),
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
              Padding(
                padding: EdgeInsets.fromLTRB(_gutter, 8, _gutter, 0),
                child: SoftSurface(
                  depth: GoYoDepth.inset,
                  lite: true,
                  radius: GoYoRadius.control,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: GoYo.accent),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Recalculating route times…',
                        style: GoYoType.strongSmall,
                      ),
                    ],
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(_gutter, 8, _gutter, 4),
              child: Text(
                'Hold & drag to reorder · swipe left to remove · drop on a day tab to move',
                style: GoYoType.caption,
              ),
            ),
            if (_builtPlan!.days.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Text('No route legs generated.',
                      style: GoYoType.subtle),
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
                          padding: EdgeInsets.fromLTRB(_gutter, 8, _gutter, 2),
                          child: Row(
                            children: [
                              Icon(Icons.place_rounded,
                                  size: GoYoIconSize.small, color: GoYo.verdigris),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  currentDay.theme!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoYoType.strong.copyWith(letterSpacing: 0.1),
                                ),
                              ),
                            ],
                          ),
                        ),
                      // v2-only: this day's own warnings (a stop that
                      // wouldn't fit, a meal with no room). Always empty on
                      // a v1 plan, so nothing renders here for one.
                      Padding(
                        padding: EdgeInsets.fromLTRB(_gutter, 6, _gutter, 4),
                        child: SoftPressable(
                          onTap: () => _toggleDayComplete(dayNum),
                          selected: isDayDone,
                          builder: (context, s) => SoftSurface(
                            radius: GoYoRadius.control,
                            pressed: s.pressed,
                            selected: isDayDone,
                            ring: s.focused ? GoYo.accent : null,
                            ringWidth: s.focused ? 2 : 1.5,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            child: Row(
                              children: [
                                Icon(
                                  isDayDone
                                      ? Icons.check_circle_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  size: GoYoIconSize.regular,
                                  color: isDayDone
                                      ? GoYo.accent
                                      : GoYo.textMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isDayDone
                                        ? 'Day $dayLabel completed — nice one!'
                                        : 'Mark day $dayLabel as complete',
                                    style: GoYoType.strongSmall.copyWith(color: isDayDone
                                          ? GoYo.accent
                                          : GoYo.ink),
                                  ),
                                ),
                                if (isDayDone)
                                  Text(
                                    'undo',
                                    style: GoYoType.caption
                                        .copyWith(fontWeight: FontWeight.w700),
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
                        // The row being dragged stands on the floating
                        // surface, so its card lifts off the timeline as a
                        // panel instead of the default grey Material slab.
                        proxyDecorator: (child, index, animation) =>
                            ScaleTransition(
                          scale: Tween<double>(
                                  begin: 1,
                                  end: GoYoMotion.calm(context) ? 1 : 1.02)
                              .animate(CurvedAnimation(
                                  parent: animation,
                                  curve: GoYoMotion.settleCurve)),
                          child: Material(
                            type: MaterialType.transparency,
                            child: SoftGround(floating: true, child: child),
                          ),
                        ),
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
            const SoftEmptyState(
              icon: Icons.auto_awesome_rounded,
              tone: SoftTone.accent,
              title: 'Ready to plan your trip?',
              message:
                  'Quick build gets you a trip in one tap.\nGenerate itinerary asks a few questions and tailors every day to you.',
            ),
          ],
        ],
      ),
    );
  }

  /// Builds the v2 rebuild-in-place payload for a manual edit on the plan
  /// already on screen — drag-reorder, cross-day move, or delete — none of
  /// which touch anything about the trip except which spots appear where.
  /// [rebuildTripFields] carries that on-screen order and the day each spot
  /// is on (skipping [excludeSpotId], when given, for a spot the caller is
  /// in the middle of removing), together with `respect_order: true` —
  /// that's how v2 learns "keep exactly these days" instead of
  /// re-clustering or re-scoring from scratch.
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
      'avoid_ids': stored?['avoid_ids'] ?? const [],
      'include_meals': _includeMeals,
      'free_time_ratio': stored?['free_time_ratio'] ?? 0.0,
      ...rebuildTripFields(
        days: _builtPlan?.days ?? const <ItineraryDay>[],
        stored: stored,
        excludeSpotId: excludeSpotId,
      ),
      'respect_order': true,
    };
  }

  /// Whether the trip on screen can be planned again, saying so if not. A saved
  /// copy of a shared trip can come without its area or dates. Every edit asks
  /// this before it moves or removes anything: what the planner never sees
  /// would be on the screen and nowhere else.
  bool _canRebuild() {
    if (_startDate != null &&
        _endDate != null &&
        (_lastPayload?['area'] is Map ||
            ItineraryGlobalState.instance.areaName != null)) {
      return true;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
          content: Text(
              'Choose the area and dates in Edit first, then try again.')));
    return false;
  }

  /// Rebuilds the trip on screen around its current spot order. [excludeSpotId],
  /// when given, drops that one spot from the order before asking v2 to
  /// replan — used by the swipe-to-delete handler, which (like every other
  /// manual edit here) doesn't touch `_builtPlan` locally and instead waits
  /// for this call's own response to reflect the change.
  Future<void> _rebuildTripItinerary({int? excludeSpotId}) async {
    if (_builtPlan == null || !_canRebuild()) return;
    // Swiping two spots off the timeline quickly used to fire two concurrent
    // plan requests built from different snapshots of state, and whichever
    // landed last won -- so the first deleted spot could reappear.
    if (_isBuildingItinerary) return;
    setState(() => _isBuildingItinerary = true);

    final payload = _buildV2RebuildPayload(excludeSpotId: excludeSpotId);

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
    if (!_canRebuild()) return;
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
        // The theme rides along: the rebuild sends day.theme back, so a day
        // rebuilt without it lost "Old Town" the moment a spot was dragged.
        newDays.add(ItineraryDay(
            dayIndex: currentDay.dayIndex, date: currentDay.date, legs: newLegs, theme: currentDay.theme));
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
      // Room for the tabs' shadows, which the list no longer clips.
      height: 64,
      child: ListView.separated(
        clipBehavior: Clip.none,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: _gutter),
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
              return SoftPressable(
                onTap: () => setState(() => _selectedDayIndex = index),
                selected: isSelected,
                builder: (context, s) => SoftSurface(
                  radius: GoYoRadius.control,
                  pressed: s.pressed,
                  selected: isSelected || isOver,
                  // A spot held over a tab thickens its ring, so the drop
                  // target is plain before the finger lets go.
                  ring: (isOver || s.focused) ? GoYo.accent : null,
                  ringWidth: (isOver || s.focused) ? 2 : 1.5,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_completedDays.contains(day.dayIndex)) ...[
                            Icon(
                              Icons.check_circle_rounded,
                              size: GoYoIconSize.small,
                              color: GoYo.accent,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            // day_index is 0-based on the wire; travellers
                            // count from one, and the engine's own repair
                            // notes already say "day 2 (2026-08-26)".
                            'Day ${day.dayIndex + 1}',
                            style: GoYoType.strongSmall.copyWith(
                                color: isSelected ? GoYo.accent : GoYo.ink),
                          ),
                        ],
                      ),
                      Text(
                        _formatDayTabDate(day.date),
                        style: GoYoType.caption
                            .copyWith(fontWeight: FontWeight.w600),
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
    return SoftPill(label: label, icon: icon);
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
    // NOT res.body. A Caddy 502 answers with a full HTML page, and returning
    // it put "<html><head><title>502 Bad Gateway</title>…" in a snackbar.
    return LoadOutcome.failed(classifyStatus(res.statusCode)).message;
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

  /// The same, for the summary's missed-must-sees chip, which opens the same
  /// notes from further down the card.
  final GlobalKey _missedChipKey = GlobalKey();

  List<TripNote> _tripNotes() {
    final plan = _builtPlan;
    if (plan == null) return const [];
    final capacity = plan.summary?['capacity_note'];
    // What the plan could and could not confirm about each need the traveller
    // stated (backend itinerary/needs.py). First, because a diet or access
    // need left unconfirmed is the one note they cannot afford to miss.
    final needs = plan.summary?['needs'];
    final needLines = [
      if (needs is List)
        for (final entry in needs)
          if (entry is Map && entry['note'] is String && (entry['note'] as String).isNotEmpty)
            entry['note'] as String,
    ];
    final dayWarnings = [
      for (final day in plan.days)
        if (day.warnings.isNotEmpty)
          TripNote(
            icon: Icons.info_outline_rounded,
            tint: GoYo.accent,
            title: 'Day ${day.dayIndex + 1}',
            lines: day.warnings,
          ),
    ];
    return [
      TripNote(
        icon: Icons.accessibility_new_rounded,
        tint: GoYo.brass,
        title: 'Your travel needs',
        lines: needLines,
      ),
      TripNote(
        icon: Icons.auto_fix_high_rounded,
        tint: GoYo.accent,
        title: 'Your plan was adjusted',
        lines: plan.repairs,
      ),
      TripNote(
        icon: Icons.event_busy_rounded,
        tint: GoYo.brass,
        title: "Couldn't fit your must-sees",
        lines: _missedMustSeeLines(),
      ),
      TripNote(
        icon: Icons.explore_off_rounded,
        tint: GoYo.accent,
        title: 'About this destination',
        lines: [if (capacity is String && capacity.isNotEmpty) capacity],
      ),
      ...dayWarnings,
    ].where((note) => note.lines.isNotEmpty).toList();
  }

  Widget _buildTripSummaryCard(Map<String, dynamic> summary) {
    final cost = summary['estimated_cost'] as Map<String, dynamic>?;
    // Only what is known: a copy of a shared trip comes without its totals, and
    // "0 km" is a claim.
    final travelMins = summary['total_travel_minutes'] as int?;
    final distance = summary['total_distance_km'];
    final spots = summary['spots_scheduled'] as int? ??
        [
          for (final day in _builtPlan?.days ?? const <ItineraryDay>[])
            ...day.legs.where((l) => l.type == 'spot'),
        ].length;
    // v2's summary carries only num_days, spots_scheduled, distance and
    // travel time -- no visiting total or meal count -- so every v2 trip read
    // "0 mins visiting" and lost the other chip. The plan itself knows both,
    // so count them from it and keep the summary's own figure when a v1 trip
    // supplies one.
    final visitMins =
        summary['total_visit_minutes'] as int? ?? _builtPlan?.visitMinutes ?? 0;
    final mealCount =
        summary['meals_included'] as int? ?? _builtPlan?.mealCount ?? 0;
    // Worked out once: it walks the plan's unscheduled list. Zero is the
    // common case and adds no chip -- an empty one would still take the Wrap's
    // 8 dp of spacing, and a run's worth of height if that tipped it over.
    final missedMustSees = _missedMustSeeLines().length;

    return Padding(
      padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, 10),
      child: SoftSurface(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.insights_rounded,
                    size: GoYoIconSize.small, color: GoYo.accent),
                const SizedBox(width: 6),
                Text(
                  'Trip summary',
                  style: GoYoType.strongSmall,
                ),
                const Spacer(),
                if (cost != null)
                  Text(
                    'est £${(cost['total'] as num? ?? 0).toStringAsFixed(0)} pp',
                    style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _summaryStatChip(Icons.place_rounded,
                    countLabel(spots, 'spot')),
                if (distance != null)
                  _summaryStatChip(Icons.route_rounded, '$distance km'),
                if (travelMins != null)
                  _summaryStatChip(Icons.schedule_rounded,
                      '${_formatDuration(travelMins)} travel'),
                _summaryStatChip(Icons.hourglass_bottom_rounded,
                    '${_formatDuration(visitMins)} visiting'),
                if (mealCount > 0)
                  _summaryStatChip(
                      Icons.restaurant_rounded, countLabel(mealCount, 'meal')),
                if (missedMustSees > 0)
                  MissedMustSeesChip(
                    key: _missedChipKey,
                    count: missedMustSees,
                    onTap: () => TripNotesPopover.show(
                      context: context,
                      notes: _tripNotes(),
                      anchorKey: _missedChipKey,
                    ),
                  ),
              ],
            ),
            if (cost != null) ...[
              const SizedBox(height: 8),
              Text(
                'Est. food £${(cost['food'] as num? ?? 0).toStringAsFixed(0)} · attractions £${(cost['attractions'] as num? ?? 0).toStringAsFixed(0)} · transport £${(cost['transport'] as num? ?? 0).toStringAsFixed(0)} — per person, rough guide.',
                style: GoYoType.caption,
              ),
            ],
            // A transit trip's times are the planner's estimate, not a
            // timetable -- said where the travel total is read.
            if (summary['travel_notice'] is String) ...[
              const SizedBox(height: 8),
              Row(
                key: const Key('trip-travel-notice'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.schedule_rounded,
                      size: GoYoIconSize.small, color: GoYo.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(summary['travel_notice'] as String,
                        style: GoYoType.caption),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The deliberately unplanned 30% of a flexible day.
  Widget _buildFreeTimeBadge(ItineraryLeg leg) {
    final timeStr = clock12(leg.arrivalTime);
    return Padding(
      padding: EdgeInsets.only(left: _gutter, right: _gutter, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: _railColour)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: SoftSurface(
              depth: GoYoDepth.inset,
              lite: true,
              color: _badgeTint(GoYo.verdigris),
              radius: GoYoRadius.pill,
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.explore_rounded, size: GoYoIconSize.small, color: GoYo.accent),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      freeTimeLabel(timeStr, leg.durationMinutes),
                      overflow: TextOverflow.ellipsis,
                      style: _badgeText,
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
    final timeStr = clock12(breakLeg.arrivalTime);
    final mins = breakLeg.durationMinutes;
    return Padding(
      padding: EdgeInsets.only(left: _gutter, right: _gutter, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: _railColour)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: SoftSurface(
              depth: GoYoDepth.inset,
              lite: true,
              radius: GoYoRadius.pill,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.local_cafe_rounded,
                      size: GoYoIconSize.small, color: GoYo.accent),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      // No place name: the break sits directly beneath the
                      // stop it belongs to, and including it ellipsised away
                      // the two values that matter -- "Break at Camera
                      // Obscura & World of Illusions · 12..." lost both the
                      // time and the length. (The meal badge keeps ITS name,
                      // because a meal venue is a different place.)
                      ['Break', ?timeStr, if (mins != null) '$mins min']
                          .join(' · '),
                      overflow: TextOverflow.ellipsis,
                      style: _badgeText,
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
    final timeStr = clock12(mealLeg.arrivalTime);
    final mins = mealLeg.durationMinutes;
    return Padding(
      padding: EdgeInsets.only(left: _gutter, right: _gutter, top: 2, bottom: 2),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: _railColour)),
          ),
          const SizedBox(width: 14),
          // Flexible bounds the pill to the leftover row width so a long meal
          // name ellipsizes instead of overflowing the timeline row.
          Flexible(
            child: SoftSurface(
              depth: GoYoDepth.inset,
              lite: true,
              color: _badgeTint(GoYo.brass),
              radius: GoYoRadius.pill,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    mealLeg.meal == 'dinner'
                        ? Icons.dinner_dining_rounded
                        : Icons.lunch_dining_rounded,
                    size: GoYoIconSize.small,
                    color: GoYo.brassInk,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      [
                        mealLeg.name ?? 'Meal',
                        ?timeStr,
                        if (mins != null) '$mins min',
                      ].join(' · '),
                      overflow: TextOverflow.ellipsis,
                      style: _badgeText,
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

  bool _askedForNoLongWalks() {
    final needs = _builtPlan?.summary?['needs'];
    return needs is List &&
        needs.any((entry) => entry is Map && entry['need'] == 'no long walks');
  }

  Widget _buildTimelineTravelBadge(ItineraryLeg travelLeg) {
    final mode = legTravelMode(travelLeg, _builtPlan?.summary, _lastPayload);
    final icon = getTravelIcon(mode);
    final modeName = formatTravelMode(mode).toLowerCase();
    final badgeText = travelBadgeText(
      distanceKm: travelLeg.distanceKm,
      durationMinutes: travelLeg.durationMinutes,
      modeName: modeName,
    );
    // Never suggest walking to someone who asked for no long walks: the
    // planner may have taken this very hop off foot to keep the day's walking
    // inside their limit.
    final walkable = !_askedForNoLongWalks() &&
        isWalkableHop(distanceKm: travelLeg.distanceKm, mode: mode);

    return Padding(
      padding: EdgeInsets.only(left: _gutter, right: _gutter, top: 2, bottom: 2),
      child: Row(
        children: [
          // Continue the timeline rail
          SizedBox(
            width: 20,
            height: 32,
            child: Center(child: Container(width: 2, color: _railColour)),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: SoftSurface(
            depth: GoYoDepth.inset,
            lite: true,
            radius: GoYoRadius.pill,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    badgeText,
                    overflow: TextOverflow.ellipsis,
                    style: _badgeText,
                  ),
                ),
                if (walkable) ...[
                  const SizedBox(width: 6),
                  Text(
                    'walkable',
                    style: GoYoType.caption.copyWith(
                        fontWeight: FontWeight.w800, color: GoYo.accent),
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

  Widget _buildTimelineStayCard(ItineraryLeg stayLeg, bool isStart, [int? totalDayMins]) {
    final timeStr =
        clock12(isStart ? stayLeg.departureTime : stayLeg.arrivalTime);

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

    // The day's bookends cannot be tapped, so they stay flat: on this screen
    // depth means "press me", and every stop between them is raised. The
    // accent wash marks the ends of the day; the navy gradient it replaces
    // sank into the dark theme's ground.
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 6, horizontal: _gutter),
      child: SoftSurface(
        depth: GoYoDepth.flat,
        color: Color.alphaBlend(
            GoYo.verdigris.withValues(alpha: 0.12), GoYo.ground),
        radius: GoYoRadius.card,
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            SoftIconTile(
              icon: isStart ? Icons.flag_rounded : Icons.night_shelter_rounded,
              size: 42,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isStart ? 'START FROM' : 'RETURN TO',
                    style: GoYoType.label,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    titleStr,
                    style: GoYoType.strong,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (timeStr != null) Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: GoYo.ctaFill,
                    borderRadius: BorderRadius.circular(GoYoRadius.pill),
                  ),
                  child: Text(
                    timeStr,
                    style: GoYoType.caption.copyWith(
                        fontWeight: FontWeight.w800, color: GoYo.onCta),
                  ),
                ),
                if (dayTotalStr != null) ...[
                  const SizedBox(height: 4),
                  Text(dayTotalStr, style: GoYoType.caption),
                ],
              ],
            ),
          ],
        ),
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
    final arrival = clock12(spotLeg.arrivalTime);
    final done = _isSpotDone(day, spotLeg);

    Widget cardContent(SoftPressState s) => SoftSurface(
      radius: GoYoRadius.card,
      pressed: s.pressed,
      ring: s.focused ? GoYo.accent : null,
      ringWidth: 2,
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(GoYoRadius.control),
            child: imageUrl != null && imageUrl.isNotEmpty
                ? PlaceImage(
                    path: imageUrl,
                    size: ImageVariant.thumb,
                    width: 78,
                    height: 78,
                  )
                : Container(
                    width: 78,
                    height: 78,
                    color: GoYo.surfaceInset,
                    child: Icon(Icons.landscape_rounded,
                        color: GoYo.textMuted, size: GoYoIconSize.large),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (arrival != null) ...[
                      SoftPill(label: arrival, tone: SoftTone.accent),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        durationStr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.caption
                            .copyWith(fontWeight: FontWeight.w600),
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
                    decorationColor: GoYo.accent,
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
                    style: GoYoType.caption
                        .copyWith(fontWeight: FontWeight.w600),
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
                          size: GoYoIconSize.small, color: GoYo.textMuted),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          spotLeg.reasons.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoYoType.caption,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (done) ...[
            Icon(Icons.check_circle_rounded, size: GoYoIconSize.regular, color: GoYo.accent),
            const SizedBox(width: 4),
          ],
          // The drag handle is an affordance, so it needs 3:1 to be seen.
          Icon(Icons.drag_indicator_rounded,
              size: GoYoIconSize.regular, color: GoYo.lineStrong),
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
        child: Icon(Icons.delete_rounded, color: GoYo.onDanger, size: GoYoIconSize.large),
      ),
      confirmDismiss: (_) async => _canRebuild(),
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
      child: SoftPressable(
        onTap: () {
          final place = _findPlace(spotLeg.placeId) ?? _placeFromLeg(spotLeg);
          if (place == null) return;
          _openSpotSheet(place, day: day, leg: spotLeg);
        },
        builder: (context, s) =>
            Opacity(opacity: done ? 0.62 : 1, child: cardContent(s)),
      ),
    );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter, vertical: 6.0),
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
                    child: Container(width: 2, color: _railColour),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 32.0),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: done ? GoYo.accent : GoYo.ctaFill,
                        shape: BoxShape.circle,
                        // The ring punches the dot out of the rail behind it,
                        // so it is the PAGE colour -- this row sits straight
                        // on the scaffold, not on a card.
                        border: Border.all(color: GoYo.ground, width: 2),
                      ),
                      child: Center(
                        child: done
                            ? Icon(Icons.check_rounded,
                                size: GoYoIconSize.small, color: GoYo.onCta)
                            : Text(
                                '$spotNumber',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: GoYo.onCta,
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
      backgroundColor: GoYo.ground,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(_gutter, 16, _gutter, 12),
              child: Row(
                children: [
                  Icon(Icons.route_rounded,
                      color: GoYo.accent, size: GoYoIconSize.large),
                  const SizedBox(width: 10),
                  Text(
                    'Itinerary',
                    style: GoYoType.title.copyWith(letterSpacing: -0.5),
                  ),
                  const Spacer(),
                  SoftPill(label: countLabel(_savedPlaces.length, 'saved spot')),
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
      color: GoYo.ground,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Row(
                children: [
                  SoftIconButton.back(onPressed: widget.onBack),
                  const SizedBox(width: 14),
                  Text(
                    'Saved spots',
                    style: GoYoType.title,
                  ),
                  const SizedBox(width: 10),
                  SoftPill(
                      label: '${_savedPlaces.length}', tone: SoftTone.accent),
                  const Spacer(),
                  if (_savedPlaces.isNotEmpty)
                    SoftIconButton(
                      key: _clearAllKey,
                      icon: Icons.delete_sweep_rounded,
                      tooltip: 'Clear all saved spots',
                      iconColor: GoYo.danger,
                      onPressed: () => _confirmClearAll(context),
                    ),
                ],
              ),
            ),
            if (_savedPlaces.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: SoftField(
                  controller: _savedSearchController,
                  hint: 'Search your saved spots…',
                  prefixIcon: Icons.search_rounded,
                  textInputAction: TextInputAction.search,
                  onChanged: (value) =>
                      setState(() => _savedSearchQuery = value),
                  suffix: _savedSearchQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _savedSearchController.clear();
                            setState(() => _savedSearchQuery = '');
                          },
                          icon: Icon(Icons.close_rounded,
                              size: GoYoIconSize.regular,
                              color: GoYo.textMuted),
                        ),
                ),
              ),
            if (_savedPlaces.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                child: SoftButton.primary(
                  label: 'Plan a trip with these spots',
                  icon: Icons.route_rounded,
                  expand: true,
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
    if (!_canRebuild()) return;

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
        newDays.add(ItineraryDay(
            dayIndex: fromDay.dayIndex, date: fromDay.date, legs: fromLegs, theme: fromDay.theme));
      } else if (d == toDayIdx) {
        newDays.add(ItineraryDay(
            dayIndex: toDay.dayIndex, date: toDay.date, legs: toLegs, theme: toDay.theme));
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

    return SoftPressable(
      key: _key,
      semanticLabel: '$total extra minutes in this arrival time',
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
      builder: (context, s) => SoftSurface(
        depth: GoYoDepth.inset,
        lite: true,
        radius: GoYoRadius.pill,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.more_time_rounded, size: GoYoIconSize.small, color: GoYo.textMuted),
            const SizedBox(width: 3),
            Text(
              '+${total}m',
              style: GoYoType.caption.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}

/// The timeline's rail. [GoYo.line] all but vanished on the soft ground, and
/// the rail is what says the cards along it are one day, in order.
Color get _railColour => GoYo.lineStrong.withValues(alpha: 0.4);

/// A timeline badge's fill: the recess, washed with [tint]. Opaque, so the
/// words on it are measured against one colour wherever the badge sits.
Color _badgeTint(Color tint) =>
    Color.alphaBlend(tint.withValues(alpha: 0.14), GoYo.surfaceInset);

/// The words on a timeline badge.
TextStyle get _badgeText =>
    GoYoType.caption.copyWith(fontWeight: FontWeight.w700, color: GoYo.ink);

/// The line on an open-time block: "1:32 pm * 2h 24m free to explore".
///
/// The old wording ended "-- spontaneous discovery", which did not fit the
/// row and arrived on the device as "spontaneo...". A sentence that stops
/// mid-word reads as a glitch rather than as a flourish, so this says the
/// same thing in words that fit.
String freeTimeLabel(String? timeText, int? minutes) {
  final length = minutes == null ? null : compactDuration(minutes);
  const dot = '\u00b7';
  final words = length == null ? 'free to explore' : '$length free to explore';
  return timeText == null
      ? '${words[0].toUpperCase()}${words.substring(1)}'
      : '$timeText $dot $words';
}

/// A leg's "HH:MM" as "9:05 am", or null when it has none. It used to answer
/// "10:00 am" then: a time nobody had planned.
String? clock12(String? time) {
  if (time == null || time.isEmpty) return null;
  final lower = time.toLowerCase();
  if (lower.contains('am') || lower.contains('pm')) return time;
  final parts = time.split(':');
  final hour = int.tryParse(parts[0]);
  final minute = parts.length < 2 ? null : int.tryParse(parts[1]);
  if (hour == null || minute == null) return time;
  return '${hour % 12 == 0 ? 12 : hour % 12}'
      ':${minute.toString().padLeft(2, '0')} ${hour >= 12 ? 'pm' : 'am'}';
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

/// A visit length short enough to sit on a timeline card: "2h 15m", "45m".
///
/// The card packs an arrival chip, the duration and a buffer chip onto one
/// row, and the long form did not fit -- "2 hrs 15 mins" reached the device as
/// "2 hrs 15 mi...". A truncated duration is worse than a terse one, because
/// the reader cannot tell whether the missing characters mattered.
///
/// The long form is still used where there is room for it, in the trip
/// summary chips.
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

/// The mode a travel leg was planned for: its own, else the trip's.
///
/// v2 legs carry no mode of their own, so every hop fell through to "Drive"
/// and a car icon -- a transit or walking trip labelled every hop a drive.
/// The trip's mode is on file in the plan's summary or the request it was
/// built from ([travelModeOnFile]). Null when nothing says, which the badge
/// still shows as it always has.
String? legTravelMode(ItineraryLeg leg, Map<String, dynamic>? summary,
    [Map<String, dynamic>? payload]) {
  if (leg.mode != null && leg.mode!.isNotEmpty) return leg.mode;
  return travelModeOnFile(summary, payload);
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

/// The part of an edit's rebuild request that says which trip is being
/// rebuilt: its spots in order, the day each one is on, each day's theme, and
/// the settings it was built with — minus [excludeSpotId], the one change.
///
/// Every piece was once missing, and each lost spots on its own (QA A-06).
/// Sent as a flat order, the planner re-sliced the spots into pace-sized days,
/// so removing one slid the first spot of every later day onto the day before.
/// A quick build stores no buffer, and the rebuild invented a 15-minute one
/// per stop, so full days overflowed. Without `mode`, the open-data spots a
/// quick build found were not in the pool to keep. And the themes went blank.
///
/// [stored] is the trip's own v2 request, or null for a legacy trip built by
/// the old engine, which keeps the 15-minute buffer it always had.
Map<String, dynamic> rebuildTripFields({
  required List<ItineraryDay> days,
  required Map<String, dynamic>? stored,
  int? excludeSpotId,
}) {
  final dayPlaceIds = [
    for (final day in days)
      [
        for (final leg in day.legs)
          if (leg.type == 'spot' && leg.placeId != null && leg.placeId != excludeSpotId)
            leg.placeId!,
      ],
  ];
  return {
    'must_see_ids': [for (final ids in dayPlaceIds) ...ids],
    'day_place_ids': dayPlaceIds,
    'day_themes': [for (final day in days) day.theme],
    'extra_buffer_minutes': ?(stored == null ? 15 : stored['extra_buffer_minutes']),
    'mode': ?stored?['mode'],
  };
}