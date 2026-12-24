import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/time_window.dart';
import 'place_model.dart';

class ItineraryGlobalState {
  static final ItineraryGlobalState instance = ItineraryGlobalState._internal();
  ItineraryGlobalState._internal();

  int currentTab = 0; // 0 for Saved, 1 for Itinerary

  DateTime? startDate;
  DateTime? endDate;
  TimeOfDay startTime = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay endTime = const TimeOfDay(hour: 18, minute: 0);
  // Empty, NOT a place name. This used to be seeded "Edinburgh Base", which
  // the wizard then displayed as the pre-filled accommodation for every trip
  // whatever the destination -- a fabricated place shown as if the traveller
  // had chosen it. What actually gets SENT when nothing is set is the chosen
  // area's centre (itinerary_wizard._baseLoc), so the screen was disagreeing
  // with the request. See `effectiveBaseName` below.
  final TextEditingController stayController = TextEditingController();
  double stayLat = 55.95;
  double stayLon = -3.20;
  // Whether the three fields above are the traveller's own choice or still
  // the placeholder they are seeded with. Only the wizard's location step
  // ever sets one, so a quick-built trip — which never opens the wizard —
  // would otherwise hand every rebuild a base in Edinburgh no matter where
  // the trip actually is. Anything building a request reads this before
  // trusting them; see saved_page's _buildV2RebuildPayload.
  bool stayIsSet = false;
  // Whether this session has already seeded `interests`/`travelNeeds` from
  // the traveller's standing travel preferences. Seeding is additive, and
  // the itinerary screen is torn down and rebuilt every time it closes, so
  // without this a preference the traveller deselected FOR THIS TRIP came
  // straight back the next time they opened the planner.
  bool travelPrefsSeeded = false;
  // Optional ending point — null means the trip ends back at the stay base.
  final TextEditingController endController = TextEditingController();
  double? endLat;
  double? endLon;
  // The area (city/region) the rebuilt planner discovers spots inside, via
  // its real OSM boundary — distinct from the stay/end points above, which
  // are exact addresses. null areaName means none chosen yet.
  String? areaName;
  String? areaOsmType;
  int? areaOsmId;
  List<double>? areaBbox; // [south, north, west, east]
  double? areaLat;
  double? areaLon;
  // How many approved GoYo places fall inside the area's boundary — 0 is
  // common while production has few approved places, so the wizard shows
  // and warns on it rather than treating it as an edge case.
  /// How many approved spots the area holds, or null when that has not been
  /// looked up. Nullable on purpose: a trip reloaded from its stored request
  /// knows WHICH area it used but not how many spots it had, and reporting
  /// that as 0 told the traveller their destination was empty when it holds
  /// twenty-five.
  int? areaSpotCount;
  String tripType = 'round_trip';
  String pace = 'relaxed';
  String travelMode = 'driving';
  // Personalisation collected by the builder.
  String budgetLevel = 'medium'; // low | medium | high
  final Set<String> interests = {};
  bool includeMeals = true;
  final Set<int> selectedItineraryPlaceIds = {};
  final Set<int> mustSeePlaceIds = {};
  // Spots the traveller wants the planner to leave out entirely. Mutually
  // exclusive with mustSeePlaceIds — the backend rejects an id in both.
  final Set<int> avoidPlaceIds = {};
  String itinerarySearchQuery = '';
  bool isBuildingItinerary = false;
  ItineraryPlan? builtPlan;
  Map<String, dynamic>? lastPayload;
  int selectedDayIndex = 0;
  bool hasUnsavedReorder = false;
  // Day-completion ticks for the current plan; synced to every stored record
  // of it (activeHistoryId, activeLocalSaveId).
  final Set<int> completedDays = {};
  // Per-stop "visited" ticks for the trip on screen ONLY, as
  // [spotCompletionKey]s. Device-local, kept per stored record of the trip
  // (see [tripRecordKeys]) so they survive restarts.
  final Set<String> completedSpots = {};
  // The trip's History record: a server id (positive) or a guest one
  // (negative, GuestStore).
  int? activeHistoryId;
  // The trip's copy under the Save button (LocalItineraryStore), if any.
  int? activeLocalSaveId;
  // Set while the trip is a saved copy of one somebody shared: the ref of that
  // one. A second save has to carry it too (LocalItineraryStore.save).
  String? activeSharedRef;
  // Bumped by every trip switch, so work started for one trip -- its
  // History save, a load of its ticks -- can tell the traveller moved on.
  int tripGeneration = 0;

