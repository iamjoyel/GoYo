// Covers rebuildStartLocation: which base a rebuild (drag-reorder, swipe to
// remove, move to another day) sends as the v2 request's `start_location`.
//
// ItineraryGlobalState seeds its stay fields with an "Edinburgh Base" at
// 55.95/-3.20 that ONLY the wizard's location step ever replaces. Sending
// them regardless moved the base of every rebuilt trip to Edinburgh whatever
// city it was actually in — a Glasgow or London trip would be rescheduled
// around a point in Scotland it had never been given — and it also relabelled
// an Edinburgh trip's own start from the area name to "Edinburgh Base", which
// is how the bug was first spotted on a device.
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _tripFieldsTests();

  group('rebuildStartLocation', () {
    test('a base the traveller chose is sent as-is', () {
      final base = rebuildStartLocation(
        stayIsSet: true,
        stayLat: 48.8566,
        stayLon: 2.3522,
        stayName: 'Hôtel du Louvre',
        storedStartLocation: const {'lat': 55.95, 'lon': -3.20, 'name': 'old'},
      );

      expect(base, {
        'lat': 48.8566,
        'lon': 2.3522,
        'name': 'Hôtel du Louvre',
      });
    });

    test('a chosen base with no name still gets a usable label', () {
      final base = rebuildStartLocation(
        stayIsSet: true,
        stayLat: 48.8566,
        stayLon: 2.3522,
        stayName: '',
        storedStartLocation: null,
      );

      expect(base?['name'], 'Base');
    });

    test('an unchosen base never leaks the seeded Edinburgh placeholder', () {
      // The exact state a quick-built trip is in: the wizard was never
      // opened, so the stay fields still hold their seed values.
      final base = rebuildStartLocation(
        stayIsSet: false,
        stayLat: 55.95,
        stayLon: -3.20,
        stayName: 'Edinburgh Base',
        storedStartLocation: null,
      );

      // Null, not the placeholder: leaving the key out lets the planner fall
      // back to the area centre, exactly as it did on the first build.
      expect(base, isNull);
    });

    test("an unchosen base falls back to the trip's own stored one", () {
      final base = rebuildStartLocation(
        stayIsSet: false,
        stayLat: 55.95,
        stayLon: -3.20,
        stayName: 'Edinburgh Base',
        storedStartLocation: const {
          'lat': 55.8612,
          'lon': -4.2502,
          'name': 'Glasgow, Glasgow City',
        },
      );

      expect(base, {
        'lat': 55.8612,
        'lon': -4.2502,
        'name': 'Glasgow, Glasgow City',
      });
    });

    test('a malformed stored base is ignored rather than passed on', () {
      expect(
        rebuildStartLocation(
          stayIsSet: false,
          stayLat: 55.95,
          stayLon: -3.20,
          stayName: 'Edinburgh Base',
          storedStartLocation: 'Edinburgh',
        ),
        isNull,
      );
    });
  });
}

// Covers rebuildTripFields: what an edit (swipe to remove, drag-reorder, move
// to another day) sends so the planner rebuilds THIS trip, minus the change.
//
// QA A-06: one swipe took a 15-spot trip to 12, and every further swipe lost
// more. The rebuild sent the spots as one flat list, which the planner
// re-sliced into pace-sized days; it injected a 15-minute buffer per stop that
// a quick-built trip never had; and it dropped the day themes and the build
// mode. Each of those lost spots on its own.
void _tripFieldsTests() {
  ItineraryLeg spot(int id) => ItineraryLeg(type: 'spot', placeId: id);
  ItineraryLeg stay() => ItineraryLeg(type: 'stay');

  final days = [
    ItineraryDay(dayIndex: 0, date: '2026-09-17', theme: 'Old Town',
        legs: [stay(), spot(7), spot(5), stay()]),
    ItineraryDay(dayIndex: 1, date: '2026-09-18',
        legs: [stay(), spot(23), ItineraryLeg(type: 'meal'), spot(2), stay()]),
    ItineraryDay(dayIndex: 2, date: '2026-09-19', theme: 'West End',
        legs: [stay(), spot(1), stay()]),
  ];

  group('rebuildTripFields', () {
    test('keeps each day\'s own spots, minus only the one removed', () {
      final f = rebuildTripFields(days: days, stored: const {}, excludeSpotId: 5);

      expect(f['day_place_ids'], [
        [7],
        [23, 2],
        [1],
      ]);
      expect(f['must_see_ids'], [7, 23, 2, 1]);
    });

    test('carries every day\'s theme forward, including days without one', () {
      final f = rebuildTripFields(days: days, stored: const {});

      expect(f['day_themes'], ['Old Town', null, 'West End']);
    });

    test('replays the buffer and mode the trip was built with', () {
      final f = rebuildTripFields(
          days: days,
          stored: const {'extra_buffer_minutes': 10, 'mode': 'quick'});

      expect(f['extra_buffer_minutes'], 10);
      expect(f['mode'], 'quick');
    });

    test('invents no buffer or mode a quick-built trip never had', () {
      // A quick build stores neither, so the planner must apply the same
      // defaults it applied the first time -- not a 15-minute buffer per stop.
      final f = rebuildTripFields(days: days, stored: const {});

      expect(f.containsKey('extra_buffer_minutes'), isFalse);
      expect(f.containsKey('mode'), isFalse);
    });

    test('a legacy trip with no stored request keeps its 15-minute buffer', () {
      final f = rebuildTripFields(days: days, stored: null);

      expect(f['extra_buffer_minutes'], 15);
      expect(f.containsKey('mode'), isFalse);
    });
  });
}
