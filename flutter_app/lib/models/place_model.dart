class CategoryModel {
  final int id;
  final String name;
  final String iconName;
  final int defaultSpendingMinutes;
  final int points;

  /// Does a spot in this category sprawl? Widens the check-in ring. Set per
  /// category on the server, so a rename cannot break the rule.
  ///
  /// **null means the server did not say.** A place list cached on disk
  /// before the field existed has no such key, which is not the same as
  /// false: see [OfflineVisitQueue.completionRadiusM], which falls back to
  /// category names for exactly that case.
  final bool? largeArea;

  CategoryModel({
    required this.id,
    required this.name,
    required this.iconName,
    this.defaultSpendingMinutes = 60,
    this.points = 10,
    this.largeArea,
  });

  factory CategoryModel.fromJson(Map<String, dynamic> json) {
    return CategoryModel(
      id: json['id'],
      name: json['name'],
      iconName: json['icon_name'],
      defaultSpendingMinutes: json['default_spending_minutes'] ?? 60,
      points: json['points'] ?? 10,
      // Only a real bool counts: a missing key stays unknown.
      largeArea: json['large_area'] is bool ? json['large_area'] as bool : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'icon_name': iconName,
      'default_spending_minutes': defaultSpendingMinutes,
      'points': points,
      // Written even when null, so a cache round-trip keeps "unknown"
      // unknown rather than quietly turning it into false.
      'large_area': largeArea,
    };
  }
}

/// Coordinate coercion for anything arriving from JSON.
///
/// `double.parse('NaN')` succeeds and a bad server payload can hand over
/// infinity, so the model layer is where that stops.
///
/// It used to substitute 0.0, which is a real place -- Null Island, in the
/// Gulf of Guinea. `isFinite` then passed it, so one bad row pinned a spot in
/// the Atlantic and dragged fit-all-spots bounds a thousand miles off. A
/// coordinate we could not read is absent, not zero, so callers can skip it.
double? _finite(Object? value) {
  final d = value is num ? value.toDouble() : null;
  return (d != null && d.isFinite) ? d : null;
}

/// Is this a coordinate we can put on a map?
///
/// Latitude and longitude stay non-null on the model -- 46 call sites read
/// them -- so an unreadable one still lands as 0.0. That is a real place,
/// Null Island in the Gulf of Guinea, and `isFinite` waves it through, which
/// is how one bad row used to pin a spot in the Atlantic and drag the
/// fit-all-spots bounds a thousand miles with it. Map code asks this instead.
bool _validCoords(double? lat, double? lon) =>
    lat != null && lon != null && lat.abs() <= 90 && lon.abs() <= 180 &&
    !(lat == 0.0 && lon == 0.0);

class PlaceModel {
  final int id;
  final double latitude;
  final double longitude;
  /// Whether [latitude]/[longitude] are a real point rather than the 0.0
  /// fallback an unreadable payload leaves behind. Map code must check this
  /// before pinning, fitting bounds or moving the camera -- see _validCoords.
  final bool hasValidLocation;
  final String placeName;
  final String? imageUrl;
  final String? description;
  final double rating;
  final int numRatings;
  final List<CategoryModel>? categories;

  /// Review workflow: 'approved' (public), 'pending' (awaiting admin,
  /// visible only to the submitter), 'rejected' (hidden).
  final String status;

  /// Entry cost, set by the admin: true = Paid, false = Free. Shown as a
  /// badge on the spot sheet.
  final bool isPaid;

  /// Opening hours (all optional). [openingTime]/[closingTime] are "HH:MM"
  /// 24-hour strings; [is24Hours] overrides them with "Open 24 hours".
  final String? openingTime;
  final String? closingTime;
  final bool is24Hours;

  /// Whether the spot has a Trailhead card. The sheet asks for trailheads
  /// only when this is on, so a spot without them costs no request. False
  /// when an older server leaves the field out.
  final bool trailheadsEnabled;

