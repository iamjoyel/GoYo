/// The wire types for GoYo Chat Support: the traveller's conversations with
/// us, and the messages in one.
///
/// The server decides what the traveller may see and how it is worded -- a
/// held photo arrives as `image: null` with an `image_state` saying why, and a
/// case's status reaches the app already as its label -- so nothing here
/// re-derives any of it. The app reads and paints.
///
/// Every `fromJson` is total: a missing or wrong-typed field becomes a sane
/// empty value rather than an exception, because these are decoded inside the
/// builder that paints the conversation and one throw there blanks the whole
/// screen. A value the server sends that this build does not recognise is kept
/// as it came, so a newer server's message kind renders as plain text instead
/// of disappearing.
///
/// [SupportService] holds the calls that fetch and post them. It is the only
/// thing here that talks to the network; the types above never do.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show Uint8List, visibleForTesting;

import '../api_config.dart';
import 'json_body.dart';
import 'secure_http.dart' as http;

/// A picture in a support conversation, named only by its `ref`.
///
/// The bytes live behind GET /api/app/support/files/{ref}, which needs the
/// session token, so the ref is all the app ever holds.
class SupportFileRef {
  final String ref;

  /// The size the server measured, for laying the picture out before its
  /// bytes arrive. Null when it could not measure one: unknown, not zero.
  final int? width;
  final int? height;

  /// The bytes are gone -- deleted once the case was settled -- while the row
  /// stays so the thread can still say a picture was sent. A deleted ref must
  /// never be requested.
  final bool deleted;

  const SupportFileRef({
    required this.ref,
    this.width,
    this.height,
    this.deleted = false,
  });

  factory SupportFileRef.fromJson(Map<String, dynamic> json) => SupportFileRef(
        ref: _str(json['ref']),
        width: _size(json['width']),
        height: _size(json['height']),
        deleted: json['deleted'] == true,
      );
}

/// One message in a conversation, as `_app_message` sends it.
class SupportMessageItem {
  /// Stable, and deliberately not the row's id: what the app keys the list by
  /// and dedupes a re-fetch against. A message with no key is still kept,
  /// unlike a file with no ref: a tile that cannot be fetched is only ever a
  /// failure, but words are worth reading whether or not they dedupe.
  final String key;

  /// Ours or theirs. Only an absent `from` counts as the traveller's own.
  /// Anything else -- a value this build does not know, or one that is not
  /// even a string -- is not attributed to them, because the worse mistake is
  /// painting a stranger's words as something they wrote.
  final bool fromMe;

  /// Who to credit above a support message, null for the traveller's own.
  final String? senderName;

  /// From GoYo rather than from the traveller: what the badge is drawn from.
  final bool official;

  /// `text` or `status` today. An unrecognised kind is kept as sent and reads
  /// as plain text, so a newer server can add one without this build hiding
  /// the message.
  final String kind;
  final String text;
  final List<SupportFileRef> files;

  /// The server's own stamp, raw. Kept as the string it arrived as because
  /// `ServerTime` is what reads it -- the backend writes UTC with no zone
  /// marker, and converting here as well would shift every clock an hour.
  final String createdAt;

  const SupportMessageItem({
    required this.key,
    required this.fromMe,
    required this.official,
    required this.kind,
    required this.text,
    required this.files,
    required this.createdAt,
    this.senderName,
  });

  factory SupportMessageItem.fromJson(Map<String, dynamic> json) {
    final from = json['from'];
    final kind = json['kind'];
    final files = json['files'];
    return SupportMessageItem(
      key: _str(json['key']),
      fromMe: from == null ? true : from == 'me',
      senderName: _text(json['sender_name']),
      official: json['official'] == true,
      kind: kind is String && kind.isNotEmpty ? kind : 'text',
      text: _str(json['text']),
      files: [
        if (files is List)
          for (final f in files) ?_file(f),
      ],
      createdAt: _str(json['created_at']),
    );
  }

  /// A file with no ref cannot be fetched, so it is dropped rather than drawn
  /// as a tile that can only ever fail.
  static SupportFileRef? _file(Object? raw) {
    final map = _object(raw);
    if (map == null) return null;
    final file = SupportFileRef.fromJson(map);
    return file.ref.isEmpty ? null : file;
  }
}

/// What was done to the photo's owner in this case, while it is in force, and
/// whether they may appeal it.
///
/// Only an owner's conversation carries one, and only while the action lasts:
/// null means nothing is in force now, not that nothing ever was.
class OwnerCaseAction {
  final String kind;

  /// Written for the owner to read, not an internal note. Null when none was
  /// recorded.
  final String? reason;

