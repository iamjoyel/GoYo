import 'package:flutter/services.dart';

/// What a form field will accept, in one place.
///
/// The traveller card had almost none of this. The bio and the interest list
/// were capped and nothing else was, so the caps read as deliberate when they
/// were simply the two fields anyone had got round to. Everything else took
/// whatever was typed or pasted: a phone number of twenty-odd digits, a first
/// name the length of a paragraph, a job title with no end.
///
/// Worse, the server agreed. The traveller-card route never called
/// validate_phone, which every other phone entry point does, so the value went
/// to the database unchecked.
///
/// These numbers mirror the constants at the top of the Connect section in
/// backend/main.py. The client stops the typing, which is the kind thing to
/// do; the server is what actually holds, because a client is a suggestion.
class FieldLimits {
  FieldLimits._();

  /// A long real name, not a paragraph. Covers Nguyễn Thị Minh Khai and
  /// double-barrelled surnames with room to spare.
  static const int name = 40;

  /// Job title, employer, education, ethnicity, diet.
  static const int shortText = 60;

  static const int bio = 300;
  static const int locationName = 120;

  /// Digits only, excluding the country code, which is picked separately.
  ///
  /// The ITU caps a full international number at 15 digits including the
  /// country code, so 14 is the most a national number can be. Seven is the
  /// shortest number in real use.
  static const int phoneDigitsMax = 14;
  static const int phoneDigitsMin = 7;

  static const int interest = 24;
  static const int maxInterests = 8;
  static const int maxLanguages = 8;
}

/// Digits only. Nothing else reaches the field, pasted or typed.
///
/// `keyboardType: TextInputType.phone` is a hint about which keys to show, not
/// a restriction: it offers `*`, `#`, `+`, `-`, `,` and `;` of its own accord,
/// and a paste bypasses the keyboard entirely. The phone field had only the
/// hint.
final digitsOnly = FilteringTextInputFormatter.digitsOnly;

/// A person's name: letters, marks, spaces and the punctuation names really
/// contain. Excludes digits and symbols, so "J0hn!!!" cannot be saved.
///
/// Deliberately permissive about script -- it must accept any alphabet, and
/// `\p{L}` with unicode enabled does.
final nameCharacters = FilteringTextInputFormatter.allow(
  RegExp(r"[\p{L}\p{M} .'’-]", unicode: true),
);

/// Is this a plausible national phone number?
///
/// Returns null when it is fine, or a sentence explaining what is wrong.
/// Empty passes: the field is optional.
String? validatePhoneDigits(String digits) {
  final trimmed = digits.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.length < FieldLimits.phoneDigitsMin) {
    return 'That phone number looks too short.';
  }
  if (trimmed.length > FieldLimits.phoneDigitsMax) {
    return 'That phone number looks too long.';
  }
  return null;
}

/// Is this a usable name? Returns null when it is fine.
String? validateName(String value, {required String label, bool required = true}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return required ? '$label is required.' : null;
  }
  if (trimmed.length > FieldLimits.name) {
    return '$label is too long (${FieldLimits.name} characters max).';
  }
  // A name made only of punctuation passes the character filter but is not a
  // name -- "..." and "---" both got through.
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(trimmed)) {
    return '$label needs at least one letter.';
  }
  return null;
}