  // The old device-wide set, keyed "dayIndex:placeId" with no trip in it: a
  // tick in one trip showed in every trip that visits the same place on the
  // same day number, and could complete that trip's day. It cannot be
  // attributed to a trip, so it is dropped rather than guessed.
  static const _legacySpotsPrefKey = 'itinerary_completed_spots';
  static const _spotsPrefKey = 'itinerary_completed_spots_by_trip';
  // Records whose ticks are kept, oldest dropped first. History holds 10 and
  // the Save button has no cap, so this is headroom, not a target.
  static const _maxTripsKept = 60;

  /// The store keys of every record the trip on screen lives in.
  List<String> get tripRecordKeys => [
        if (activeHistoryId != null) historyTripKey(activeHistoryId!),
        if (activeLocalSaveId != null) localTripKey(activeLocalSaveId!),
      ];

  /// Make another trip the one on screen: its records, its day ticks and,
  /// once loaded, its stop ticks. Every path that switches trips -- a fresh
  /// build, History, the Save list, the Home card -- comes through here.
  /// [completedSpots] seeds ticks carried over, as Edit trip does.
  Future<void> beginTrip({
    int? historyId,
    int? localSaveId,
    String? sharedRef,
    Iterable<int> completedDays = const [],
    Iterable<String> completedSpots = const [],
  }) {
    tripGeneration++;
    activeHistoryId = historyId;
    activeLocalSaveId = localSaveId;
    activeSharedRef = sharedRef;
    this.completedDays
      ..clear()
      ..addAll(completedDays);
    this.completedSpots
      ..clear()
      ..addAll(completedSpots);
    return loadCompletedSpots();
  }

