import 'package:flutter/foundation.dart';

/// The tab a tapped notification leaves you on. [explore] is never a
/// notification's: an opened share link asks for it (services/share_links.dart),
/// with the spot itself waiting on ExploreFocus. [support] is the Connect tab
/// too, with the conversation with us waiting on [AppRouting.openSupportRef];
/// it is its own value so that a caller can tell it apart from a chat with
/// another traveller. [sharedTrip] is a trip on top of whatever is open, waiting
/// on [AppRouting.openTripRef]. Never a notification's either are [tripLink],
/// for the link that waits on WaitingTripLink if there is one, and [planner],
/// for the + in a chat.
enum NotificationTarget {
  connect, profile, stay, explore, support, sharedTrip, tripLink, planner, //
}

/// Where a tapped notification wants to go.
///
/// The notification centre lives on the Home tab, but the things it announces
/// live elsewhere — a chat is three levels inside the Connect tab. Passing a
/// callback down for each destination would mean threading one through every
/// page between them, so the tap publishes an intent here and the destination
/// picks it up.
///
/// The same notification can also be tapped as a phone push, from outside the
/// app entirely. Both taps decide where to go through [openFromNotification],
/// so the bell and the shade cannot drift into sending one message to two
/// different places.
///
/// Intents are consumed once: whoever handles one clears it, so a rebuild
/// (rotation, theme change, coming back from another tab) does not re-navigate
/// somebody who has already arrived.
class AppRouting {
  AppRouting._();

  /// Switch to the Connect tab and open this conversation.
  static final ValueNotifier<int?> openChatMatchId = ValueNotifier(null);

  /// Switch to the Connect tab and show the Chats list (intros land here).
  static final ValueNotifier<bool> openChatsList = ValueNotifier(false);

  /// Switch the shell to this tab. The bell never sets it — Home already holds
  /// the shell's callbacks. A push tap has no page to call, and on a cold
  /// start the shell may not exist yet, so it leaves the tab here instead.
  static final ValueNotifier<NotificationTarget?> openTab =
      ValueNotifier(null);

  /// Switch to the Connect tab and open this conversation with us. The value
  /// is a conversation ref, not an id: 'general' for the one everybody has, or
  /// a case's own opaque name (backend/main.py:7842 sends it as `ref`).
  static final ValueNotifier<String?> openSupportRef = ValueNotifier(null);

  /// Switch to the Connect tab and open this group. The value is its ref.
  static final ValueNotifier<String?> openGroupRef = ValueNotifier(null);

  /// Open this trip, which they asked for with a link.
  static final ValueNotifier<String?> openTripRef = ValueNotifier(null);

  static void goToChat(int matchId) => openChatMatchId.value = matchId;
  static void goToChatsList() => openChatsList.value = true;
  static void goToSupport(String ref) => openSupportRef.value = ref;
  static void goToGroup(String ref) => openGroupRef.value = ref;

  static void consumeChat() => openChatMatchId.value = null;
  static void consumeChatsList() => openChatsList.value = false;
  static void consumeTab() => openTab.value = null;
  static void consumeSupport() => openSupportRef.value = null;
  static void consumeGroup() => openGroupRef.value = null;

  /// The trip that was asked for, which then is asked for no more.
  static String? takeTrip() {
    final ref = openTripRef.value;
    openTripRef.value = null;
    return ref;
  }

