/// What the server says about group chats, as typed values.
///
/// Every `fromJson` is total, for the reason support_service.dart gives: these
/// are read inside the builders that paint a chat, and one throw there blanks
/// the whole screen. What cannot be used at all, such as a message with no
/// number, is left out of its list and the rest still reads.
///
/// Times are kept as the server wrote them. `ServerTime` is what reads one.
library;

import '../trips/shared_trip.dart';

/// What the server allows (backend/social/groups.py). It is the one that holds
/// people to it. Open invitations count as people.
const int maxGroupPeople = 50;
const int maxGroupName = 60;

/// Somebody in a group, as the others in it are shown them: a first name, one
/// picture and their handle. Never an address.
class GroupPerson {
  final String id;
  final String name;

  /// Null when they have no picture. For `UserAvatar`, never a bare URL.
  final String? photoUrl;

  const GroupPerson({required this.id, required this.name, this.photoUrl});

  factory GroupPerson.fromJson(Map<String, dynamic> json) => GroupPerson(
        id: _str(json['public_id']),
        name: _str(json['name']),
        photoUrl: _text(json['photo_url']),
      );

  /// The friend in a row of the chat list, which has its own shape. Null when
  /// there is nobody in it to name to the server.
  static GroupPerson? fromMatch(Object? raw) {
    final other = _object(_object(raw)?['other']);
    final id = _str(other?['id']);
    if (other == null || id.isEmpty) return null;
    final images = _object(other['images']);
    return GroupPerson(
      id: id,
      name: _text(other['display_name']) ?? _str(other['first_name']),
      photoUrl: _text(images?['dp']) ?? _text(images?['main']),
    );
  }
}

/// The newest thing in a group, for its row in the chat list.
class GroupLastMessage {
  final int id;

  /// A line the server added, whose [text] is a code and not words.
  final bool system;
  final String? text;
  final bool encrypted;
  final int? keyVersion;
  final bool deleted;

  /// By somebody this traveller blocked: nothing of it is sent.
  final bool hidden;
  final bool mine;

  /// Who wrote it or, for a line the server added, whom it is about.
  final String? senderName;
  final String createdAt;

  const GroupLastMessage({
    required this.id,
    required this.system,
    required this.encrypted,
    required this.deleted,
    required this.hidden,
    required this.mine,
    required this.createdAt,
    this.text,
    this.keyVersion,
    this.senderName,
  });

  static GroupLastMessage? fromJson(Object? raw) {
    final json = _object(raw);
    final id = _id(json?['id']);
    if (json == null || id == null) return null;
    return GroupLastMessage(
      id: id,
      system: json['kind'] == 'system',
      text: json['text'] is String ? json['text'] as String : null,
      encrypted: json['encrypted'] == true,
      keyVersion: _id(json['key_version']),
      deleted: json['deleted'] == true,
      hidden: json['hidden'] == true,
      mine: json['mine'] == true,
      senderName: _text(json['sender_name']),
      createdAt: _str(json['created_at']),
    );
  }
}

/// A group this traveller is in.
class GroupSummary {
  final String ref;
  final String name;
  final String? photoUrl;
  final int people;
  final bool isAdmin;
  final bool muted;
  final int unread;

  /// Null when there is nothing they may see, or when the answer was about
  /// the group alone: only the list carries it.
  final GroupLastMessage? lastMessage;

  const GroupSummary({
    required this.ref,
    required this.name,
    required this.people,
    required this.isAdmin,
    this.photoUrl,
    this.muted = false,
    this.unread = 0,
    this.lastMessage,
  });

  /// Null without a [ref]: there would be no way to open it.
  static GroupSummary? fromJson(Object? raw) {
    final json = _object(raw);
    final ref = _str(json?['ref']);
    if (json == null || ref.isEmpty) return null;
    return GroupSummary(
      ref: ref,
      name: _str(json['name']),
      photoUrl: _text(json['photo_url']),
      people: _count(json['people']),
      isAdmin: json['role'] == 'admin',
      muted: json['muted'] == true,
      unread: _count(json['unread']),
      lastMessage: GroupLastMessage.fromJson(json['last_message']),
    );
  }
}

/// A group this traveller is out of, whose chat they still have to read, as far
/// as they were in it. Nothing in it is about the group as it is now.
class KeptGroup {
  final String ref;

  /// What it was called when they went.
  final String name;

  /// An admin took them out, and they did not go by themselves.
  final bool removed;
  final String leftAt;

  const KeptGroup({
    required this.ref,
    required this.name,
    required this.removed,
    required this.leftAt,
  });

