// Covers how a day's legs are laid out on the timeline.
//
// Found on a device: a Glasgow trip (an area with no approved spots yet)
// showed "START FROM 9:00 am" and then nothing at all until an "Open time"
// block at 1:15 pm -- while the summary said the trip had 3 meals. Both the
// morning free block and the lunch were dropped on the floor.
//
// The cause: everything before the FIRST spot landed in bucket -1, which no
// render path ever visits, and the trailing-free slot kept only the last free
// leg it saw. A day with no spots has nothing but those.
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';

ItineraryLeg _leg(String type, {String? name, String? meal}) =>
    ItineraryLeg(type: type, name: name ?? type, meal: meal);

void main() {
  _dayThemeTests();
  group('layoutDayLegs', () {
    test('a day with no spots still shows its meal and its free time', () {
      // The Glasgow case, exactly.
      final layout = layoutDayLegs([
        _leg('stay', name: 'Base'),
        _leg('free', name: 'Free time'),
        _leg('meal', name: 'Lunch', meal: 'lunch'),
        _leg('free', name: 'Open time'),
        _leg('travel'),
        _leg('stay', name: 'Base'),
      ]);

      final shown = [
        ...layout.leading.map((l) => l.name),
        if (layout.trailingFree != null) layout.trailingFree!.name,
      ];
      expect(shown, contains('Lunch'));
      expect(shown, contains('Free time'));
      expect(shown, contains('Open time'));
    });

    test('legs before the first spot are not silently dropped', () {
      final layout = layoutDayLegs([
        _leg('stay'),
        _leg('meal', name: 'EarlyLunch', meal: 'lunch'),
        _leg('spot', name: 'A'),
      ]);

      expect(layout.leading.map((l) => l.name), ['EarlyLunch']);
    });

    test('legs after a spot hang off that spot, in the order they happen', () {
      final layout = layoutDayLegs([
        _leg('spot', name: 'A'),
        _leg('break', name: 'Break at A'),
        _leg('meal', name: 'Lunch', meal: 'lunch'),
        _leg('spot', name: 'B'),
        _leg('break', name: 'Break at B'),
      ]);

      expect(layout.afterSpot[0]!.map((l) => l.name),
          ['Break at A', 'Lunch']);
      expect(layout.afterSpot[1]!.map((l) => l.name), ['Break at B']);
    });

    test('dinner closes the day rather than hanging off a stop', () {
      final layout = layoutDayLegs([
        _leg('spot', name: 'A'),
        _leg('meal', name: 'Dinner', meal: 'dinner'),
      ]);

      expect(layout.dinner?.name, 'Dinner');
      expect(layout.afterSpot[0], isNull);
    });

    test('the last free block is the closing one', () {
      final layout = layoutDayLegs([
        _leg('spot', name: 'A'),
        _leg('free', name: 'Open time'),
      ]);

      expect(layout.trailingFree?.name, 'Open time');
    });

    test('an entirely empty day does not throw', () {
      final layout = layoutDayLegs([]);

      expect(layout.leading, isEmpty);
      expect(layout.afterSpot, isEmpty);
      expect(layout.trailingFree, isNull);
      expect(layout.dinner, isNull);
    });

    test('travel and base legs are laid out elsewhere, not here', () {
      final layout = layoutDayLegs([
        _leg('stay'), _leg('travel'), _leg('spot', name: 'A'), _leg('travel'),
      ]);

      expect(layout.leading, isEmpty);
      expect(layout.afterSpot, isEmpty);
    });
  });
}

void _dayThemeTests() {
  group('day district name', () {
    test('a named district survives the wire and a save/reload', () {
      final day = ItineraryDay.fromJson({
        'day_index': 0,
        'date': '2026-07-01',
        'legs': const [],
        'theme': '  Old Town  ',
      });
      expect(day.theme, 'Old Town');
      // Saved plans are re-read from their own JSON, so the name must round-trip.
      expect(ItineraryDay.fromJson(day.toJson()).theme, 'Old Town');
    });

    test('an unnamed day is null rather than an empty label', () {
      for (final raw in [null, '', '   ']) {
        final day = ItineraryDay.fromJson({
          'day_index': 0,
          'date': '2026-07-01',
          'legs': const [],
          if (raw != null) 'theme': raw,
        });
        expect(day.theme, isNull);
        expect(day.toJson().containsKey('theme'), isFalse);
      }
    });
  });
}
