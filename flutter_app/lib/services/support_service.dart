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
library;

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