  /// "You left", as the last line of the chat says too.
  String get how => removed ? 'You were removed' : 'You left';

  /// From the list, or with [ref] from a page of the chat.
  static KeptGroup? fromJson(Object? raw, {String? ref}) {
    final json = _object(raw);
    final its = ref ?? _str(json?['ref']);
    if (json == null || its.isEmpty) return null;
    return KeptGroup(
      ref: its,
      name: _text(json['name']) ?? 'Group',
      removed: json['how'] == 'removed',
      leftAt: _str(json['left_at']),
    );
  }
}

/// A group this traveller is invited to and has yet to answer.
class GroupInvitation {
  final String ref;
  final String name;
  final String? photoUrl;
  final int people;
  final String invitedAt;

  /// Null when whoever invited them is not to be shown, or is gone.
  final GroupPerson? invitedBy;

  /// Somebody they blocked is in the group, or sent this. Never who.
  final bool hasBlocked;

  const GroupInvitation({
    required this.ref,
    required this.name,
    required this.people,
    required this.invitedAt,
    required this.hasBlocked,
    this.photoUrl,
    this.invitedBy,
  });

  static GroupInvitation? fromJson(Object? raw) {
    final json = _object(raw);
    final ref = _str(json?['ref']);
    if (json == null || ref.isEmpty) return null;
    final by = _object(json['invited_by']);
    return GroupInvitation(
      ref: ref,
      name: _str(json['name']),
      photoUrl: _text(json['photo_url']),
      people: _count(json['people']),
      invitedAt: _str(json['invited_at']),
      invitedBy: by == null ? null : GroupPerson.fromJson(by),
      hasBlocked: json['has_blocked'] == true,
    );
  }
}

/// Everything the Chats page shows about groups.
class GroupList {
  final List<GroupSummary> groups;
  final List<GroupInvitation> invitations;

  /// Those they are out of and still have the chat of.
  final List<KeptGroup> kept;

  const GroupList({
    required this.groups,
    required this.invitations,
    this.kept = const [],
  });
}

class GroupMember {
  final GroupPerson person;
  final bool isAdmin;
  final bool me;

  /// This traveller blocked them. Nobody else is told.
  final bool blocked;

  const GroupMember({
    required this.person,
    required this.isAdmin,
    required this.me,
    required this.blocked,
  });

  /// Null without a handle: nothing could be done with the row, or said of it.
  static GroupMember? fromJson(Object? raw) {
    final json = _object(raw);
    if (json == null) return null;
    final person = GroupPerson.fromJson(json);
    if (person.id.isEmpty) return null;
    return GroupMember(
      person: person,
      isAdmin: json['role'] == 'admin',
      me: json['me'] == true,
      blocked: json['blocked'] == true,
    );
  }
}

/// One group with its people, as its details page shows it.
class GroupDetails {
  final GroupSummary group;

  /// When the silence ends. Null while [GroupSummary.muted] means that it lasts
  /// until they end it.
  final String? mutedUntil;
  final String createdAt;
  final List<GroupMember> members;

  /// Whose invitation is still open. Only ever filled in for an admin.
  final List<GroupPerson> invited;

  const GroupDetails({
    required this.group,
    required this.createdAt,
    required this.members,
    required this.invited,
    this.mutedUntil,
  });

  static GroupDetails? fromJson(Map<String, dynamic> json) {
    final group = GroupSummary.fromJson(json);
    if (group == null) return null;
    return GroupDetails(
      group: group,
      mutedUntil: _text(json['muted_until']),
      createdAt: _str(json['created_at']),
      members: _each(json['members'], GroupMember.fromJson),
      invited: _each(json['invited'], (raw) {
        final json = _object(raw);
        if (json == null) return null;
        final person = GroupPerson.fromJson(json);
        return person.id.isEmpty ? null : person;
      }),
    );
  }
}

/// One message in a group, or one line the server added.
class GroupMessage {
  /// Its number: messages are shown in this order, and asked for by it.
  final int id;

  /// A line the server added. Then [text] is a code such as `joined`, and
  /// [subject] whom it is about.
  final bool system;
  final bool mine;

  /// Null when their account is gone or not to be shown, and when [hidden].
  final GroupPerson? sender;
  final GroupPerson? subject;

  /// As it arrived, which for a traveller's words is sealed.
  final String? text;
  final bool encrypted;
  final int? keyVersion;
  final bool deleted;

  /// By somebody this traveller blocked: nothing of it is sent.
  final bool hidden;

  /// Changed after this traveller was out of the group, so neither the old
  /// words nor the new ones are sent.
  final bool changedAfter;

