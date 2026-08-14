import 'package:flutter/foundation.dart';

/// Where a tapped notification wants to go.
///
/// The notification centre lives on the Home tab, but the things it announces
/// live elsewhere — a chat is three levels inside the Connect tab. Passing a
/// callback down for each destination would mean threading one through every
/// page between them, so the tap publishes an intent here and the destination
/// picks it up.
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

  static void goToChat(int matchId) => openChatMatchId.value = matchId;
  static void goToChatsList() => openChatsList.value = true;

  static void consumeChat() => openChatMatchId.value = null;
  static void consumeChatsList() => openChatsList.value = false;
}
