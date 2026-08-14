/// A first-pass language check that runs before a message is sealed.
///
/// The server filters intros and unencrypted chats, but it cannot read an
/// encrypted one — so for those this is the only automatic check there is.
/// It is deliberately understood as a courtesy, not a control: anyone willing
/// to modify the app can bypass it, which is why reporting and blocking carry
/// the real weight. What it does buy is stopping the ordinary case, where
/// someone types something in anger and would have regretted sending it.
///
/// Mirrors the server's list (main.py BANNED_WORDS) so behaviour does not
/// change depending on whether a conversation happens to be encrypted.
class MessageFilter {
  static const Set<String> _banned = {
    'fuck', 'shit', 'bitch', 'asshole', 'bastard', 'cunt', 'dick', 'pussy',
    'slut', 'whore', 'nigger', 'nigga', 'faggot', 'retard', 'rape', 'nazi',
    'porn', 'nude', 'hooker', 'escort', 'cocaine', 'heroin',
  };

  /// Normalises the substitutions people reach for first, so "sh1t" and
  /// "f*ck" are not treated as different words.
  static const Map<String, String> _leet = {
    '0': 'o', '1': 'i', '3': 'e', '4': 'a', '5': 's',
    '7': 't', '@': 'a', r'$': 's', '!': 'i',
  };

  static bool isInappropriate(String text) {
    var normalised = text.toLowerCase();
    _leet.forEach((from, to) => normalised = normalised.replaceAll(from, to));
    final tokens = normalised
        .replaceAll(RegExp(r'[^a-z]+'), ' ')
        .split(' ')
        .where((t) => t.isNotEmpty);

    for (final token in tokens) {
      if (_banned.contains(token)) return true;
      // Longer stems catch derived forms ("fucking", "sluts") without
      // flagging short words that merely start the same way.
      for (final word in _banned) {
        if (word.length >= 4 && token.startsWith(word)) return true;
      }
    }
    return false;
  }
}