  PlaceModel({
    required this.id,
    required this.latitude,
    required this.longitude,
    this.hasValidLocation = true,
    required this.placeName,
    this.imageUrl,
    this.description,
    this.rating = 0.0,
    this.numRatings = 0,
    this.categories,
    this.status = 'approved',
    this.isPaid = false,
    this.openingTime,
    this.closingTime,
    this.is24Hours = false,
    this.trailheadsEnabled = false,
  });

  bool get isPending => status == 'pending';

  /// Whether anyone has rated this place. [numRatings] counts every rating,
  /// seeded or real, so zero means nobody has -- and the 0.0 in [rating] is
  /// then a placeholder, not a score. Never show it or judge by it.
  bool get hasRating => numRatings > 0;

  /// Whether this place passes a "[minRating] stars & up" filter. A place with
  /// no rating is not held to one: scoring it zero hid every new place from
  /// anyone who filtered.
  bool meetsMinRating(double minRating) =>
      minRating <= 0 || !hasRating || rating >= minRating;

  /// The human-readable opening-hours line for the spot sheet, or null when
  /// no hours are set (so the row can be hidden entirely).
  String? get hoursLabel {
    if (is24Hours) return 'Open 24 hours';
    final o = openingTime?.trim() ?? '';
    final c = closingTime?.trim() ?? '';
    if (o.isNotEmpty && c.isNotEmpty) return '$o – $c';
    if (o.isNotEmpty) return 'Opens $o';
    if (c.isNotEmpty) return 'Closes $c';
    return null;
  }

  factory PlaceModel.fromJson(Map<String, dynamic> json) {
    return PlaceModel(
      id: json['id'] ?? 0,
      // Non-finite coordinates are coerced, never carried. A single NaN here
      // propagates: LatLngBounds.fromPoints turns the whole box NaN, and every
      // "is this degenerate?" guard downstream compares with NaN — which is
      // always false — so the bad value passes every check and poisons the map
      // camera, which then throws on every frame.
      latitude: _finite(json['latitude']) ?? 0.0,
      longitude: _finite(json['longitude']) ?? 0.0,
      hasValidLocation:
          _validCoords(_finite(json['latitude']), _finite(json['longitude'])),
      placeName: json['place_name'] ?? 'Unknown Place',
      imageUrl: json['image_url'],
      description: json['description'],
      rating: (json['rating'] ?? 0.0).toDouble(),
      numRatings: json['num_ratings'] ?? 0,
      categories: json['categories'] != null
          ? (json['categories'] as List).map((i) => CategoryModel.fromJson(i)).toList()
          : null,
      status: json['status'] ?? 'approved',
      isPaid: json['is_paid'] ?? false,
      openingTime: json['opening_time'],
      closingTime: json['closing_time'],
      is24Hours: json['is_24_hours'] ?? false,
      trailheadsEnabled: json['trailheads_enabled'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'latitude': latitude,
      'longitude': longitude,
      'place_name': placeName,
      'image_url': imageUrl,
      'description': description,
      'rating': rating,
      'num_ratings': numRatings,
      'is_paid': isPaid,
      'opening_time': openingTime,
      'closing_time': closingTime,
      'is_24_hours': is24Hours,
      'trailheads_enabled': trailheadsEnabled,
      'categories': categories?.map((c) => c.toJson()).toList(),
    };
  }
}

// ── Itinerary plan parsing helpers ──────────────────────────────────────
//
// The backend hands the app one of two plan shapes: the legacy v1 shape
// (still returned by /itinerary/build) or the rebuilt pipeline's v2 shape
// (stamped `schema_version: 2`, from POST /api/app/itinerary/plan). They
// differ on nearly every field name (leg `type` vs `kind`, `latitude`/
// `longitude` vs `lat`/`lon`, `arrival_time` vs `arrival_hhmm`, ...). These
// helpers do the defensive coercion so ItineraryPlan.fromJson can normalise
// both into ONE in-memory shape below -- the rest of the app reads
// leg.type/leg.latitude/leg.arrivalTime and never branches on version
// itself. Every helper here degrades a missing/null/wrong-typed value to a
// safe default instead of throwing, so a malformed plan renders as a
// partial plan rather than crashing the trip screen.

/// Best-effort double coercion. Returns null (not 0.0) when nothing usable
/// is present, since itinerary leg coordinates are legitimately optional.
double? _toDoubleOrNull(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) {
    final parsed = double.tryParse(value);
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }
  return null;
}