  static Map<String, List<String>> _readSpotStore(SharedPreferences prefs) {
    final raw = prefs.getString(_spotsPrefKey);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries)
          if (e.value is List)
            e.key.toString(): [for (final v in e.value as List) v.toString()],
      };
    } catch (_) {
      return {};
    }
  }

  /// Read the stop ticks of the trip on screen in. A load that comes back
  /// after the traveller opened another trip is thrown away.
  Future<void> loadCompletedSpots() async {
    final generation = tripGeneration;
    final keys = tripRecordKeys;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_legacySpotsPrefKey)) {
      await prefs.remove(_legacySpotsPrefKey);
    }
    if (generation != tripGeneration) return;
    final store = _readSpotStore(prefs);
    for (final key in keys) {
      completedSpots.addAll(store[key] ?? const []);
    }
  }

  /// Write the stop ticks to every record of the trip on screen. Until the
  /// trip has one (its History save is still out, or failed offline) they
  /// live in memory only, as its day ticks do.
  Future<void> persistCompletedSpots() async {
    final keys = tripRecordKeys;
    if (keys.isEmpty) return;
    final ticks = completedSpots.toList();
    final prefs = await SharedPreferences.getInstance();
    final store = _readSpotStore(prefs);
    for (final key in keys) {
      // Merged, not replaced: a stop is never unticked, and a mark made
      // before this trip's load came back holds only itself in memory.
      final merged = {...?store.remove(key), ...ticks};
      // Re-inserted last, so the trip touched most recently is kept longest.
      if (merged.isNotEmpty) store[key] = merged.toList();
    }
    while (store.length > _maxTripsKept) {
      store.remove(store.keys.first);
    }
    await prefs.setString(_spotsPrefKey, jsonEncode(store));
  }

  /// Drop the stored ticks of deleted records ([which] picks their keys).
  Future<void> forgetTripMarks(bool Function(String key) which) async {
    final prefs = await SharedPreferences.getInstance();
    final store = _readSpotStore(prefs)..removeWhere((key, _) => which(key));
    await prefs.setString(_spotsPrefKey, jsonEncode(store));
  }

  bool isSpotDone(ItineraryDay day, ItineraryLeg leg) =>
      completedSpots.contains(spotCompletionKey(day, leg));

  /// Tick [leg] of [day] in the trip on screen and save it. Returns whether
  /// every stop of that day is now ticked.
  bool markSpotDone(ItineraryDay day, ItineraryLeg leg) {
    completedSpots.add(spotCompletionKey(day, leg));
    unawaited(persistCompletedSpots());
    return day.legs
        .where((l) => l.type == 'spot')
        .every((l) => isSpotDone(day, l));
  }
  // Quick build inputs.
  final TextEditingController quickLocationController = TextEditingController();
  // Questionnaire preferences (normal itinerary creation wizard).
  String party = 'solo'; // solo | couple | family | group
  final Set<String> travelNeeds = {}; // mobility / dietary flags
  final Set<String> environments = {}; // outdoors | city | beach | historical
  String accommodation = 'hotel'; // hotel | hostel | rental | lodge
  bool structured = false; // false = flexible (70/30 split), true = rigid
  // Per-day plan data (index = day number - 1, sized to the selected dates):
  // each day gets its own touring window and start/end locations. A null
  // location means "use the base".
  final List<TimeOfDay> dayStartTimes = [];
  final List<TimeOfDay> dayEndTimes = [];
  final List<Map<String, dynamic>?> dayStartLocs = [];
  final List<Map<String, dynamic>?> dayEndLocs = [];

  void clear() {
    currentTab = 0;
    startDate = null;
    endDate = null;
    startTime = const TimeOfDay(hour: 9, minute: 0);
    endTime = const TimeOfDay(hour: 18, minute: 0);
    stayController.text = '';
    stayLat = 55.95;
    stayLon = -3.20;
    stayIsSet = false;
    travelPrefsSeeded = false;
    endController.text = '';
    endLat = null;
    endLon = null;
    areaName = null;
    areaOsmType = null;
    areaOsmId = null;
    areaBbox = null;
    areaLat = null;
    areaLon = null;
    areaSpotCount = null;
    tripType = 'round_trip';
    pace = 'relaxed';
    travelMode = 'driving';
    budgetLevel = 'medium';
    interests.clear();
    includeMeals = true;
    selectedItineraryPlaceIds.clear();
    mustSeePlaceIds.clear();
    avoidPlaceIds.clear();
    itinerarySearchQuery = '';
    isBuildingItinerary = false;
    builtPlan = null;
    lastPayload = null;
    selectedDayIndex = 0;
    hasUnsavedReorder = false;
    completedDays.clear();
    // Memory only: the ticks stay with their trips on this device, as the
    // trips do. (Saving here used to empty the one device-wide set.)
    completedSpots.clear();
    activeHistoryId = null;
    activeLocalSaveId = null;
    activeSharedRef = null;
    tripGeneration++;
    quickLocationController.text = '';
    party = 'solo';
    travelNeeds.clear();
    environments.clear();
    accommodation = 'hotel';
    structured = false;
    dayStartTimes.clear();
    dayEndTimes.clear();
    dayStartLocs.clear();
    dayEndLocs.clear();
  }
}


/// Store keys for a trip's records: History (server ids positive, guest ones
/// negative) and the Save button's device copy, whose negative ids are a
/// separate sequence and so get their own prefix.
String historyTripKey(int id) => 'history:$id';
String localTripKey(int id) => 'local:$id';
bool isLocalTripKey(String key) => key.startsWith('local:');
bool isGuestHistoryKey(String key) => key.startsWith('history:-');
bool isServerHistoryKey(String key) =>
    key.startsWith('history:') && !isGuestHistoryKey(key);

/// One stop of one day, within whichever trip is on screen.
///
/// The place id (the name for a placeless leg) keeps the tick on its stop
/// when the day is reordered. The same place twice on one day is two stops,
/// so a repeat carries its ordinal: "0:45", then "0:45#1".
String spotCompletionKey(ItineraryDay day, ItineraryLeg leg) {
  String stop(ItineraryLeg l) => '${l.placeId ?? l.name}';
  final id = stop(leg);
  var repeat = 0;
  for (final l in day.legs) {
    if (identical(l, leg)) break;
    if (l.type == 'spot' && stop(l) == id) repeat++;
  }
  return repeat == 0 ? '${day.dayIndex}:$id' : '${day.dayIndex}:$id#$repeat';
}