  /// What this phone called it when it sent it. Only on one's own.
  final String? clientId;

  /// The message it answers. Null too when that is from before they joined.
  final int? replyToId;
  final String createdAt;
  final String? editedAt;
  final int likes;

  /// Null when the server did not say, as for one that changed while the chat
  /// was open: what this phone knew already still holds.
  final bool? liked;

  /// The trip it carries, whose name [text] says too.
  final SharedTripCard? trip;

  const GroupMessage({
    required this.id,
    required this.system,
    required this.mine,
    required this.encrypted,
    required this.deleted,
    required this.hidden,
    required this.createdAt,
    required this.likes,
    this.sender,
    this.subject,
    this.text,
    this.keyVersion,
    this.clientId,
    this.replyToId,
    this.editedAt,
    this.liked,
    this.trip,
    this.changedAfter = false,
  });

  static GroupMessage? fromJson(Object? raw) {
    final json = _object(raw);
    final id = _id(json?['id']);
    if (json == null || id == null) return null;
    final sender = _object(json['sender']);
    final subject = _object(json['subject']);
    return GroupMessage(
      id: id,
      system: json['kind'] == 'system',
      mine: json['mine'] == true,
      sender: sender == null ? null : GroupPerson.fromJson(sender),
      subject: subject == null ? null : GroupPerson.fromJson(subject),
      text: json['text'] is String ? json['text'] as String : null,
      encrypted: json['encrypted'] == true,
      keyVersion: _id(json['key_version']),
      deleted: json['deleted'] == true,
      hidden: json['hidden'] == true,
      clientId: _text(json['client_id']),
      replyToId: _id(json['reply_to_id']),
      createdAt: _str(json['created_at']),
      editedAt: _text(json['edited_at']),
      likes: _count(json['likes']),
      liked: json['liked'] is bool ? json['liked'] as bool : null,
      trip: SharedTripCard.fromJson(json['trip']),
      changedAfter: json['changed_after'] == true,
    );
  }

  /// The same message with what this phone knows of its likes.
  GroupMessage withLiked(bool? liked, {int? likes}) => GroupMessage(
        id: id,
        system: system,
        mine: mine,
        sender: sender,
        subject: subject,
        text: text,
        encrypted: encrypted,
        keyVersion: keyVersion,
        deleted: deleted,
        hidden: hidden,
        clientId: clientId,
        replyToId: replyToId,
        createdAt: createdAt,
        editedAt: editedAt,
        likes: likes ?? this.likes,
        liked: liked,
        trip: trip,
        changedAfter: changedAfter,
      );
}

/// A stretch of a group's chat, oldest first.
class GroupPage {
  final List<GroupMessage> messages;

  /// Messages that are answered in [messages] without being among them.
  final Map<int, GroupMessage> replies;

  /// Whether there is more in the direction that was asked for.
  final bool hasMore;
  final int? lastReadId;

  /// Not null when they are out of the group, and these are the messages they
  /// kept.
  final KeptGroup? kept;

  const GroupPage({
    required this.messages,
    required this.replies,
    required this.hasMore,
    this.lastReadId,
    this.kept,
  });

  /// Null when there is no list of messages in it: that is an answer nothing
  /// can be read from, and not a chat with nothing in it.
  static GroupPage? fromJson(Map<String, dynamic> json, String ref) {
    if (json['messages'] is! List) return null;
    final replies = _object(json['replies']) ?? const {};
    return GroupPage(
      messages: _each(json['messages'], GroupMessage.fromJson),
      replies: {
        for (final m in _each(replies.values.toList(), GroupMessage.fromJson))
          m.id: m,
      },
      hasMore: json['has_more'] == true,
      lastReadId: _id(json['last_read_id']),
      kept: KeptGroup.fromJson(json['kept'], ref: ref),
    );
  }
}

/// What [read] makes of each row, without those it makes nothing of.
List<T> _each<T extends Object>(Object? raw, T? Function(Object?) read) =>
    [if (raw is List) for (final row in raw) ?read(row)];

String _str(Object? value) => value is String ? value : '';

/// A string whose absence means something, so a blank one counts as absent.
String? _text(Object? value) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? null : text;
}

/// A count, never negative: it is drawn as a badge.
int _count(Object? value) =>
    value is num && value.isFinite && value > 0 ? value.toInt() : 0;

/// A row's number. They start at 1, so nothing else is one.
int? _id(Object? value) => value is int && value > 0 ? value : null;

/// Rebuilt key by key, not cast, so an oddly typed map does not throw later.
Map<String, dynamic>? _object(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return {for (final e in value.entries) '${e.key}': e.value};
  return null;
}