/// Best-effort int coercion for a possibly-null, possibly wrong-typed value.
int? _toIntOrNull(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

/// Coerces any list-ish JSON value into a list of strings. Never throws on
/// a wrong-typed value -- returns an empty list instead.
List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  return value.map((e) => e?.toString() ?? '').toList();
}

/// Coerces any map-ish JSON value into a `Map<String, int>`, skipping any
/// entry whose value can't be read as an int.
Map<String, int> _intMap(Object? value) {
  if (value is! Map) return const {};
  final result = <String, int>{};
  value.forEach((key, v) {
    final parsedValue = _toIntOrNull(v);
    if (parsedValue != null) result[key.toString()] = parsedValue;
  });
  return result;
}

/// Parses a JSON list into typed items via [parseItem], silently dropping
/// any entry that is missing, the wrong shape, or throws while parsing --
/// so one bad leg/day/unscheduled entry doesn't take the whole plan down.
List<T> _parseList<T>(
  Object? value,
  T Function(Map<String, dynamic>) parseItem,
) {
  if (value is! List) return const [];
  final result = <T>[];
  for (final item in value) {
    if (item is Map) {
      try {
        result.add(parseItem(Map<String, dynamic>.from(item)));
      } catch (_) {
        // Drop the one malformed entry rather than lose the whole plan.
      }
    }
  }
  return result;
}

class ItineraryLeg {
  final String type; // "stay", "travel", "spot", "meal", "free" (v2 only)
  final String? name;
  final double? latitude;
  final double? longitude;
  final String? departureTime;
  final String? arrivalTime;
  final double? distanceKm;
  final int? durationMinutes;
  final String? mode;
  final String? note; // e.g. "Short hop — walkable" on travel legs
  final String? meal; // "lunch" | "dinner" on meal legs
  final int? placeId;
  final int? visitDurationMinutes;
  final List<CategoryModel>? categories;
  final String? imageUrl;

  /// v2-only: why the scorer picked this leg (e.g. "matches interest: art").
  /// Always empty for a v1 plan.
  final List<String> reasons;

  /// v2-only: named schedule buffers applied around this leg, in minutes
  /// (e.g. {"opening_buffer": 15}). Always empty for a v1 plan.
  final Map<String, int> buffers;

  ItineraryLeg({
    required this.type,
    this.name,
    this.latitude,
    this.longitude,
    this.departureTime,
    this.arrivalTime,
    this.distanceKm,
    this.durationMinutes,
    this.mode,
    this.note,
    this.meal,
    this.placeId,
    this.visitDurationMinutes,
    this.categories,
    this.imageUrl,
    this.reasons = const [],
    this.buffers = const {},
  });

