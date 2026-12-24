/// The calls behind trips shared in chats.
library;

import '../groups/group_api.dart';
import '../groups/group_models.dart';
import '../groups/group_tiles.dart';
import '../models/place_model.dart';
import '../services/connect_crypto.dart';
import 'shared_trip.dart';

/// Somewhere a trip can be sent: a chat with a friend, or a group.
class TripChat {
  /// Null for a group.
  final int? matchId;

  /// Null for a chat with a friend.
  final String? groupRef;
  final String name;
  final String? photoUrl;

  /// In the group. Null for a friend.
  final int? people;

  const TripChat.friend(int this.matchId, this.name, {this.photoUrl})
      : groupRef = null,
        people = null;

  const TripChat.group(String this.groupRef, this.name,
      {this.photoUrl, this.people})
      : matchId = null;

  /// Friends and groups are numbered apart.
  String get id => groupRef == null ? 'chat $matchId' : 'group $groupRef';
}

/// Nothing was sent: it failed while the words were being sealed, before the
/// server was asked. Kept apart from a [GroupFailure] of the sending itself,
/// after which nobody may know whether it arrived.
class TripNotSent implements Exception {
  final GroupFailure why;
  const TripNotSent(this.why);
}

/// Every call throws a [GroupFailure] for what a network or a server can do.
/// One that is `gone` says that the trip is not shared any more, or never was
/// with this traveller; any other, that it could not be loaded.
///
/// Nothing here is kept on the disk: what somebody stopped sharing would still
/// be there. A copy is only made when the traveller saves one.
class TripShareApi {
  const TripShareApi();

  static const _groups = GroupApi();

  /// The server's own limit (_TRIP_CHATS_MAX).
  static const int maxChats = 10;
  static const int maxTitle = 80;

  /// Everywhere this traveller can send a trip, latest activity first.
  ///
  /// `gone` when they have no traveller card. [failure] is set when the friends
  /// arrived and the groups did not.
  Future<({List<TripChat> chats, GroupFailure? failure})> chats(
      String email) async {
    final body = await _groups.connect(
        'GET', '/matches/${Uri.encodeComponent(email)}');
    final matches = body['matches'];
    if (matches is! List) throw GroupApi.unreadable;
    var groups = const <GroupSummary>[];
    GroupFailure? failure;
    try {
      groups = (await _groups.list()).groups;
    } on GroupFailure catch (e) {
      failure = e;
    }
    return (
      chats: [
        for (final row in latestFirst([
          for (final m in matches)
            if (m is Map) Map<String, dynamic>.from(m),
        ], groups))
          if (row is GroupSummary)
            TripChat.group(row.ref, row.name,
                photoUrl: row.photoUrl, people: row.people)
          else if (row is Map && row['match_id'] is int)
            if (GroupPerson.fromMatch(row) case final friend?)
              TripChat.friend(row['match_id'] as int, friend.name,
                  photoUrl: friend.photoUrl),
      ],
      failure: failure,
    );
  }

  /// Send a copy of a trip to [to]. All of them or none. Answers with how many
  /// have it: a chat can close before a second try asks.
  ///
  /// The same [clientId] again answers with what the first one sent, whatever
  /// else it carries, and sends nothing.
  ///
  /// Throws [ConnectLockedException] and [TripNotSent] too: the words are sealed
  /// for each chat first.
  Future<int> share({
    required String clientId,
    required String title,
    required ItineraryPlan plan,
    required Map<String, dynamic>? payload,
    required bool includeStay,
    required List<TripChat> to,
  }) async {
    Future<Map<String, dynamic>> send({bool freshKeys = false}) async {
      final List<Map<String, Object?>> targets;
      try {
        if (freshKeys) {
          for (final chat in to) {
            if (chat.groupRef case final ref?) {
              await ConnectCrypto.refreshGroupKey(ref);
            }
          }
        }
        targets = [
          for (final chat in to) await _target(chat, title, plan.days.length),
        ];
      } on GroupFailure catch (e) {
        throw TripNotSent(e);
      }
      return _groups.connect('POST', '/trips', {
        'client_id': clientId,
        'title': title,
        'destination': ?tripDestination(payload),
        'plan': plan.toJson(),
        'payload': ?payload,
        'include_stay': includeStay,
        'targets': targets,
      });
    }

    Map<String, dynamic> body;
    try {
      body = await send();
    } on GroupFailure catch (e) {
      if (!e.keyChanged) rethrow;
      // It does not say which group's.
      body = await send(freshKeys: true);
    }
    final sent = body['sent'];
    if (sent is! List) throw GroupApi.unreadable;
    return sent.where((s) => s is Map && s['message'] != null).length;
  }

  Future<Map<String, Object?>> _target(
      TripChat chat, String title, int days) async {
    final ref = chat.groupRef;
    if (ref != null) {
      final sealed =
          await ConnectCrypto.encryptGroup(ref, tripWords(title, days));
      return {
        'group_ref': ref,
        'text': sealed.text,
        'encrypted': true,
        'key_version': sealed.keyVersion,
      };
    }
    // Readable when the chat has no key yet, as any message there: the title
    // is all it says, and the server has that beside it.
    final words = tripWordsForOldApps(title, days);
    final sealed = await ConnectCrypto.encrypt(chat.matchId!, words);
    return {
      'match_id': chat.matchId,
      'text': sealed ?? words,
      'encrypted': sealed != null,
    };
  }

  Future<SharedTrip> open(String ref) async =>
      SharedTrip.fromJson(await _groups.connect('GET', _trip(ref))) ??
      (throw GroupApi.unreadable);

  /// Take one's own trip back from the chat where [messageId] carries it.
  /// Messages in groups are numbered apart, so it has to say which kind.
  Future<void> stop(String ref, int messageId, {required bool group}) =>
      _groups.connect('DELETE',
          '${_trip(ref)}/targets/${group ? 'group' : 'chat'}/$messageId');

  String _trip(String ref) => '/trips/${Uri.encodeComponent(ref)}';
}
