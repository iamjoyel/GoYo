/// The words for what a group shows without anybody having written it.
library;

import '../services/connect_crypto.dart';
import 'group_api.dart';
import 'group_models.dart';

/// What a line the server added says. It sends a code, so that the words can
/// change without the messages.
///
/// [name] is whom it is about, null when their account is gone; [you] when that
/// is the reader. What GoYo's moderators did is about nobody, and says so.
String groupEventLine(String? code, {String? name, bool you = false}) {
  final who = you ? 'You' : name ?? 'Someone';
  final are = you ? 'are' : 'is';
  final were = you ? 'were' : 'was';
  return switch (code) {
    'created' => '$who created the group',
    'joined' => '$who joined',
    'left' => '$who left',
    'removed' => '$who $were removed',
    'made_admin' => '$who $are now an admin',
    'unmade_admin' => '$who $are no longer an admin',
    'renamed' => '$who changed the group name',
    'photo' => '$who changed the group photo',
    'goyo_renamed' => 'GoYo reset the group name',
    'goyo_photo_removed' => 'GoYo removed the group photo',
    'goyo_closed' => 'GoYo closed the group',
    // From a newer server.
    _ => 'The group was updated',
  };
}

/// Instead of the words of somebody the reader blocked, who is not named.
const String groupHiddenLine = 'Message from someone you blocked';

const String groupDeletedLine = 'Message deleted';

/// Instead of words that were changed after the reader was out of the group.
const String groupChangedLine = 'Edited after you left';

/// {a group's ref: its line in the chat list}, with the words opened. A group
/// whose words cannot be read says that, and the others still say theirs.
Future<Map<String, String>> groupPreviews(List<GroupSummary> groups) async {
  final lines = await Future.wait(groups.map(_preview));
  return {for (final (i, group) in groups.indexed) group.ref: lines[i]};
}

Future<String> _preview(GroupSummary group) async {
  final last = group.lastMessage;
  if (last == null) return 'No messages yet';
  // Never asks: whoever opened the tab was asked then.
  if (!ConnectCrypto.isUnlocked) return 'Locked';
  if (last.system) {
    return groupEventLine(last.text, name: last.senderName, you: last.mine);
  }
  if (last.hidden) return groupHiddenLine;
  if (last.deleted) return groupDeletedLine;
  var words = last.text ?? '';
  if (last.encrypted) {
    try {
      words = await ConnectCrypto.decryptGroup(
              group.ref, last.keyVersion ?? 0, words) ??
          'Encrypted message';
    } on ConnectLockedException {
      return 'Locked';
    } on GroupFailure {
      words = 'Encrypted message';
    }
  }
  return '${last.mine ? 'You' : last.senderName ?? 'Someone'}: $words';
}