  /// Reads both the legacy (v1) and rebuilt-backend (v2) leg shapes and
  /// normalises them into this one in-memory shape. v1 uses `type`/
  /// `latitude`/`longitude`/`arrival_time`/`departure_time`; v2 uses
  /// `kind`/`lat`/`lon`/`arrival_hhmm`/`departure_hhmm` plus `reasons` and
  /// `buffers`, which v1 doesn't carry at all. Every field is read
  /// defensively -- a missing key, a null, or a wrong-typed value degrades
  /// to a safe default rather than throwing.
  factory ItineraryLeg.fromJson(Map<String, dynamic> json) {
    return ItineraryLeg(
      type: (json['type'] ?? json['kind'])?.toString() ?? '',
      name: json['name']?.toString(),
      latitude: _toDoubleOrNull(json['latitude'] ?? json['lat']),
      longitude: _toDoubleOrNull(json['longitude'] ?? json['lon']),
      departureTime: (json['departure_time'] ?? json['departure_hhmm'])?.toString(),
      arrivalTime: (json['arrival_time'] ?? json['arrival_hhmm'])?.toString(),
      distanceKm: _toDoubleOrNull(json['distance_km']),
      durationMinutes: _toIntOrNull(json['duration_minutes']),
      mode: json['mode']?.toString(),
      note: json['note']?.toString(),
      meal: json['meal']?.toString(),
      placeId: _toIntOrNull(json['place_id']),
      visitDurationMinutes: _toIntOrNull(json['visit_duration_minutes']),
      categories: json['categories'] is List
          ? (json['categories'] as List)
              .whereType<Map>()
              .map((i) => CategoryModel.fromJson(Map<String, dynamic>.from(i)))
              .toList()
          : null,
      imageUrl: json['image_url']?.toString(),
      reasons: _stringList(json['reasons']),
      buffers: _intMap(json['buffers']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'type': type,
      if (name != null) 'name': name,
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      if (departureTime != null) 'departure_time': departureTime,
      if (arrivalTime != null) 'arrival_time': arrivalTime,
      if (distanceKm != null) 'distance_km': distanceKm,
      if (durationMinutes != null) 'duration_minutes': durationMinutes,
      if (mode != null) 'mode': mode,
      if (note != null) 'note': note,
      if (meal != null) 'meal': meal,
      if (placeId != null) 'place_id': placeId,
      if (visitDurationMinutes != null) 'visit_duration_minutes': visitDurationMinutes,
      if (categories != null) 'categories': categories!.map((c) => c.toJson()).toList(),
      if (imageUrl != null) 'image_url': imageUrl,
      if (reasons.isNotEmpty) 'reasons': reasons,
      if (buffers.isNotEmpty) 'buffers': buffers,
    };
  }
}

/// The trimmed text of [value], or null when it is absent or blank -- an
/// empty label is never worth rendering.
String? _nonEmpty(Object? value) {
  final text = value?.toString().trim();
  return (text == null || text.isEmpty) ? null : text;
}

class ItineraryDay {
  final int dayIndex;
  final String date;
  final List<ItineraryLeg> legs;

  /// v2-only: schedule warnings surfaced for this day (e.g. "dropped a stop
  /// to fit opening hours"). Always empty for a v1 plan.
  final List<String> warnings;

  /// v2-only: the district this day is spent in ("Old Town"). Null when the
  /// engine could not name it, which is a cosmetic loss and never an error.
  final String? theme;

  ItineraryDay({
    required this.dayIndex,
    required this.date,
    required this.legs,
    this.warnings = const [],
    this.theme,
  });

