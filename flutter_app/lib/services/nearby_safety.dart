/// What Offline Nearby checks in a message before showing it, on the phone.
///
/// Two jobs, both local because there may be no network:
///  * [cleanText] removes what can make text lie about itself: control
///    characters, bidi overrides that reorder what is displayed (an "exe"
///    shown as "txt"), and invisible characters.
///  * [warningsFor] spots the three things scams ask for -- a link to follow,
///    money, a code or password -- so the chat can say so. A warning never
///    hides or blocks a message: the person reads it and decides.
///
/// Messages are always shown as plain text; nothing here makes a link
/// tappable, and the chat never fetches a preview.
library;

enum NearbyWarning { link, money, code }

const int nearbyMessageMaxChars = 1000;

/// A nickname heard over Bluetooth: one line, and short enough that it
/// cannot push a row's buttons off the screen.
const int nearbyNameMaxChars = 40;

// C0 and C1 controls, except tab, newline and carriage return.
final RegExp _controls =
    RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]');
final RegExp _bidi = RegExp('[\u202A-\u202E\u2066-\u2069\u200E\u200F\u061C]');
// Invisible and never needed in a chat message.
final RegExp _zeroWidth = RegExp('[\u200B\u2060\uFEFF]');
// The joiners are needed one at a time (emoji sequences, Persian and Indic
// scripts); a run of them is padding.
final RegExp _joinerRun = RegExp('[\u200C\u200D]{2,}');

/// [s] without the characters that let text misrepresent itself, capped at
/// [nearbyMessageMaxChars].
String cleanText(String s) {
  var t = s
      .replaceAll(_controls, '')
      .replaceAll(_bidi, '')
      .replaceAll(_zeroWidth, '')
      .replaceAll(_joinerRun, '');
  final runes = t.runes.toList();
  if (runes.length > nearbyMessageMaxChars) {
    t = String.fromCharCodes(runes.take(nearbyMessageMaxChars));
  }
  return t.trim();
}

/// A nickname as it may be shown: [cleanText], on one line, at most
/// [nearbyNameMaxChars].
String cleanName(String s) {
  var t = cleanText(s).replaceAll(RegExp(r'\s+'), ' ');
  final runes = t.runes.toList();
  if (runes.length > nearbyNameMaxChars) {
    t = String.fromCharCodes(runes.take(nearbyNameMaxChars));
  }
  return t.trim();
}

final RegExp _link = RegExp(
  r'(https?://|\bwww\.)'
  r'|\b(?:\d{1,3}\.){3}\d{1,3}\b'
  r'|\bxn--'
  r'|\b(?:bit\.ly|tinyurl\.com|t\.co|goo\.gl|is\.gd|cutt\.ly|rb\.gy|t\.me|wa\.me)\b'
  r'|\b[a-z0-9-]{2,}\.(?:com|net|org|io|app|info|xyz|link|top|site|online|ru|cn)\b'
  // Endings that are also words count only with a path after them, or a
  // missed space ("Sure.In 5 minutes") would read as a link.
  r'|\b[a-z0-9-]{2,}\.(?:co|me|in|ly)/',
  caseSensitive: false,
);

final RegExp _money = RegExp(
  r'\b(?:upi|paytm|gpay|google pay|phonepe|paypal|venmo|western union|moneygram'
  r'|bitcoin|btc|usdt|crypto|gift ?cards?|bank account|bank details|iban'
  r'|(?:bank|wire|money) transfer|transfer (?:the )?(?:money|funds|cash)'
  r'|send (?:me )?money|lend me|loan)\b'
  r'|[\$€£₹]\s?\d'
  r'|\b\d+\s?(?:usd|eur|gbp|inr|rs\.?|rupees|dollars|euros|bucks)\b',
  caseSensitive: false,
);

final RegExp _code = RegExp(
  r'\b(?:otp|one[- ]time (?:pass(?:word|code)?|code)|verification code'
  r'|security code|login code|the code you (?:got|received)|cvv)\b'
  // A password or PIN only when someone is asked for it -- "share your
  // password", not "is the wifi password on the wall?".
  r'|\b(?:send|share|tell|give|text|forward)\b[^.?!\n]{0,25}\b(?:pin|password|passcode|code)\b'
  r'|\byour\s+(?:pin|password|passcode)\b',
  caseSensitive: false,
);

/// The scam signals in [text], if any.
Set<NearbyWarning> warningsFor(String text) => {
      if (_link.hasMatch(text)) NearbyWarning.link,
      if (_money.hasMatch(text)) NearbyWarning.money,
      if (_code.hasMatch(text)) NearbyWarning.code,
    };

/// One plain sentence for the strongest warning in [w], or null.
String? warningCopy(Set<NearbyWarning> w) {
  if (w.contains(NearbyWarning.code)) {
    return 'Asks for a code or password. Never share one — GoYo will never ask.';
  }
  if (w.contains(NearbyWarning.money)) {
    return 'Mentions money. Be careful with payments to people you just met.';
  }
  if (w.contains(NearbyWarning.link)) {
    return "Contains a link. It isn't opened for you — check it before visiting.";
  }
  return null;
}
