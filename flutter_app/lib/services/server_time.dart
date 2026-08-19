/// Turning the server's timestamps into the traveller's own clock.
///
/// The backend stamps rows with `datetime.now()` on a machine that runs in
/// UTC, and writes them as `"2026-08-19 15:00:14"` — no zone marker at all.
/// Dart's [DateTime.parse] reads a string like that as **local** time, so in
/// the UK during BST every message showed an hour early.
///
/// That was not only cosmetic. The chat measures the ten-minute edit window
/// with the same value, so a message sent a moment ago looked an hour old and
/// Edit and Delete never appeared. One misread timestamp, two bugs.
///
/// Everything that reads a server time goes through here so the two cannot
/// drift apart again.
class ServerTime {
  ServerTime._();

  /// Parse a server timestamp as the UTC it actually is.
  ///
  /// Appending `Z` is what tells Dart the value is UTC rather than local.
  /// Values that already carry a zone (`…Z`, `+01:00`) are passed through, so
  /// this keeps working if the API ever starts sending ISO-8601 with offsets.
  static DateTime? parse(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return null;

    // A date with no time is a calendar date, not an instant — a join date,
    // say. Pushing it through UTC would move it a day backwards for anyone
    // west of Greenwich, so it is read as-is and never converted.
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
      return DateTime.tryParse(s);
    }

    final hasZone =
        s.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(s);
    final normalised = hasZone ? s : '${s.replaceFirst(' ', 'T')}Z';
    return DateTime.tryParse(normalised)?.toLocal();
  }

  /// "16:04" in the traveller's own timezone, or '' if there is no usable
  /// timestamp.
  ///
  /// Returns empty rather than throwing: a locally-appended message can carry
  /// a shape the server never sent, and a substring on a short string throws
  /// inside the list builder that paints the whole conversation.
  static String clock(dynamic raw) {
    final t = parse(raw);
    if (t == null) return '';
    return '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
  }

  /// "19 Aug" — for anything that needs a day rather than a time of day.
  static String day(dynamic raw) {
    final t = parse(raw);
    if (t == null) return '';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${t.day} ${months[t.month - 1]}';
  }

  /// How long ago something happened, from the device's clock.
  static Duration? since(dynamic raw) {
    final t = parse(raw);
    return t == null ? null : DateTime.now().difference(t);
  }
}
