/// The calls behind links to a trip, for sending outside GoYo.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../groups/group_api.dart';
import '../models/place_model.dart';
import 'shared_trip.dart';

/// One this traveller made.
class TripLink {
  final String token;
  final String url;
  final String title;

  /// Null when the trip has none, or when it would say where a hidden stay is.
  final String? destination;

  /// When it stops working by itself.
  final DateTime? until;

  const TripLink(
      this.token, this.url, this.title, this.destination, this.until);

  static TripLink? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final token = raw['token'], url = raw['url'], title = raw['title'];
    final until = raw['expires_at'], destination = raw['destination'];
    if (token is! String || token.isEmpty || url is! String || url.isEmpty) {
      return null;
    }
    return TripLink(token, url, title is String ? title : 'A trip',
        destination is String && destination.isNotEmpty ? destination : null,
        until is String ? DateTime.tryParse(until) : null);
  }
}

/// What a link came to for whoever opened it.
sealed class TripLinkAnswer {
  const TripLinkAnswer();
}

/// They may read the trip called [ref].
class TripLinkOpen extends TripLinkAnswer {
  final String ref;
  const TripLinkOpen(this.ref);
}

/// They are not connected with whoever made it. [asked] says whether they have
/// asked to be.
class TripLinkStranger extends TripLinkAnswer {
  final String name;
  final String? photoUrl;
  final bool asked;
  const TripLinkStranger(this.name, this.photoUrl, {required this.asked});
}

/// They have no traveller card, and nobody to be asked as.
class TripLinkNeedsCard extends TripLinkAnswer {
  const TripLinkNeedsCard();
}

/// It does not work, or not for them. The server does not say why.
class TripLinkGone extends TripLinkAnswer {
  const TripLinkGone();
}

/// Every call throws a [GroupFailure] for what a network or a server can do.
class TripLinkApi {
  const TripLinkApi();

  static const _groups = GroupApi();

  /// The words of the server's one refusal (_no_such_link). A 404 with any
  /// other means that the caller has no card.
  static const _goneWords = "This link doesn't work any more";

  /// Make a link to a copy of a trip. The same [clientId] again answers with
  /// the link the first one made. Without a [destination] it is the one in
  /// [payload], which a trip whose stay was kept back does not have.
  Future<TripLink> make({
    required String clientId,
    required String title,
    String? destination,
    required ItineraryPlan plan,
    required Map<String, dynamic>? payload,
    required bool includeStay,
  }) async =>
      TripLink.fromJson(await _groups.connect('POST', '/trip-links', {
        'client_id': clientId,
        'title': title,
        'destination': ?destination ?? tripDestination(payload),
        'plan': plan.toJson(),
        'payload': ?payload,
        'include_stay': includeStay,
      })) ??
      (throw GroupApi.unreadable);

  /// Their own that still work, newest first.
  Future<List<TripLink>> list() async {
    final links = (await _groups.connect('GET', '/trip-links'))['links'];
    if (links is! List) throw GroupApi.unreadable;
    return [for (final row in links) ?TripLink.fromJson(row)];
  }

  /// Also when it had ended already.
  Future<void> stop(String token) async {
    try {
      await _groups.connect('DELETE', _link(token));
    } on GroupFailure catch (e) {
      if (!e.gone) rethrow;
    }
  }

  Future<TripLinkAnswer> open(String token) => _answer('${_link(token)}/open');

  /// Ask whoever made it to connect.
  Future<TripLinkAnswer> ask(String token) => _answer('${_link(token)}/ask');

  Future<TripLinkAnswer> _answer(String path) async {
    final Map<String, dynamic> body;
    try {
      body = await _groups.connect('POST', path);
    } on GroupFailure catch (e) {
      if (!e.gone) rethrow;
      return e.message == _goneWords
          ? const TripLinkGone()
          : const TripLinkNeedsCard();
    }
    final state = body['state'], ref = body['ref'], from = body['from'];
    if (state == 'open' && ref is String && ref.isNotEmpty) {
      return TripLinkOpen(ref);
    }
    if ((state == 'ask' || state == 'waiting') && from is Map) {
      final name = from['name'], photo = from['photo_url'];
      return TripLinkStranger(
          name is String && name.trim().isNotEmpty ? name : 'A traveller',
          photo is String && photo.isNotEmpty ? photo : null,
          asked: state == 'waiting');
    }
    throw GroupApi.unreadable;
  }

  /// Report a trip that was opened by a link.
  Future<void> report(String ref, String reason) => _groups.connect(
      'POST', '/trips/${Uri.encodeComponent(ref)}/report', {'reason': reason});

  String _link(String token) => '/trip-links/${Uri.encodeComponent(token)}';
}

/// The link somebody opened before the app could show what is behind it: they
/// have to sign in first, or to make their traveller card. It waits a day, and
/// goes with everything else at a sign-out.
class WaitingTripLink {
  WaitingTripLink._();

  static const _key = 'waiting_trip_link';
  static const _kept = Duration(days: 1);

  /// [forCard] when a card is all that is missing. A later one replaces it.
  static Future<void> hold(String token, {bool forCard = false}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key,
        json.encode({
          'token': token,
          'at': DateTime.now().millisecondsSinceEpoch,
          'card': forCard,
        }));
  }

  /// The one that waits, which then waits no more. Without [forCard] one that
  /// waits for a card is left there, or it would come up at every start.
  static Future<String?> take({bool forCard = true}) async {
    final prefs = await SharedPreferences.getInstance();
    // Nothing is awaited between reading it and removing it, so that two who
    // ask at once are not both given it.
    Object? held;
    try {
      held = json.decode(prefs.getString(_key) ?? 'null');
    } on FormatException {
      held = null;
    }
    if (held is! Map) return null;
    final token = held['token'], at = held['at'];
    final age = at is int
        ? DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at))
        : null;
    final fresh = age != null && !age.isNegative && age < _kept;
    if (fresh && held['card'] == true && !forCard) return null;
    final gone = prefs.remove(_key);
    await gone;
    return fresh && token is String ? token : null;
  }
}