  factory ItineraryDay.fromJson(Map<String, dynamic> json) {
    return ItineraryDay(
      dayIndex: _toIntOrNull(json['day_index']) ?? 0,
      date: json['date']?.toString() ?? '',
      legs: _parseList(json['legs'], ItineraryLeg.fromJson),
      warnings: _stringList(json['warnings']),
      theme: _nonEmpty(json['theme']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'day_index': dayIndex,
      'date': date,
      'legs': legs.map((l) => l.toJson()).toList(),
      if (warnings.isNotEmpty) 'warnings': warnings,
      if (theme != null) 'theme': theme,
    };
  }
}

/// The travel modes the planner knows -- backend/itinerary/requirements.py's
/// TRAVEL_MODES. Builds up to 48 sent "bus" for transit.
const kTravelModes = {'driving', 'transit', 'walking', 'cycling'};

/// The stated mode for a trip that names none: one saved before plans
/// carried their mode, built from a request that carried none either. It is
/// what the planner itself assumes when no mode is sent.
const kDefaultTravelMode = 'driving';

/// The mode a trip was planned for, or null when nothing on file says.
///
/// The plan's own `summary.travel_mode` first (the planner writes it, after
/// aliases), then the request the plan was built from -- every v2 request
/// carried one, so trips saved before plans did still know. A value outside
/// [kTravelModes] is skipped rather than trusted.
String? travelModeOnFile(
    Map<String, dynamic>? summary, Map<String, dynamic>? payload) {
  for (final raw in [summary?['travel_mode'], payload?['travel_mode']]) {
    if (raw is! String) continue;
    final mode = raw.trim().toLowerCase();
    final canonical = mode == 'bus' ? 'transit' : mode;
    if (kTravelModes.contains(canonical)) return canonical;
  }
  return null;
}

/// [travelModeOnFile], or [kDefaultTravelMode] when nothing says.
String tripTravelMode(
        Map<String, dynamic>? summary, Map<String, dynamic>? payload) =>
    travelModeOnFile(summary, payload) ?? kDefaultTravelMode;

/// One spot the engine could not fit inside the travel dates/daily window.
class UnscheduledSpot {
  final int placeId;
  final String name;
  final String reason;

  UnscheduledSpot({required this.placeId, required this.name, required this.reason});