  /// Raw, like [SupportMessageItem.createdAt]. Null for an action with no end.
  final String? expiresAt;

  /// False once an appeal exists, which is when [appealStatus] is set.
  final bool canAppeal;
  final String? appealStatus;

  const OwnerCaseAction({
    required this.kind,
    required this.canAppeal,
    this.reason,
    this.expiresAt,
    this.appealStatus,
  });

  factory OwnerCaseAction.fromJson(Map<String, dynamic> json) =>
      OwnerCaseAction(
        kind: _str(json['kind']),
        reason: _text(json['reason']),
        expiresAt: _text(json['expires_at']),
        canAppeal: json['can_appeal'] == true,
        appealStatus: _text(json['appeal_status']),
      );
}

/// The case a conversation is about, as `_case_header` sends it.
class SupportCaseHeader {
  /// The GY- number the traveller quotes back to us.
  final String caseRef;
  final String placeName;

  /// The reported reason, already in the admins' own words.
  final String categoryLabel;

  /// The case's status as the traveller is told it, and whether that status
  /// is a settled one. `solved` is the server's judgement, not a guess from
  /// the label: the labels are the admins' to edit.
  final String statusLabel;
  final bool solved;

  /// The reported photo, or null when they may no longer see it -- then
  /// [imageState] says which: `hidden` while it is held, `removed` once it is
  /// gone. A null [imageState] is the ordinary case: the photo is simply
  /// shown.
  final String? image;
  final String? imageState;

  /// `reporter` or `owner`: which side of the case this conversation is.
  final String role;

  /// Only an owner's header carries this key at all, and it is null when no
  /// action is in force.
  final OwnerCaseAction? action;

  const SupportCaseHeader({
    required this.caseRef,
    required this.placeName,
    required this.categoryLabel,
    required this.statusLabel,
    required this.solved,
    required this.role,
    this.image,
    this.imageState,
    this.action,
  });

  factory SupportCaseHeader.fromJson(Map<String, dynamic> json) {
    final action = _object(json['action']);
    return SupportCaseHeader(
      caseRef: _str(json['case_ref']),
      placeName: _str(json['place_name']),
      categoryLabel: _str(json['category_label']),
      statusLabel: _str(json['status_label']),
      solved: json['solved'] == true,
      image: _text(json['image']),
      imageState: _text(json['image_state']),
      role: _str(json['role']),
      action: action == null ? null : OwnerCaseAction.fromJson(action),
    );
  }
}

/// One row of the traveller's support list, as `_conversation_items` sends it.
class SupportConversationSummary {
  /// `general` for the thread every account has, else the case conversation's
  /// opaque name. It is what the message routes are addressed by.
  final String ref;
  final bool isCase;
  final String title;

  /// The conversation's own `Open`/`Resolved`, null on the general thread,
  /// which is never presented as settled.
  final String? status;

  /// Support messages they have not read yet.
  final int unread;

  /// The last message's stamp (raw), its preview and which side wrote it --
  /// all null when nothing has been said in the conversation yet. Null is an
  /// empty conversation, never a quiet one. [lastText] is also null for a
  /// message with nothing to preview, which today only a picture is (the
  /// server previews one as "Image"), so the three can part company.
  final String? lastAt;
  final String? lastText;
  final String? lastFrom;

  /// The case this conversation is about, null on the general thread.
  final SupportCaseHeader? caseHeader;

  const SupportConversationSummary({
    required this.ref,
    required this.isCase,
    required this.title,
    required this.unread,
    this.status,
    this.lastAt,
    this.lastText,
    this.lastFrom,
    this.caseHeader,
  });

  factory SupportConversationSummary.fromJson(Map<String, dynamic> json) {
    final header = _object(json['case']);
    return SupportConversationSummary(
      ref: _str(json['ref']),
      isCase: json['kind'] == 'case',
      title: _str(json['title']),
      status: _text(json['status']),
      unread: _count(json['unread']),
      lastAt: _text(json['last_at']),
      lastText: _text(json['last_text']),
      lastFrom: _text(json['last_from']),
      caseHeader: header == null ? null : SupportCaseHeader.fromJson(header),
    );
  }
}

/// The most one support file may weigh, matching `CASE_FILE_MAX_BYTES`
/// (backend/main.py:364). It belongs here, beside [SupportService.uploadFile]
/// and the one route that enforces it, rather than on either of the two pages
/// that pick pictures: a page-level copy was a second place to forget the day
/// the cap moves, and having each page own its own made the two of them
/// import each other for a number neither route cares which page sent.
const int kCaseFileMaxBytes = 10 * 1024 * 1024;

