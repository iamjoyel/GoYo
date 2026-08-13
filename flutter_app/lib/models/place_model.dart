class CategoryModel {
  final int id;
  final String name;
  final String iconName;
  final int defaultSpendingMinutes;
  final int points;

  CategoryModel({
    required this.id,
    required this.name,
    required this.iconName,
    this.defaultSpendingMinutes = 60,
    this.points = 10,
  });

  factory CategoryModel.fromJson(Map<String, dynamic> json) {
    return CategoryModel(
      id: json['id'],
      name: json['name'],
      iconName: json['icon_name'],
      defaultSpendingMinutes: json['default_spending_minutes'] ?? 60,
      points: json['points'] ?? 10,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'icon_name': iconName,
      'default_spending_minutes': defaultSpendingMinutes,
      'points': points,
    };
  }
}

/// Coordinate coercion for anything arriving from JSON or the offline store.
///
/// `double.parse('NaN')` succeeds, and a bad server payload or a corrupted
/// sqflite row can hand over infinity, so the model layer is where that stops.
double _finite(Object? value) {
  final d = value is num ? value.toDouble() : 0.0;
  return d.isFinite ? d : 0.0;
}

class PlaceModel {
  final int id;
  final double latitude;
  final double longitude;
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

  PlaceModel({
    required this.id,
    required this.latitude,
    required this.longitude,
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
  });

  bool get isPending => status == 'pending';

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
      latitude: _finite(json['latitude']),
      longitude: _finite(json['longitude']),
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
      'categories': categories?.map((c) => c.toJson()).toList(),
    };
  }
}

class ItineraryLeg {
  final String type; // "stay", "travel", "spot", "meal"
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
  });

  factory ItineraryLeg.fromJson(Map<String, dynamic> json) {
    return ItineraryLeg(
      type: json['type'],
      name: json['name'],
      latitude: json['latitude']?.toDouble(),
      longitude: json['longitude']?.toDouble(),
      departureTime: json['departure_time'],
      arrivalTime: json['arrival_time'],
      distanceKm: json['distance_km']?.toDouble(),
      durationMinutes: json['duration_minutes'],
      mode: json['mode'],
      note: json['note'],
      meal: json['meal'],
      placeId: json['place_id'],
      visitDurationMinutes: json['visit_duration_minutes'],
      categories: json['categories'] != null
          ? (json['categories'] as List).map((i) => CategoryModel.fromJson(i)).toList()
          : null,
      imageUrl: json['image_url'],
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
    };
  }
}

class ItineraryDay {
  final int dayIndex;
  final String date;
  final List<ItineraryLeg> legs;

  ItineraryDay({required this.dayIndex, required this.date, required this.legs});

  factory ItineraryDay.fromJson(Map<String, dynamic> json) {
    return ItineraryDay(
      dayIndex: json['day_index'] ?? 0,
      date: json['date'] ?? '',
      legs: (json['legs'] as List? ?? []).map((l) => ItineraryLeg.fromJson(l)).toList(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'day_index': dayIndex,
      'date': date,
      'legs': legs.map((l) => l.toJson()).toList(),
    };
  }
}

/// One spot the engine could not fit inside the travel dates/daily window.
class UnscheduledSpot {
  final int placeId;
  final String name;
  final String reason;

  UnscheduledSpot({required this.placeId, required this.name, required this.reason});

  factory UnscheduledSpot.fromJson(Map<String, dynamic> json) {
    return UnscheduledSpot(
      placeId: json['place_id'] ?? 0,
      name: json['name'] ?? '',
      reason: json['reason'] ?? '',
    );
  }

  Map<String, dynamic> toJson() =>
      {'place_id': placeId, 'name': name, 'reason': reason};
}

class ItineraryPlan {
  final List<ItineraryDay> days;
  final List<UnscheduledSpot> unscheduled;
  final String? warning;
  final Map<String, dynamic>? summary;

  ItineraryPlan({
    required this.days,
    this.unscheduled = const [],
    this.warning,
    this.summary,
  });

  factory ItineraryPlan.fromJson(Map<String, dynamic> json) {
    return ItineraryPlan(
      days: (json['days'] as List? ?? []).map((d) => ItineraryDay.fromJson(d)).toList(),
      unscheduled: (json['unscheduled'] as List? ?? [])
          .map((u) => UnscheduledSpot.fromJson(u))
          .toList(),
      warning: json['warning'],
      summary: json['summary'] != null
          ? Map<String, dynamic>.from(json['summary'])
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'days': days.map((d) => d.toJson()).toList(),
      'unscheduled': unscheduled.map((u) => u.toJson()).toList(),
      if (warning != null) 'warning': warning,
      if (summary != null) 'summary': summary,
    };
  }
}
