/// The calls behind group chats.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show Uint8List, visibleForTesting;

import '../api_config.dart';
import '../services/json_body.dart';
import '../services/secure_http.dart' as http;
import 'group_models.dart';

/// A call that did not work, with the line to show for it.
class GroupFailure implements Exception {
  /// The server's own words wherever it sent some: they say which limit was
  /// reached, or what is wrong with a name.
  final String message;

  /// Null when no answer arrived at all. Then nobody knows whether the server
  /// did it, so what is sent again has to carry the same `clientId`.
  final int? status;

  /// Set when the server answered with a code for the app, not a sentence.
  final String? code;

  const GroupFailure(this.message, {this.status, this.code});

  static const String offlineMessage = 'Check your connection and try again.';

  /// Said of an answer with nothing to quote. The connection was fine, so it is
  /// not blamed.
  static const String serverMessage =
      'Something went wrong at our end. Please try again.';

  bool get offline => status == null;

  /// Not in the group any more, or it is closed or never was: the server does
  /// not say which.
  bool get gone => status == 404;

  /// Sealed with a key the group no longer uses. Fetch the new one, seal the
  /// words again and send them once more.
  bool get keyChanged => code == 'key_changed';

  @override
  String toString() => 'GroupFailure($status): $message';
}

/// A name for one attempt at something that must not be done twice.
String newClientId() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Each call answers with typed values or throws a [GroupFailure], and nothing
/// else for what a network or a server can do. So "it failed" cannot be taken
/// for "there is nothing".
///
/// The account is never sent: the server takes it from the session, which
/// secure_http adds to every request to our own API.
class GroupApi {
  const GroupApi();

  /// Swappable for tests, as `SupportService.client` is.
  @visibleForTesting
  static http.Client client = http.pinnedClient;

  // ── Groups ────────────────────────────────────────────────────────────────

  /// The groups they are in, latest activity first, their invitations, and the
  /// chats they kept of groups they are out of.
  Future<GroupList> list() async {
    final body = await _read('GET', '');
    final groups = body['groups'], invitations = body['invitations'];
    if (groups is! List || invitations is! List) throw _unreadable;
    return GroupList(
      groups: [for (final row in groups) ?GroupSummary.fromJson(row)],
      invitations: [
        for (final row in invitations) ?GroupInvitation.fromJson(row),
      ],
      kept: [
        if (body['kept'] case final List kept)
          for (final row in kept) ?KeptGroup.fromJson(row),
      ],
    );
  }

  /// Make a group and invite these people to it. All of it or nothing.
  ///
  /// [clientId] names this attempt: the same one again answers with the group
  /// the first one made. A new one makes another group.
  Future<GroupSummary> create({
    required String name,
    required List<String> inviteIds,
    required String clientId,
  }) =>
      _group('POST', '',
          {'name': name, 'invite_ids': inviteIds, 'client_id': clientId});

  Future<GroupDetails> details(String ref) async =>
      GroupDetails.fromJson(await _read('GET', _in(ref))) ??
      (throw _unreadable);

  Future<GroupSummary> rename(String ref, String name) =>
      _group('PATCH', _in(ref), {'name': name});