/// A call to support that did not work, carrying the line to show for it.
///
/// One class, not an enum of cases: what a page does with a failure is show
/// [message] and, for the two answers that mean the screen is simply out of
/// date, check [status] -- a 409 on an appeal is "already appealed", a 404 is
/// a conversation that is no longer theirs. Neither is an error worth a red
/// snack, and neither can be told apart from the wording alone, because the
/// wording is the admins' to edit.
class SupportFailure implements Exception {
  /// Written for a traveller to read. The server's own `detail` wherever it
  /// sent one, so a rate limit explains itself in the words support chose.
  final String message;

  /// The status the answer carried, or null when no answer arrived at all --
  /// the one case where retrying the same request is the sensible offer. A
  /// refusal this call makes for the server, rather than waiting to be told,
  /// carries the status the server would have answered with, so a page cannot
  /// tell the two apart and does not have to.
  final int? status;

  const SupportFailure(this.message, {this.status});

  /// What a dead zone is called. A constant because the pages assert on it:
  /// "Check your connection" must never be said about a server that answered.
  static const String offlineMessage = 'Check your connection and try again.';

  /// Nothing came back: no answer, so nothing to quote.
  bool get offline => status == null;

  @override
  String toString() => 'SupportFailure($status): $message';
}

/// What one conversation's screen is built from: the header the list row
/// shows and the messages under it, as the messages route sends them
/// together.
typedef SupportThread = ({
  SupportConversationSummary conversation,
  List<SupportMessageItem> messages,
});

/// One reason a photo may be reported, as the admins have it. Only the key
/// and the label travel: what each reason does stays on the server.
typedef SupportCategory = ({String key, String label});

/// A picture that is up but not yet claimed: the token a report or a message
/// then names, and the size the server measured of the image it stored.
///
/// The size is the cleaned image's, not the file the phone picked -- the
/// server rotates it, caps its long edge and writes it again -- so a
/// thumbnail laid out from this matches what will come back. [width] and
/// [height] are null when it measured none: unknown, not zero.
typedef SupportUpload = ({String token, int? width, int? height, int bytes});

/// How long each half of an upload may take. Sixty seconds rather than the
/// thirty of [http.kRequestTimeout], for the reason visit_photos.dart gives
/// beside the same figure: a phone photo on a weak connection is several
/// hundred kilobytes going up, and a deadline that fits a JSON request calls
/// a slow hillside a dead zone.
///
/// Sending and then reading the answer are deadlined separately, as they are
/// there, so the whole call can take twice this before it gives up.
const Duration _uploadTimeout = Duration(seconds: 60);

/// The calls behind GoYo Chat Support.
///
/// Every one of them either answers with typed values or throws a
/// [SupportFailure] -- never a SocketException, a TimeoutException or an
/// http.ClientException, which are what a bus through a tunnel actually
/// raises and what a page would otherwise have to catch five times over.
///
/// Const, and the methods are instance methods, so a page can hold one as a
/// field and a test can hand it a stand-in.
class SupportService {
  const SupportService();

  /// What every call is sent through. Swappable for tests; in production the
  /// one pinned client, so the Bearer token, the TLS checks and the API
  /// telemetry still apply. A static field is built on first read, so a test
  /// that swaps it first never builds the real one.
  ///
  /// There is no header work anywhere below: secure_http attaches the session
  /// token to every request to our own API itself.
  @visibleForTesting
  static http.Client client = http.pinnedClient;

  /// The traveller's conversations, the general thread among them.
  Future<List<SupportConversationSummary>> conversations() async {
    final body = await _read(() => client
        .get(_url('/api/app/support/conversations'))
        .timeout(http.kRequestTimeout));
    return [
      for (final row in _rows(body, 'conversations'))
        SupportConversationSummary.fromJson(row),
    ];
  }

  /// One conversation and its last messages, oldest first. Asking is what
  /// marks support's messages in it read -- the server does that, not a
  /// second call from here.
  ///
  /// [ref] is `general` for the thread every account has, else the
  /// conversation's opaque name. One that is not theirs is a 404, the same as
  /// one that does not exist.
  Future<SupportThread> messages(String ref) async {
    final body = await _read(() => client
        .get(_url('${_conversation(ref)}/messages'))
        .timeout(http.kRequestTimeout));
    return (
      conversation:
          SupportConversationSummary.fromJson(_one(body, 'conversation')),
      messages: [
        for (final row in _rows(body, 'messages'))
          SupportMessageItem.fromJson(row),
      ],
    );
  }

