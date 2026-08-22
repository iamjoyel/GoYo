// Covers the travel card between two stops: what it says, and when the
// "walkable" chip is honest.
//
// The card printed the literal word "walkable" on EVERY travel leg -- it was
// a hardcoded string shown whenever the leg carried any note at all, and on a
// v2 plan every leg does. Worse, the note it ignored was the distance itself
// ("5.5 km by driving (estimate)"), so a 5.5 km drive rendered as
// "10 min drive · walkable" and the distance the traveller wanted was thrown
// away. The v2 leg now carries distance_km as a number; these pin what the
// card does with it.
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('travelBadgeText', () {
    test('leads with the distance, then the duration and mode', () {
      expect(
        travelBadgeText(distanceKm: 5.5, durationMinutes: 10, modeName: 'drive'),
        '5.5 km · 10 min drive',
      );
    });

    test('a sub-kilometre hop keeps one decimal rather than rounding to zero', () {
      expect(
        travelBadgeText(distanceKm: 0.3, durationMinutes: 4, modeName: 'walk'),
        '0.3 km · 4 min walk',
      );
    });

    test('an older plan with no distance still reads correctly', () {
      // v1 legs, and any leg the router could not measure.
      expect(
        travelBadgeText(distanceKm: null, durationMinutes: 10, modeName: 'drive'),
        '10 min drive',
      );
    });

    test('with neither figure it names the mode alone, never an empty chip', () {
      expect(
        travelBadgeText(distanceKm: null, durationMinutes: null, modeName: 'drive'),
        'drive',
      );
    });
  });

  group('isWalkableHop', () {
    test('a short hop between two stops is walkable', () {
      expect(isWalkableHop(distanceKm: 0.3, mode: 'driving'), isTrue);
    });

    test('a 5.5 km drive is not -- this is the bug that was shipped', () {
      expect(isWalkableHop(distanceKm: 5.5, mode: 'driving'), isFalse);
    });

    test('a leg already on foot does not advertise that it is walkable', () {
      // Saying "walkable" about a walk is noise, not information.
      expect(isWalkableHop(distanceKm: 0.3, mode: 'walking'), isFalse);
      expect(isWalkableHop(distanceKm: 0.3, mode: 'walk'), isFalse);
    });

    test('an unmeasured leg claims nothing', () {
      expect(isWalkableHop(distanceKm: null, mode: 'driving'), isFalse);
    });

    test('the threshold is a real boundary, not a coincidence', () {
      expect(isWalkableHop(distanceKm: 1.2, mode: 'driving'), isTrue);
      expect(isWalkableHop(distanceKm: 1.3, mode: 'driving'), isFalse);
    });
  });
}