  Future<GroupSummary> setPhoto(String ref, Uint8List bytes) async {
    final request = http.MultipartRequest('POST', _url('${_in(ref)}/photo'))
      ..files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: 'photo.jpg'));
    // Longer than for words: a photo goes up slowly from a hillside.
    return _summary(
        _json(await _send(request, limit: const Duration(seconds: 90))));
  }

  Future<GroupSummary> removePhoto(String ref) =>
      _group('DELETE', '${_in(ref)}/photo');

  /// Silence it for [hours], or with null until [unmute].
  Future<void> mute(String ref, {double? hours}) =>
      _call('PUT', '${_in(ref)}/mute', {'hours': hours});

  Future<void> unmute(String ref) => _call('DELETE', '${_in(ref)}/mute');

  /// Close it for everybody. There is no way back.
  Future<void> close(String ref) => _call('DELETE', _in(ref));

  /// Everybody this traveller could invite: whom they are connected with, by
  /// name. `/api/connect/matches` is the list their chats come from.
  Future<List<GroupPerson>> friends(String email) async {
    final request = http.Request(
        'GET',
        Uri.parse('${ApiConfig.baseUrl}/api/connect/matches/'
            '${Uri.encodeComponent(email)}'));
    final body = _json(await _send(request));
    final matches = body['matches'];
    if (matches is! List) throw _unreadable;
    final found = <String, GroupPerson>{};
    for (final match in matches) {
      final friend = GroupPerson.fromMatch(match);
      if (friend != null) found[friend.id] = friend;
    }
    return found.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  // ── People ────────────────────────────────────────────────────────────────

  /// Invite these people. All of them or nobody.
  Future<void> invite(String ref, List<String> ids) =>
      _call('POST', '${_in(ref)}/invites', {'ids': ids});

  Future<void> cancelInvite(String ref, String id) =>
      _call('DELETE', '${_in(ref)}/invites/${Uri.encodeComponent(id)}');

  Future<GroupSummary> accept(String ref) =>
      _group('POST', '${_in(ref)}/accept');

  Future<void> decline(String ref) => _call('POST', '${_in(ref)}/decline');

  /// [successorId] is whom the group's only admin puts in charge.
  Future<void> leave(String ref, {String? successorId}) =>
      _call('POST', '${_in(ref)}/leave', {'successor_id': ?successorId});

  /// Delete the chat they kept of a group they are out of. Also when it is gone
  /// already: a second try finds that when the answer to the first was lost.
  Future<void> deleteKept(String ref) async {
    try {
      await _call('DELETE', '${_in(ref)}/kept');
    } on GroupFailure catch (e) {
      if (!e.gone) rethrow;
    }
  }

  Future<void> removeMember(String ref, String id) =>
      _call('DELETE', '${_in(ref)}/members/${Uri.encodeComponent(id)}');

  Future<void> setAdmin(String ref, String id, {required bool admin}) => _call(
      'PUT',
      '${_in(ref)}/members/${Uri.encodeComponent(id)}/role',
      {'role': admin ? 'admin' : 'member'});

  // ── Messages ──────────────────────────────────────────────────────────────

  /// The key of every version they may read, as base64, and which one words are
  /// sealed with now. For ConnectCrypto, which keeps them.
  Future<({int version, Map<int, String> keys})> keys(String ref) async {
    final body = await _read('POST', '${_in(ref)}/key');
    final version = body['version'], keys = body['keys'];
    if (version is! int || keys is! Map) throw _unreadable;
    return (
      version: version,
      keys: {
        for (final MapEntry(:key, :value) in keys.entries)
          if (int.tryParse('$key') case final int number when value is String)
            number: value,
      },
    );
  }

  /// The newest messages, or those next to the one numbered [before] or
  /// [after]. Not both.
  Future<GroupPage> messages(String ref, {int? before, int? after}) async {
    final query = before != null
        ? '?before=$before'
        : after != null
            ? '?after=$after'
            : '';
    return GroupPage.fromJson(
            await _read('GET', '${_in(ref)}/messages$query'), ref) ??
        (throw _unreadable);
  }

  /// Send words sealed with the group's key of [keyVersion]. The same
  /// [clientId] again answers with the message as it was saved, and never posts
  /// it a second time.
  Future<GroupMessage> send(
    String ref, {
    required String sealed,
    required int keyVersion,
    required String clientId,
    int? replyToId,
  }) =>
      _message('POST', '${_in(ref)}/messages', {
        'text': sealed,
        'encrypted': true,
        'key_version': keyVersion,
        'client_id': clientId,
        'reply_to_id': ?replyToId,
      });

  Future<GroupMessage> edit(String ref, int id,
          {required String sealed, required int keyVersion}) =>
      _message('PATCH', '${_in(ref)}/messages/$id',
          {'text': sealed, 'encrypted': true, 'key_version': keyVersion});

  Future<void> delete(String ref, int id) =>
      _call('DELETE', '${_in(ref)}/messages/$id');

  /// Says which it wants, so asking again after a lost answer changes nothing.
  Future<({bool liked, int likes})> like(String ref, int id,
      {required bool liked}) async {
    final body =
        await _read('POST', '${_in(ref)}/messages/$id/like', {'liked': liked});
    final likes = body['likes'];
    if (body['liked'] is! bool || likes is! int) throw _unreadable;
    return (liked: body['liked'] as bool, likes: likes < 0 ? 0 : likes);
  }

  /// They have read as far as the message numbered [id].
  Future<void> read(String ref, int id) =>
      _call('POST', '${_in(ref)}/read', {'message_id': id});

  // ── Reports ───────────────────────────────────────────────────────────────

  Future<void> reportMessage(String ref, int id,
          {required String reason, String? note}) =>
      _call('POST', '${_in(ref)}/messages/$id/report',
          {'reason': reason, 'note': ?note});

  /// [shown] is the name on their screen. The server refuses when it is
  /// another by now, so nobody is reported for what somebody else put there.
  Future<void> reportName(String ref, String shown,
          {required String reason, String? note}) =>
      _call('POST', '${_in(ref)}/report', {
        'about': 'name',
        'shown': shown,
        'reason': reason,
        'note': ?note,
      });

  /// [shown] is the photo's address exactly as the server gave it.
  Future<void> reportPhoto(String ref, String shown,
          {required String reason, String? note}) =>
      _call('POST', '${_in(ref)}/report', {
        'about': 'photo',
        'shown': shown,
        'reason': reason,
        'note': ?note,
      });

  // ── Asking ────────────────────────────────────────────────────────────────

  /// An answer that says it worked and holds nothing the app can use.
  static const unreadable = GroupFailure(GroupFailure.serverMessage,
      status: 200);
  static const _unreadable = unreadable;

  /// Ask for anything else under /api/connect, with the same failures. For
  /// TripShareApi, whose trips go to these groups.
  Future<Map<String, dynamic>> connect(String method, String path,
          [Map<String, Object?>? body]) async =>
      _json(await _ask(method, path, body, under: ''));

  Uri _url(String path, {String under = '/groups'}) =>
      Uri.parse('${ApiConfig.baseUrl}/api/connect$under$path');

  String _in(String ref) => '/${Uri.encodeComponent(ref)}';

  Future<GroupSummary> _group(String method, String path,
          [Map<String, Object?>? body]) async =>
      _summary(await _read(method, path, body));

  GroupSummary _summary(Map<String, dynamic> body) =>
      GroupSummary.fromJson(body) ?? (throw _unreadable);

  Future<GroupMessage> _message(
          String method, String path, Map<String, Object?> body) async =>
      GroupMessage.fromJson(await _read(method, path, body)) ??
      (throw _unreadable);

  /// For a call whose answer holds nothing the app needs.
  Future<void> _call(String method, String path,
      [Map<String, Object?>? body]) async {
    await _ask(method, path, body);
  }

  Future<Map<String, dynamic>> _read(String method, String path,
          [Map<String, Object?>? body]) async =>
      _json(await _ask(method, path, body));

  Future<http.Response> _ask(
      String method, String path, Map<String, Object?>? body,
      {String under = '/groups'}) {
    final request = http.Request(method, _url(path, under: under));
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = json.encode(body);
    }
    return _send(request);
  }

  // Until the answer is read: one that stops half way has to end as well.
  Future<http.Response> _send(http.BaseRequest request,
          {Duration limit = http.kRequestTimeout}) =>
      _answer(() => client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(limit));

  Future<http.Response> _answer(Future<http.Response> Function() ask) async {
    final http.Response res;
    try {
      res = await ask();
    } catch (e) {
      if (e is TimeoutException ||
          e is IOException ||
          e is http.ClientException ||
          e is http.CertificatePinException) {
        throw const GroupFailure(GroupFailure.offlineMessage);
      }
      rethrow;
    }
    if (res.statusCode == 200) return res;
    // A sentence to show, a code for the app, or a list of what was wrong with
    // the request, which is for nobody to read.
    final detail = decodeJsonMap(_text(res))?['detail'];
    throw GroupFailure(
      detail is String && detail.isNotEmpty
          ? detail
          : GroupFailure.serverMessage,
      status: res.statusCode,
      code: detail is Map && detail['code'] is String
          ? detail['code'] as String
          : null,
    );
  }

  Map<String, dynamic> _json(http.Response res) =>
      decodeJsonMap(_text(res)) ?? (throw _unreadable);

  /// `Response.body` throws on bytes that are not what they claim to be.
  static String _text(http.Response res) {
    try {
      return res.body;
    } on FormatException {
      return '';
    }
  }
}
