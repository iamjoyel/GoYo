/// A trip somebody shared in a chat, as the server describes it.
///
/// As in group_models.dart, every `fromJson` is total: a card is read inside
/// the builder that paints a chat.
library;

import '../models/itinerary_state.dart';
import '../models/place_model.dart';

/// What a message that carries a trip shows of it.
class SharedTripCard {
  /// Null once it is [shared] no more, as is everything else about the trip.
  final String? ref;
  final String title;
  final String? destination;
  final DateTime? start;
  final DateTime? end;
  final int days;

  /// For `PlaceImage`, never a bare URL.
  final String? coverUrl;

  /// Whether it can still be opened from this message. The server does not say
  /// why not.
  final bool shared;

  /// This traveller shared it.
  final bool mine;

  const SharedTripCard({
    required this.title,
    required this.days,
    required this.shared,
    required this.mine,
    this.ref,
    this.destination,
    this.start,
    this.end,
    this.coverUrl,
  });

  /// Null when a message carries no trip.
  static SharedTripCard? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ref = _text(raw['ref']);
    return SharedTripCard(
      ref: ref,
      title: _text(raw['title']) ?? 'A trip',
      destination: _text(raw['destination']),
      start: _date(raw['start_date']),
      end: _date(raw['end_date']),
      days: raw['days'] is int && raw['days'] as int > 0
          ? raw['days'] as int
          : 0,
      coverUrl: _text(raw['cover_url']),
      shared: raw['shared'] == true && ref != null,
      mine: raw['mine'] == true,
    );
  }

  /// "12–14 Mar 2027 · 3 days". Only what the trip says: one without dates has
  /// none here.
  String get when => [
        if (start != null) tripDates(start!, end),
        if (days > 0) dayCount(days),
      ].join(' · ');
}

/// The whole of a shared trip, as its page shows it.
class SharedTrip {
  final SharedTripCard card;
  final ItineraryPlan plan;

  /// The request a copy can be planned again from, when there is one.
  final Map<String, dynamic>? payload;

  /// What GoYo knows today of the places in it, by id. Some may be missing.
  final Map<int, PlaceModel> places;

  const SharedTrip({
    required this.card,
    required this.plan,
    required this.payload,
    required this.places,
  });

  /// Null when there is no plan in it, which is nothing to show.
  static SharedTrip? fromJson(Map<String, dynamic> json) {
    final card = SharedTripCard.fromJson(json);
    final plan = json['plan'], payload = json['payload'];
    if (card == null || !card.shared || plan is! Map) return null;
    final places = json['places'];
    return SharedTrip(
      card: card,
      plan: ItineraryPlan.fromJson(Map<String, dynamic>.from(plan)),
      payload: payload is Map ? Map<String, dynamic>.from(payload) : null,
      places: {
        if (places is List)
          for (final row in places)
            if (row is Map && row['id'] is int)
              row['id'] as int:
                  PlaceModel.fromJson(Map<String, dynamic>.from(row)),
      },
    );
  }

  /// The request to keep with a saved copy. Without one of its own the dates and
  /// the way to travel are still known, and Home and the planner read them there.
  Map<String, dynamic> get payloadToSave =>
      payload ??
      {
        if (card.start != null) 'start_date': _iso(card.start!),
        if (card.end != null) 'end_date': _iso(card.end!),
        'travel_mode': ?travelModeOnFile(plan.summary, null),
      };
}

/// "1 day", "3 days".
String dayCount(int days) => days == 1 ? '1 day' : '$days days';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "14 Mar 2027", "12–14 Mar 2027", "30 Mar – 2 Apr 2027".
String tripDates(DateTime start, DateTime? end) {
  String day(DateTime d) => '${d.day} ${_months[d.month - 1]}';
  if (end == null || !end.isAfter(start)) return '${day(start)} ${start.year}';
  if (start.year != end.year) {
    return '${day(start)} ${start.year} – ${day(end)} ${end.year}';
  }
  return start.month == end.month
      ? '${start.day}–${day(end)} ${end.year}'
      : '${day(start)} – ${day(end)} ${end.year}';
}

/// What a trip is called until somebody types a name. Never where they stay,
/// which the planner's own names can hold ([tripHistoryLabel]).
String suggestedTripTitle(String? destination, int days) =>
    destination == null || destination.isEmpty
        ? 'My trip'
        : '${dayCount(days)} in $destination';

/// Where the request behind a trip says it goes, for people to read.
String? tripDestination(Map<String, dynamic>? payload) {
  final name = areaFromPayload(payload)?.name;
  return name == null ? null : _text(shortPlaceLabel(name));
}

/// The words a trip travels with. An app that knows trips draws the card and
/// needs them for the chat list, a quote and a report. The title alone names it:
/// the server refuses a title that gives a hidden stay away, and cannot look
/// into words that are sealed.
String tripWords(String title, int days) =>
    'Shared a trip: $title, ${dayCount(days)}.';

/// [tripWords] for a one-to-one chat, which older apps open too and where they
/// show nothing else.
String tripWordsForOldApps(String title, int days) =>
    '${tripWords(title, days)}$_updateLine';

const _updateLine = ' Update GoYo to open it.';

/// [words] without the line that is only for older apps.
String withoutUpdateLine(String words) =>
    looksLikeTrip(words) && words.endsWith(_updateLine)
        ? words.substring(0, words.length - _updateLine.length)
        : words;

/// Whether these are [tripWords]. Anybody can type them, so this only ever
/// decides how a line reads or whether to ask the server again.
bool looksLikeTrip(String words) => words.startsWith('Shared a trip: ');

String? _text(Object? value) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? null : text;
}

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

String _iso(DateTime d) => d.toIso8601String().split('T').first;
