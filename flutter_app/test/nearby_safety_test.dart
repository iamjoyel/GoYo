import 'package:flutter_app/services/nearby_safety.dart';
import 'package:flutter_test/flutter_test.dart';

/// The local checks a Nearby message passes before it is shown: text that
/// cannot misrepresent itself, and a plain warning on the three things scams
/// ask for. A warning never hides a message.
void main() {
  group('cleanText', () {
    test('removes bidi overrides that reorder what is displayed', () {
      expect(cleanText('invoice\u202Etxt.exe'), 'invoicetxt.exe');
    });

    test('removes control characters but keeps newlines', () {
      expect(cleanText('a\u0007b\nc'), 'ab\nc');
    });

    test('removes runs of invisible characters, keeps a single joiner', () {
      expect(cleanText('he\u200B\u200B\u200Bllo'), 'hello');
      expect(cleanText('👨\u200D👩'), '👨\u200D👩');
    });

    test('caps the length', () {
      expect(cleanText('x' * 1200).length, nearbyMessageMaxChars);
    });
  });

  group('warningsFor', () {
    final cases = <String, Set<NearbyWarning>>{
      'meet at the falls at 6?': {},
      'see https://example.com': {NearbyWarning.link},
      'go to www.example.com': {NearbyWarning.link},
      'my page is bit.ly/xyz': {NearbyWarning.link},
      'open 192.168.0.4 now': {NearbyWarning.link},
      'try cheaptickets.xyz': {NearbyWarning.link},
      'send me money for the bus': {NearbyWarning.money},
      'pay 500 rupees by UPI': {NearbyWarning.money},
      'it costs \$20': {NearbyWarning.money},
      'buy a gift card please': {NearbyWarning.money},
      'tell me the OTP you got': {NearbyWarning.code},
      'what is the verification code': {NearbyWarning.code},
      'share your password': {NearbyWarning.code},
      'send the code you received to bit.ly/x for 10 USD': {
        NearbyWarning.code,
        NearbyWarning.link,
        NearbyWarning.money,
      },
      'I loved the hiking trail': {},
      'the pinnacle viewpoint': {}, // "pin" only as a word
    };
    cases.forEach((text, want) {
      test('"$text"', () => expect(warningsFor(text), want));
    });
  });

  test('the code warning outranks the others', () {
    expect(
        warningCopy({NearbyWarning.link, NearbyWarning.code}),
        startsWith('Asks for a code'));
    expect(warningCopy({}), isNull);
  });
}