  /// Write to support: words, files already uploaded, or both. Answers with
  /// the message as it was stored, which is what the thread then shows.
  ///
  /// How long a message may be is the server's judgement, not this one's: it
  /// knows SUPPORT_MAX_LEN and says so in its own words. An empty one is the
  /// exception -- there is nothing to send, and a request made only to be
  /// refused is a round trip spent to learn what we already knew.
  Future<SupportMessageItem> send(String ref,
      {String text = '', List<String> fileTokens = const []}) async {
    final words = text.trim();
    if (words.isEmpty && fileTokens.isEmpty) {
      throw const SupportFailure('Message is empty', status: 400);
    }
    final body = await _read(() => client
        .post(
          _url('${_conversation(ref)}/messages'),
          headers: const {'Content-Type': 'application/json'},
          body: json.encode({
            'text': words,
            // Left out rather than sent empty: nothing is claimed that is not
            // there, and the server reads an absent list as none.
            if (fileTokens.isNotEmpty) 'file_tokens': fileTokens,
          }),
        )
        .timeout(http.kRequestTimeout));
    return SupportMessageItem.fromJson(_one(body, 'message'));
  }

  /// The photo's owner appeals what was done in their case, once, while it is
  /// in force. The action is found on the server from the conversation, so no
  /// id is ever sent, and the answer carries nothing the screen needs: the
  /// refreshed thread does.
  Future<void> appeal(String ref, String text) async {
    await _answer(() => client
        .post(
          _url('${_conversation(ref)}/appeal'),
          headers: const {'Content-Type': 'application/json'},
          body: json.encode({'text': text}),
        )
        .timeout(http.kRequestTimeout));
  }

  /// The reasons a photo can be reported, in the order the admins set. The
  /// only call here that needs no session: it is read before signing in
  /// matters.
  Future<List<SupportCategory>> reportCategories() async {
    final body = await _read(() => client
        .get(_url('/api/app/report-categories'))
        .timeout(http.kRequestTimeout));
    return [
      for (final row in _rows(body, 'categories'))
        if (_str(row['key']).isNotEmpty &&
            _str(row['label']).trim().isNotEmpty)
          // A reason with no key cannot be reported under, so it is dropped
          // rather than offered as a choice that can only fail -- the same
          // rule a file with no ref gets. One with no label is dropped by the
          // same rule read the other way round: it can be chosen, and that is
          // worse. The popover would offer an icon with no words beside it,
          // and a report would go in under a reason the traveller could not
          // read. Trimmed, so a label of nothing but spaces counts as
          // none -- and `_text`, the top-level reader that would say the
          // same thing, is not reachable here: inside this class that name
          // is the static one that takes a Response.
          (key: _str(row['key']), label: _str(row['label']).trim()),
    ];
  }

  /// Send one picture ahead of the report or message that will claim it.
  ///
  /// The token the answer carries is what that report or message then names.
  /// Nothing is attached by uploading: a token nothing claims is swept after
  /// a day, so a traveller who picks a photo and then changes their mind
  /// leaves nothing behind.
  ///
  /// [filename] is metadata and nothing else -- the server reads the real
  /// type from the bytes -- so the default is simply a name that reads
  /// sensibly in the admins' file list.
  ///
  /// What may be sent is the server's judgement, as everywhere else here: it
  /// answers 400 for anything that is not a JPEG, PNG or WebP and for an
  /// image past its 10 MB cap, 413 when the whole request body passes the
  /// slightly larger limit the upload routes are given, and 429 past the
  /// hourly count. Each arrives as a [SupportFailure] carrying the words it
  /// chose.
  Future<SupportUpload> uploadFile(Uint8List bytes,
      {String filename = 'photo.jpg'}) async {
    final request =
        http.MultipartRequest('POST', _url('/api/app/support/files'))
          // The name the route's own `file` parameter binds to. Any other
          // name is a 422 the traveller can do nothing about.
          ..files.add(
              http.MultipartFile.fromBytes('file', bytes, filename: filename));
    // Multipart has to go through send(), which answers with a streamed
    // response rather than the http.Response the other five calls get. Both
    // halves are awaited inside one closure that hands back the whole
    // Response, so _read applies the same two rules as everywhere else -- a
    // transport failure becomes the connection line, a non-200 quotes the
    // server's detail -- with no second copy of either and no new helper.
    final body = await _read(() async {
      final streamed = await client.send(request).timeout(_uploadTimeout);
      return http.Response.fromStream(streamed).timeout(_uploadTimeout);
    });
    final token = _str(body['file_token']);
    // A 200 with no token is an unusable answer, not a sent picture: the
    // image is on the server and no report can ever claim it. Refusing says
    // so; drawing a tile for it would put a picture in the report that the
    // report does not carry.
    if (token.isEmpty) throw const SupportFailure(_serverLine, status: 200);
    return (
      token: token,
      width: _size(body['width']),
      height: _size(body['height']),
      bytes: _count(body['bytes']),
    );
  }

