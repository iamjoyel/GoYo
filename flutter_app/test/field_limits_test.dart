import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/field_limits.dart';

/// The traveller card accepted a phone number of any length or shape. Its
/// route never called validate_phone either, so "12345678901234567890" and a
/// line of punctuation both reached the database.
void main() {
  String filter(TextInputFormatter f, String input) => f
      .formatEditUpdate(
        TextEditingValue.empty,
        TextEditingValue(text: input),
      )
      .text;

  group('the phone field only takes digits', () {
    test('a pasted mess is reduced to its digits', () {
      expect(filter(digitsOnly, '+44 (0)7700-900 123'), '4407700900123');
      expect(filter(digitsOnly, 'call me!!'), '');
    });

    test('the characters the phone keyboard offers are still filtered', () {
      // TextInputType.phone volunteers these; it is a hint, not a restriction.
      expect(filter(digitsOnly, '*#+,;'), '');
    });
  });

  group('validatePhoneDigits', () {
    test('empty passes, because the field is optional', () {
      expect(validatePhoneDigits(''), isNull);
      expect(validatePhoneDigits('   '), isNull);
    });

    test('a normal national number passes', () {
      expect(validatePhoneDigits('7700900123'), isNull);
      expect(validatePhoneDigits('2025550147'), isNull);
    });

    test('the reported bug: more digits than any real number has', () {
      expect(validatePhoneDigits('12345678901234567890'), isNotNull);
      expect(validatePhoneDigits('12345678901234567890'),
          contains('too long'));
    });

    test('too short is caught as well', () {
      expect(validatePhoneDigits('12345'), contains('too short'));
    });

    test('the boundaries are real, not off by one', () {
      expect(validatePhoneDigits('1' * FieldLimits.phoneDigitsMin), isNull);
      expect(validatePhoneDigits('1' * FieldLimits.phoneDigitsMax), isNull);
      expect(validatePhoneDigits('1' * (FieldLimits.phoneDigitsMin - 1)),
          isNotNull);
      expect(validatePhoneDigits('1' * (FieldLimits.phoneDigitsMax + 1)),
          isNotNull);
    });

    test('the cap leaves room for the longest real number', () {
      // ITU E.164 allows 15 digits INCLUDING the country code, which is
      // chosen separately here.
      expect(FieldLimits.phoneDigitsMax, lessThanOrEqualTo(15));
      expect(FieldLimits.phoneDigitsMax, greaterThanOrEqualTo(10));
    });
  });

  group('the name fields', () {
    test('digits and symbols never reach the field', () {
      expect(filter(nameCharacters, 'J0hn!!!'), 'Jhn');
      expect(filter(nameCharacters, '<script>'), 'script');
    });

    test('real names survive intact, in any script', () {
      expect(filter(nameCharacters, "O'Brien-Smith"), "O'Brien-Smith");
      expect(filter(nameCharacters, 'Nguyễn Thị Minh'), 'Nguyễn Thị Minh');
      expect(filter(nameCharacters, 'Мария'), 'Мария');
      expect(filter(nameCharacters, '李明'), '李明');
    });

    test('a required name cannot be blank', () {
      expect(validateName('', label: 'First name'), contains('required'));
      expect(validateName('   ', label: 'First name'), contains('required'));
    });

    test('an optional name may be blank', () {
      expect(validateName('', label: 'Last name', required: false), isNull);
    });

    test('punctuation alone is not a name', () {
      // These pass the character filter, which is why the check is separate.
      expect(validateName('...', label: 'First name'), contains('letter'));
      expect(validateName('---', label: 'First name'), contains('letter'));
      expect(validateName("''", label: 'First name'), contains('letter'));
    });

    test('a paragraph is not a name', () {
      expect(validateName('a' * 200, label: 'First name'), contains('too long'));
    });

    test('a long real name still fits', () {
      expect(
          validateName('Maria Isabel Fernandez de la Cruz', label: 'Name'),
          isNull);
    });
  });

  test('the client caps match what the server will accept', () {
    // These mirror the constants in backend/main.py. If one moves, the other
    // has to move with it, or the client silently allows a value the server
    // rejects -- which is how the phone field got here.
    expect(FieldLimits.name, 40);
    expect(FieldLimits.shortText, 60);
    expect(FieldLimits.bio, 300);
    expect(FieldLimits.maxInterests, 8);
    expect(FieldLimits.maxLanguages, 8);
  });
}
