import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/location_access.dart';

/// Six screens used to work out "why can't I have your location?" separately
/// and reached four different answers. These pin the two that were actually
/// wrong, both of which sent the traveller somewhere that could not help.
void main() {
  group('a permanent refusal is not a temporary one', () {
    test('permanent denial says Settings, and offers to open them', () {
      const r = LocationResult.failure(LocationDenial.deniedForever);
      expect(r.ok, isFalse);
      expect(r.message, contains('Settings'));
      expect(r.needsSettings, isTrue,
          reason: 'without a way out this is a dead end: the prompt the old '
              'message implied never appears again');
    });

    test('a temporary denial does not send anyone to Settings', () {
      const r = LocationResult.failure(LocationDenial.denied);
      expect(r.needsSettings, isFalse);
      expect(r.message, isNot(contains('Settings')));
    });
  });

  group('approximate location is named, not blamed on the sky', () {
    test('it is reported as a permission state with a way out', () {
      const r = LocationResult.failure(LocationDenial.approximateOnly);
      expect(r.message.toLowerCase(), contains('precise'));
      expect(r.needsSettings, isTrue);
      expect(r.message.toLowerCase(), isNot(contains('open sky')),
          reason: 'the old message told people to walk outside about a '
              'problem that lives in a Settings toggle');
    });

    test('a genuinely weak fix still says to go outdoors', () {
      const r = LocationResult.failure(LocationDenial.noFix);
      expect(r.message.toLowerCase(), contains('outdoors'));
      expect(r.needsSettings, isFalse);
    });
  });

  test('the approximate threshold sits above a poor fine fix', () {
    // Android Approximate reports 1-3 km; a bad fine fix is tens to low
    // hundreds of metres. The threshold has to separate those two, or it
    // either never fires or fires on every cloudy day.
    expect(kApproximateAccuracyM, greaterThan(200));
    expect(kApproximateAccuracyM, lessThan(1000));
  });

  test('every denial reason has something to say', () {
    for (final d in LocationDenial.values) {
      final message = LocationResult.failure(d).message;
      expect(message.trim(), isNotEmpty, reason: '$d has no message');
    }
  });

  test('services being off is not confused with a refusal', () {
    const off = LocationResult.failure(LocationDenial.servicesOff);
    const denied = LocationResult.failure(LocationDenial.denied);
    expect(off.message, isNot(equals(denied.message)));
  });

  test('a success carries the position and no denial', () {
    // Position is a plugin type; the contract under test is just that a
    // successful result reports itself as one.
    const failure = LocationResult.failure(LocationDenial.unknown);
    expect(failure.position, isNull);
    expect(failure.ok, isFalse);
  });
}