/// What to show as the trip's base.
///
/// An unset base is not "nothing" and it is certainly not "Edinburgh Base" --
/// it is the chosen area, because that is exactly what the wizard sends when
/// the traveller has not named somewhere to stay
/// (itinerary_wizard._baseLoc). This keeps the screen and the request saying
/// the same thing.
String effectiveBaseName({
  required bool stayIsSet,
  required String stayName,
  required String? areaName,
}) {
  if (stayIsSet && stayName.trim().isNotEmpty) return stayName;
  return areaName ?? '';
}


/// Whether an area-search reply arrived too late to be useful.
///
/// The search is debounced and the reply is awaited, so a traveller can pick
/// a result before the request they typed comes back. Applying it then put
/// their own chosen area back in the results list, underneath the card
/// confirming they had chosen it.
///
/// The field holds the full name of whatever was chosen, so a reply whose
/// term no longer matches what is in the field is answering a question
/// nobody is asking any more.
bool isStaleAreaResponse(String requestedTerm, String currentFieldText) =>
    requestedTerm.trim() != currentFieldText.trim();


/// The short, human half of a place name, for the start and return cards.
///
/// Two things get stripped. The engine tags its two endpoints "(start)" and
/// "(end)" so they can be told apart on the map and in a saved plan, where
/// nothing else labels them -- but these cards already print START FROM and
/// RETURN TO above the name, so the tag arrives under a heading that says the
/// same thing.
///
/// And the name itself may be an administrative path. The guided wizard sends
/// the base as the chosen area, which is Nominatim's display_name, so the card
/// read "City of Edinburgh, Alba / Scotland, United Kingdom" truncated
/// mid-word. The first component is the part a person would say -- and for a
/// base someone typed themselves ("The Balmoral, 1 Princes Street") it is
/// still the half that identifies it.
String shortPlaceLabel(String name) {
  var text = name;
  for (final suffix in const [' (start)', ' (end)']) {
    if (text.endsWith(suffix)) {
      text = text.substring(0, text.length - suffix.length);
      break;
    }
  }
  final head = text.split(',').first.trim();
  return head.isEmpty ? text : head;
}