  Uri _url(String path) => Uri.parse('${ApiConfig.baseUrl}$path');

  String _conversation(String ref) =>
      '/api/app/support/conversations/${Uri.encodeComponent(ref)}';

  /// The response, or a [SupportFailure] for anything else.
  ///
  /// Only a transport failure becomes the connection line. A server that
  /// answers -- 502 with an HTML error page included -- is never called a dead
  /// zone: that mistake is the one json_body.dart was written to stop, and it
  /// cost a traveller a summit check-in that appeared and then vanished.
  Future<http.Response> _answer(Future<http.Response> Function() send) async {
    final http.Response res;
    try {
      res = await send();
    } catch (e) {
      if (e is TimeoutException ||
          e is IOException ||
          e is http.ClientException ||
          e is http.CertificatePinException) {
        throw const SupportFailure(SupportFailure.offlineMessage);
      }
      rethrow;
    }
    // Every one of these routes answers 200 or raises; anything else is a
    // refusal, and FastAPI puts the reason in `detail`.
    if (res.statusCode != 200) {
      final detail = detailFrom(_text(res));
      throw SupportFailure(detail.isEmpty ? _serverLine : detail,
          status: res.statusCode);
    }
    return res;
  }

  /// The answer's JSON object. A 200 that is not one is a failure the
  /// traveller is told about, because the alternative is a blank screen that
  /// reads as "there is nothing here".
  Future<Map<String, dynamic>> _read(
      Future<http.Response> Function() send) async {
    final res = await _answer(send);
    final body = decodeJsonMap(_text(res));
    if (body == null) throw const SupportFailure(_serverLine, status: 200);
    return body;
  }

  /// The answer's body as text, or empty when it cannot be read as any.
  ///
  /// `Response.body` decodes the bytes by the charset the answer claimed, and
  /// throws on bytes that are not that charset -- a mis-encoded page from
  /// something in the middle. Thrown from here it would leave this class, and
  /// every caller is written against "either typed values or a
  /// SupportFailure": the report sheet's fallback to the shipped reasons, for
  /// one, is reached by catching that and nothing else.
  static String _text(http.Response res) {
    try {
      return res.body;
    } on FormatException {
      return '';
    }
  }

  /// The objects in the answer's [key] list. A key that is not a list is the
  /// same kind of unusable 200 as a body that is not an object; a row that is
  /// not an object is dropped, because the rest of the list still reads.
  List<Map<String, dynamic>> _rows(Map<String, dynamic> body, String key) {
    final raw = body[key];
    if (raw is! List) throw const SupportFailure(_serverLine, status: 200);
    return [for (final row in raw) ?_object(row)];
  }

  /// The one object under [key], or an unusable-200 failure.
  Map<String, dynamic> _one(Map<String, dynamic> body, String key) {
    final found = _object(body[key]);
    if (found == null) throw const SupportFailure(_serverLine, status: 200);
    return found;
  }
}

/// What is said when the server answered but there is nothing to quote: an
/// HTML error page, or a 200 nothing could be read from. Deliberately not the
/// connection line -- the connection was fine.
const String _serverLine = 'Something went wrong at our end. Please try again.';

/// A string field that is always shown, empty when the server sent nothing a
/// string could be read from.
String _str(Object? value) => value is String ? value : '';

/// A string field whose absence means something, so a blank one is read as
/// absent too: a conversation with `last_text: ""` has nothing to preview.
String? _text(Object? value) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? null : text;
}

/// A count, never negative: it is drawn as a badge.
int _count(Object? value) {
  if (value is int) return value < 0 ? 0 : value;
  if (value is num && value.isFinite) {
    final n = value.toInt();
    return n < 0 ? 0 : n;
  }
  return 0;
}

/// A measured pixel size, or null for anything that is not one. `isFinite`
/// comes first: NaN passes every comparison, so `value > 0` alone would let it
/// through and lay a picture out at no size at all.
int? _size(Object? value) =>
    value is num && value.isFinite && value > 0 ? value.toInt() : null;

/// A nested object as a keyed map, or null when the server sent null or
/// something that is not an object. Rebuilt key by key rather than cast, so an
/// oddly-typed map is refused rather than thrown on.
Map<String, dynamic>? _object(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return {for (final e in value.entries) '${e.key}': e.value};
  return null;
}