  /// Publishes the chat intent a notification asks for and returns the tab it
  /// belongs on. It does not switch tabs itself: the caller does, because the
  /// bell and a push reach the shell by different routes.
  ///
  /// [matchId] may be an int or a numeric string — FCM delivers every data
  /// value as a string, and an int-only check sent every push to the Chats
  /// list instead of the conversation. A missing or unreadable id still lands
  /// on the Chats list rather than nowhere.
  ///
  /// [kind] and [ref] are named and optional because the two callers that
  /// have shipped for months pass neither: a build that knows nothing about
  /// support must keep compiling and keep behaving exactly as it did.
  /// A support notification arrives in one of two shapes, both ending in
  /// [NotificationTarget.support] through [_openSupport]:
  ///  * a push, where `type` is 'support' and the ref is in `data['ref']`
  ///    (backend/push_service.py:155);
  ///  * a bell row, where `type` stays 'admin' so that an older build still
  ///    shows it as a plain notice, and `payload['kind']` is the
  ///    discriminator (backend/main.py:7838).
  ///
  /// What is about a group, and a request to connect, also has two shapes, of
  /// which only [kind] says what it is: 'intro' as a push, a type that older
  /// apps know and open the Chats list for, and 'admin' in the bell.
  ///
  /// A new connection that began with a link to a trip opens the trip, which
  /// [tripRef] names, and not the chat.
  static NotificationTarget openFromNotification(String? type, Object? matchId,
      {Object? kind, Object? ref, Object? tripRef}) {
    if (type == 'match' && tripRef is String && tripRef.isNotEmpty) {
      openTripRef.value = tripRef;
      return NotificationTarget.sharedTrip;
    }
    if (type == 'intro' || type == 'admin') {
      switch (kind) {
        case 'group_message' when ref is String && ref.isNotEmpty:
          goToGroup(ref);
          return NotificationTarget.connect;
        // Both wait at the top of that list for an answer. Of a group nobody
        // names, the list is as near as this can come.
        case 'group_message' || 'group_invite' || 'connection_request':
          goToChatsList();
          return NotificationTarget.connect;
      }
    }
    switch (type) {
      case 'match':
      case 'message':
        final id = matchId is int
            ? matchId
            : (matchId is String ? int.tryParse(matchId) : null);
        if (id != null) {
          goToChat(id);
        } else {
          goToChatsList();
        }
        return NotificationTarget.connect;
      case 'intro':
        // Intros live in the Chats list; there is no conversation to open yet.
        goToChatsList();
        return NotificationTarget.connect;
      case 'place_rejected':
        return NotificationTarget.profile;
      case 'support':
        // The push shape. Its ref reading is shared with the bell row below,
        // because two entry shapes for one destination must not grow two
        // different ideas of what a usable ref is.
        return _openSupport(ref);
      case 'admin':
        // The bell shape. Every admin row is a notice first, and only this
        // one kind is also a conversation. An admin row with no kind is an
        // ordinary team notice, and one with a kind this build has never
        // heard of comes from a newer server — both stay put, for the same
        // reason as the unknown type below: sending somebody who tapped a
        // team notice into a chat with us would be a regression in a path
        // that has shipped for months, and guessing a screen is worse than
        // leaving them on the notice, which carries the whole message.
        if (kind?.toString() == 'support_message') return _openSupport(ref);
        return NotificationTarget.stay;
      default:
        // Team notices are the message, so there is nowhere else to go. An
        // unknown type is from a newer server; guessing a screen is worse.
        return NotificationTarget.stay;
    }
  }

  /// Publishes the support intent both shapes share.
  ///
  /// A usable [ref] is a non-empty string, and nothing else. It arrives out of
  /// a JSON payload, so it may be absent, null, empty, or not a string at all;
  /// every one of those is refused and the tap stays put. Unlike a match id
  /// there is nothing to parse back: a ref is an opaque name the server always
  /// sends as text (FCM rejects a message whose data holds a non-string at
  /// all, backend/push_service.py:158), so a number here is not a ref written
  /// another way — it is a ref this build cannot make sense of.
  ///
  /// Refusing is deliberately not a fallback to 'general'. The general
  /// conversation is a real thread we read: somebody who tapped a notice about
  /// their own case would land in it and write their reply where nobody is
  /// looking for it. Staying put leaves them on the notice, which carries the
  /// text, with the conversation still one tap away under Get help.
  static NotificationTarget _openSupport(Object? ref) {
    if (ref is! String || ref.isEmpty) return NotificationTarget.stay;
    goToSupport(ref);
    return NotificationTarget.support;
  }
}