/// Whether the area search read [typed] as some other spelling.
///
/// Area search forgives typos now ("edinbrugh" finds Edinburgh), and Quick
/// Build takes the first answer with no picker -- so when the answer is not
/// simply what was typed, the traveller is told which place the trip is for.
/// What was typed appearing inside a longer official name ("City of
/// Edinburgh, Alba / Scotland") is not a correction, and neither is
/// punctuation or spacing.
bool areaNameWasCorrected(String typed, String resolved) {
  String words(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  final t = words(typed);
  return t.isNotEmpty && !words(resolved).contains(t);
}


/// The wizard's area answer, recovered from a stored request payload.
class RestoredArea {
  final String name;
  final String? osmType;
  final int? osmId;
  final List<double>? bbox;
  final double? lat;
  final double? lon;

  const RestoredArea({
    required this.name,
    this.osmType,
    this.osmId,
    this.bbox,
    this.lat,
    this.lon,
  });
}

/// Read the area back out of a plan's own request.
///
/// A trip survives an app restart because it is reloaded from history, but the
/// wizard's answers live only in memory -- so "Edit trip" offered
/// "Area to explore: Not chosen yet" for a trip plainly built for Edinburgh,
/// and it had to be picked again before the trip would regenerate. The stored
/// request already carries the area, so nothing new needs saving.
///
/// The centre is the area's own geocode point when the payload carries one.
/// Trips saved before it did carry only a bounding box, so for those the centre
/// is derived from it. That matters beyond display: without an area centre the
/// wizard has nothing to plan from and `_baseLoc` falls back to the stay
/// fields. The derived point is a last resort, not an equal -- for Edinburgh it
/// is in Colinton, 7 km out of town.
RestoredArea? areaFromPayload(Map<String, dynamic>? payload) {
  final raw = payload?['area'];
  if (raw is! Map) return null;
  final name = raw['name']?.toString().trim() ?? '';
  if (name.isEmpty) return null;

  // Nominatim order, the same the backend reads: south, north, west, east.
  final bbox = (raw['bbox'] as List?)
      ?.map((e) => e is num ? e.toDouble() : double.nan)
      .toList();
  final usable =
      bbox != null && bbox.length == 4 && !bbox.any((v) => v.isNaN);

  final lat = _coordinate(raw['lat'], 90);
  final lon = _coordinate(raw['lon'], 180);
  final hasCentre = lat != null && lon != null;

  return RestoredArea(
    name: name,
    osmType: raw['osm_type']?.toString(),
    osmId: (raw['osm_id'] as num?)?.toInt(),
    bbox: usable ? bbox : null,
    lat: hasCentre ? lat : (usable ? (bbox[0] + bbox[1]) / 2 : null),
    lon: hasCentre ? lon : (usable ? (bbox[2] + bbox[3]) / 2 : null),
  );
}

/// A finite number within ±[limit], or null.
double? _coordinate(Object? value, double limit) {
  if (value is! num) return null;
  final v = value.toDouble();
  return v.isFinite && v.abs() <= limit ? v : null;
}


/// What a trip is called in History.
///
/// The base used to name it, and the base used to be seeded "Edinburgh Base",
/// so every trip had one. With that fabrication removed a wizard trip fell
/// through to "My trip" -- less useful than the place name it used to carry.
/// The area is the honest fallback, and it is what quick build already uses.
String tripHistoryLabel({
  String? quickDestination,
  String stayName = '',
  String? areaName,
}) {
  final quick = quickDestination?.trim() ?? '';
  if (quick.isNotEmpty) return 'Quick build · ${shortPlaceLabel(quick)}';
  final stay = stayName.trim();
  if (stay.isNotEmpty) return 'Trip · ${shortPlaceLabel(stay)}';
  final area = areaName?.trim() ?? '';
  if (area.isNotEmpty) return 'Trip · ${shortPlaceLabel(area)}';
  return 'My trip';
}


/// Drop the answers that say where and when the last trip was.
///
/// For a copy of a trip somebody else shared, before [restoreTripAnswers]. What
/// they kept to themselves is missing from it, their stay above all, and
/// restoring only replaces what is there: the first edit would have planned
/// their trip around this traveller's last hotel.
void forgetTripAnswers() {
  final g = ItineraryGlobalState.instance;
  g.startDate = null;
  g.endDate = null;
  g.startTime = const TimeOfDay(hour: 9, minute: 0);
  g.endTime = const TimeOfDay(hour: 18, minute: 0);
  g.stayController.text = '';
  g.stayLat = 55.95;
  g.stayLon = -3.20;
  g.stayIsSet = false;
  g.endController.text = '';
  g.endLat = null;
  g.endLon = null;
  g.areaName = null;
  g.areaOsmType = null;
  g.areaOsmId = null;
  g.areaBbox = null;
  g.areaLat = null;
  g.areaLon = null;
  g.areaSpotCount = null;
  g.selectedItineraryPlaceIds.clear();
  g.mustSeePlaceIds.clear();
  g.avoidPlaceIds.clear();
  g.dayStartTimes.clear();
  g.dayEndTimes.clear();
  g.dayStartLocs.clear();
  g.dayEndLocs.clear();
}

/// Put a stored trip's own answers back into the global state.
///
/// Every path that reloads a trip must call this. There are two of them --
/// the Saved/History sheet and the Home screen's upcoming-trip card -- and
/// they were near-copies of each other that each restored the plan, the
/// payload and the dates. Neither restored the AREA, so "Edit trip" offered
/// "Area to explore: Not chosen yet" for a trip plainly built for Edinburgh,
/// and it had to be picked again before the trip would regenerate.
///
/// Fixing one copy left the other, which is why this lives in one place now.
/// Nothing extra is saved: it all comes back out of the request the plan was
/// built from.
void restoreTripAnswers(Map<String, dynamic>? payload) {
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

  final start = tripDateFromPayload(payload, 'start_datetime', 'start_date');
  final end = tripDateFromPayload(payload, 'end_datetime', 'end_date');
  if (start != null) g.startDate = start;
  if (end != null) g.endDate = end;

  final window = touringWindowFromPayload(payload);
  if (window != null) {
    g.startTime = window.start;
    g.endTime = window.end;
  }

  // Rebuilds send the global mode, so a reopened transit trip left on the
  // 'driving' default was re-planned by car the first time it was edited.
  // Builds up to 48 saved "bus" for transit.
  final mode = payload?['travel_mode'];
  if (mode is String && mode.isNotEmpty) {
    g.travelMode = mode == 'bus' ? 'transit' : mode;
  }
}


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
