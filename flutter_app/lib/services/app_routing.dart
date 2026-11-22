import 'package:flutter/foundation.dart';

/// The tab a tapped notification leaves you on. [explore] is never a
/// notification's: an opened share link asks for it (services/share_links.dart),
/// with the spot itself waiting on ExploreFocus.
enum NotificationTarget { connect, profile, stay, explore }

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

  static void goToChat(int matchId) => openChatMatchId.value = matchId;
  static void goToChatsList() => openChatsList.value = true;

  static void consumeChat() => openChatMatchId.value = null;
  static void consumeChatsList() => openChatsList.value = false;
  static void consumeTab() => openTab.value = null;

  /// Publishes the chat intent a notification asks for and returns the tab it
  /// belongs on. It does not switch tabs itself: the caller does, because the
  /// bell and a push reach the shell by different routes.
  ///
  /// [matchId] may be an int or a numeric string — FCM delivers every data
  /// value as a string, and an int-only check sent every push to the Chats
  /// list instead of the conversation. A missing or unreadable id still lands
  /// on the Chats list rather than nowhere.
  static NotificationTarget openFromNotification(
      String? type, Object? matchId) {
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
      default:
        // Team notices are the message, so there is nowhere else to go. An
        // unknown type is from a newer server; guessing a screen is worse.
        return NotificationTarget.stay;
    }
  }
}