  /// v1 entries are `{place_id, name, reason}`; v2 entries are
  /// `{place_id, reason}` -- no `name` at all. Rather than show blank text
  /// in the UI, a nameless v2 entry falls back to a "Spot #" + id label.
  factory UnscheduledSpot.fromJson(Map<String, dynamic> json) {
    final placeId = _toIntOrNull(json['place_id']) ?? 0;
    final name = json['name']?.toString();
    return UnscheduledSpot(
      placeId: placeId,
      name: (name != null && name.isNotEmpty) ? name : 'Spot #$placeId',
      reason: json['reason']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() =>
      {'place_id': placeId, 'name': name, 'reason': reason};
}

/// One entry per place, keeping the reason of the stage that turned it away
/// first.
///
/// A place can be rejected by more than one stage of the planner and be
/// listed once for each: on live data 17 dropped places arrived as 33
/// entries, which the trip summary reported as "36 left out" for an area
/// holding 25 spots. The backend dedupes these now, but plans already saved
/// on a device do not, and neither does an app talking to an older server.
List<UnscheduledSpot> _dedupeUnscheduled(List<UnscheduledSpot> entries) {
  final seen = <int>{};
  return [
    for (final entry in entries)
      if (seen.add(entry.placeId)) entry,
  ];
}

/// How many sightseeing stops a RAW stored plan holds, counted straight from
/// the JSON without parsing it into an [ItineraryPlan].
///
/// A day's `legs` are not all sightseeing: travel hops, meals and the base
/// bookends are legs too, so `legs.length` called a seven-spot trip "26
/// spots" on the home screen. v1 types a leg with `type` and v2 with
/// `kind`; both name a sightseeing stop 'spot'.
int countSpotLegs(Object? days) {
  if (days is! List) return 0;
  var total = 0;
  for (final day in days) {
    if (day is! Map) continue;
    final legs = day['legs'];
    if (legs is! List) continue;
    for (final leg in legs) {
      if (leg is Map && (leg['type'] ?? leg['kind']) == 'spot') total++;
    }
  }
  return total;
}

class ItineraryPlan {
  final List<ItineraryDay> days;
  final List<UnscheduledSpot> unscheduled;
  final String? warning;
  final Map<String, dynamic>? summary;

  /// Which backend shape this plan was parsed from: 1 (legacy
  /// `/itinerary/build`) or 2 (`POST /api/app/itinerary/plan`). Defaults to
  /// 1, since that's what an absent `schema_version` key means.
  final int schemaVersion;

  /// v2-only: human-readable notes about automatic fixes the repair stage
  /// made to the plan (e.g. "dropped an overlapping stop"). Always empty
  /// for a v1 plan, which instead carries a single [warning] string.
  final List<String> repairs;

  ItineraryPlan({
    required this.days,
    this.unscheduled = const [],
    this.warning,
    this.summary,
    this.schemaVersion = 1,
    this.repairs = const [],
  });

  /// Minutes actually spent at the spots, across the whole trip.
  ///
  /// A v1 leg records that as `visit_duration_minutes` (sometimes alongside
  /// an identical `duration_minutes`) and a v2 leg only as
  /// `duration_minutes`, so this takes whichever is present rather than
  /// adding them -- a spot carrying both is still counted once. v2's own
  /// summary omits the total entirely, and reading the missing key is what
  /// made every rebuilt trip report "0 mins visiting".
  int get visitMinutes {
    var total = 0;
    for (final day in days) {
      for (final leg in day.legs) {
        if (leg.type != 'spot') continue;
        total += leg.visitDurationMinutes ?? leg.durationMinutes ?? 0;
      }
    }
    return total;
  }

  /// How many meal stops the plan schedules. v2's summary omits this too.
  int get mealCount {
    var total = 0;
    for (final day in days) {
      total += day.legs.where((l) => l.type == 'meal').length;
    }
    return total;
  }

  /// Same plan with some fields replaced -- for editing a plan in place
  /// (a drag-reorder, moving a stop to another day) without losing what the
  /// engine said about it.
  ///
  /// Rebuilding with `ItineraryPlan(days: ...)` instead silently resets
  /// [schemaVersion] to 1 and empties [unscheduled]/[repairs]/[summary],
  /// which made the app treat a v2 trip as legacy on the next rebuild and
  /// pull its area from global state -- rebuilding a different city's trip,
  /// or failing outright. Reorder paths must use this.
  ItineraryPlan copyWith({
    List<ItineraryDay>? days,
    List<UnscheduledSpot>? unscheduled,
    String? warning,
    Map<String, dynamic>? summary,
    int? schemaVersion,
    List<String>? repairs,
  }) {
    return ItineraryPlan(
      days: days ?? this.days,
      unscheduled: unscheduled ?? this.unscheduled,
      warning: warning ?? this.warning,
      summary: summary ?? this.summary,
      schemaVersion: schemaVersion ?? this.schemaVersion,
      repairs: repairs ?? this.repairs,
    );
  }

  /// Reads either backend plan shape and normalises both into this one
  /// in-memory model, so nothing outside this file ever branches on
  /// `schema_version` -- it's read once, here, and everything downstream
  /// (days, legs, unscheduled) just uses the normalised fields. Absent
  /// `schema_version` means v1/legacy. Every field is read defensively -- a
  /// missing key, a null, or a wrong-typed value degrades to a safe default
  /// rather than throwing, so a malformed plan renders as a partial plan
  /// instead of crashing the trip screen.
  factory ItineraryPlan.fromJson(Map<String, dynamic> json) {
    final schemaVersion = _toIntOrNull(json['schema_version']) ?? 1;
    return ItineraryPlan(
      days: _parseList(json['days'], ItineraryDay.fromJson),
      unscheduled: _dedupeUnscheduled(
          _parseList(json['unscheduled'], UnscheduledSpot.fromJson)),
      warning: json['warning']?.toString(),
      summary: json['summary'] is Map
          ? Map<String, dynamic>.from(json['summary'] as Map)
          : null,
      schemaVersion: schemaVersion,
      repairs: _stringList(json['repairs']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'schema_version': schemaVersion,
      'days': days.map((d) => d.toJson()).toList(),
      'unscheduled': unscheduled.map((u) => u.toJson()).toList(),
      if (warning != null) 'warning': warning,
      if (summary != null) 'summary': summary,
      if (repairs.isNotEmpty) 'repairs': repairs,
    };
  }
}
