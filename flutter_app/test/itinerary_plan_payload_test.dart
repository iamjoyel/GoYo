// Covers buildItineraryPlanPayload (task D7): the pure function that maps
// the wizard's collected state onto the v2 planner's request shape (see
// backend/itinerary/requirements.py's build_requirements for the contract
// this mirrors). No widget tree, BuildContext, or network involved -- just
// state in, JSON-ready map out -- so these fixtures cover the mapping logic
// that's easy to get subtly wrong: environment->interest merging,
// mobility/dietary need splitting, must-see ID unioning, day-window
// pairing, and date/time formatting.
import 'package:flutter/material.dart';
import 'package:flutter_app/itinerary_wizard.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _spotSplitTests();

  group('buildItineraryPlanPayload', () {
    Map<String, dynamic> call({
      Set<String> interests = const {},
      Set<String> environments = const {},
      Set<String> travelNeeds = const {},
      Set<int> mustSeeIds = const {},
      Set<int> selectedIds = const {},
      Set<int> avoidIds = const {},
      bool structured = false,
      String party = 'solo',
      List<Map<String, dynamic>?> dayStartLocs = const [null, null, null],
      List<Map<String, dynamic>?> dayEndLocs = const [null, null, null],
      double? areaLat,
      double? areaLon,
    }) {
      return buildItineraryPlanPayload(
        areaName: 'Edinburgh',
        areaOsmType: 'relation',
        areaOsmId: 20983,
        areaBbox: const [55.9, 55.98, -3.3, -3.1],
        areaLat: areaLat,
        areaLon: areaLon,
        startDate: DateTime(2026, 7, 1),
        endDate: DateTime(2026, 7, 3),
        dayStartTimes: const [
          TimeOfDay(hour: 9, minute: 0),
          TimeOfDay(hour: 8, minute: 30),
          TimeOfDay(hour: 10, minute: 0),
        ],
        dayEndTimes: const [
          TimeOfDay(hour: 18, minute: 0),
          TimeOfDay(hour: 17, minute: 30),
          TimeOfDay(hour: 20, minute: 0),
        ],
        dayStartLocs: dayStartLocs,
        dayEndLocs: dayEndLocs,
        startLocation: const {'lat': 55.95, 'lon': -3.20, 'name': 'Base'},
        endLocation: const {'lat': 55.95, 'lon': -3.20, 'name': 'Base'},
        pace: 'balanced',
        travelMode: 'walking',
        budgetLevel: 'high',
        interests: interests,
        environments: environments,
        environmentInterests: const {
          'outdoors': ['Mountain', 'Waterfall', 'Campsite'],
          'city': ['Restaurant', 'Cafe', 'Bar'],
        },
        party: party,
        travelNeeds: travelNeeds,
        mustSeeIds: mustSeeIds,
        selectedIds: selectedIds,
        avoidIds: avoidIds,
        includeMeals: true,
        structured: structured,
        extraBufferMinutes: 15,
      );
    }

    test('maps area, dates and locations field-for-field', () {
      final payload = call();

      expect(payload['area'], {
        'name': 'Edinburgh',
        'osm_type': 'relation',
        'osm_id': 20983,
        'bbox': const [55.9, 55.98, -3.3, -3.1],
      });
      expect(payload['start_date'], '2026-07-01');
      expect(payload['end_date'], '2026-07-03');
      expect(payload['start_location'], {'lat': 55.95, 'lon': -3.20, 'name': 'Base'});
      expect(payload['end_location'], {'lat': 55.95, 'lon': -3.20, 'name': 'Base'});
      expect(payload['pace'], 'balanced');
      expect(payload['travel_mode'], 'walking');
      expect(payload['budget_level'], 'high');
      expect(payload['include_meals'], true);
      expect(payload['extra_buffer_minutes'], 15);
    });

    test('sends the area\'s own coordinates, so the trip can start in town', () {
      // Without them the planner falls back to the bbox midpoint, which for
      // Edinburgh is in Colinton -- every trip drove 7 km in and out.
      final payload = call(areaLat: 55.9533, areaLon: -3.1884);

      final area = payload['area'] as Map<String, dynamic>;
      expect(area['lat'], 55.9533);
      expect(area['lon'], -3.1884);
    });

    test('omits the coordinates when the area has none, rather than sending null', () {
      // The backend reads a missing centre as "use the bbox"; a null key would
      // be a second, undocumented way of saying the same thing.
      final area = call()['area'] as Map<String, dynamic>;
      expect(area.containsKey('lat'), isFalse);
      expect(area.containsKey('lon'), isFalse);
    });

    test('pairs each day\'s own start/end time into day_windows, in order', () {
      final payload = call();

      expect(payload['day_windows'], [
        ['09:00', '18:00'],
        ['08:30', '17:30'],
        ['10:00', '20:00'],
      ]);
    });

    test('widens interests with every selected environment\'s tags, deduped', () {
      final payload = call(
        interests: {'Museum', 'Cafe'}, // Cafe also comes from 'city' below
        environments: {'outdoors', 'city'},
      );

      final result = Set<String>.from(payload['interests'] as List);
      expect(result, {'Museum', 'Cafe', 'Mountain', 'Waterfall', 'Campsite', 'Restaurant', 'Bar'});
    });

    test('splits travel needs into mobility_needs vs dietary_needs', () {
      final payload = call(travelNeeds: {
        'Wheelchair accessible',
        'Traveling with kids',
        'Vegan',
        'Halal',
      });

      expect(
        Set<String>.from(payload['mobility_needs'] as List),
        {'Wheelchair accessible', 'Traveling with kids'},
      );
      expect(
        Set<String>.from(payload['dietary_needs'] as List),
        {'Vegan', 'Halal'},
      );
    });

    test('travel needs with nothing selected produce two empty lists', () {
      final payload = call();

      expect(payload['mobility_needs'], isEmpty);
      expect(payload['dietary_needs'], isEmpty);
    });

    test('folds carried-over selections into must_see_ids alongside real must-sees', () {
      final payload = call(
        mustSeeIds: {1, 2},
        selectedIds: {2, 3}, // 2 overlaps -- must not duplicate
      );

      expect(Set<int>.from(payload['must_see_ids'] as List), {1, 2, 3});
    });

    test('avoid_ids always wins: an id marked avoid is dropped from must_see_ids '
        'even if it was also must-see or carried over', () {
      final payload = call(
        mustSeeIds: {1, 2},
        selectedIds: {3},
        avoidIds: {2, 3},
      );

      expect(Set<int>.from(payload['must_see_ids'] as List), {1});
      expect(Set<int>.from(payload['avoid_ids'] as List), {2, 3});
    });

    test('structured trips use the whole day; flexible trips keep 30% free', () {
      expect(call(structured: true)['free_time_ratio'], 0.0);
      expect(call(structured: false)['free_time_ratio'], 0.3);
    });

    test('party is wrapped as {type: ...}, the shape the backend passes through as-is', () {
      final payload = call(party: 'family');
      expect(payload['party'], {'type': 'family'});
    });

    test('day_locations is all null when no day has a start/end override', () {
      final payload = call();
      expect(payload['day_locations'], [null, null, null]);
    });

    test('day_locations carries a day\'s start-only override, an end-only override on '
        'another day, and null for a day with neither', () {
      final payload = call(
        dayStartLocs: [
          {'lat': 55.94, 'lon': -3.19, 'name': 'Airport'},
          null,
          null,
        ],
        dayEndLocs: [
          null,
          {'lat': 55.90, 'lon': -3.30, 'name': 'Old Town'},
          null,
        ],
      );

      expect(payload['day_locations'], [
        {
          'start': {'lat': 55.94, 'lon': -3.19, 'name': 'Airport'},
        },
        {
          'end': {'lat': 55.90, 'lon': -3.30, 'name': 'Old Town'},
        },
        null,
      ]);
    });

    test('day_locations carries both start and end on the same day when both are overridden', () {
      final payload = call(
        dayStartLocs: [
          null,
          {'lat': 55.94, 'lon': -3.19, 'name': 'Airport'},
          null,
        ],
        dayEndLocs: [
          null,
          {'lat': 55.90, 'lon': -3.30, 'name': 'Old Town'},
          null,
        ],
      );

      expect(payload['day_locations'], [
        null,
        {
          'start': {'lat': 55.94, 'lon': -3.19, 'name': 'Airport'},
          'end': {'lat': 55.90, 'lon': -3.30, 'name': 'Old Town'},
        },
        null,
      ]);
    });
  });
}

// ── The spot step's two lists ───────────────────────────────────────────

void _spotSplitTests() {
  PlaceModel place(int id, String name,
          {double lat = 55.95,
          double lon = -3.20,
          double rating = 0,
          int numRatings = 0}) =>
      PlaceModel(
        id: id,
        placeName: name,
        latitude: lat,
        longitude: lon,
        rating: rating,
        numRatings: numRatings,
      );

  // Edinburgh-ish: south, north, west, east.
  const bbox = [55.90, 56.00, -3.30, -3.10];

  group('splitAreaSpots', () {
    test('a saved spot is offered once, not in both lists', () {
      final castle = place(1, 'Edinburgh Castle', rating: 4.8, numRatings: 900);
      final result = splitAreaSpots(
        savedPlaces: [castle],
        areaPlaces: [castle, place(2, 'Holyrood', rating: 4.6)],
        bbox: bbox,
      );
      expect(result.saved.map((p) => p.id), [1]);
      expect(result.rest.map((p) => p.id), [2],
          reason: 'A place in both lists reads as a bug whichever copy you '
              'tap, and flagging one would leave the other looking unflagged.');
    });

    test('saved order is the traveller\'s own, not by rating', () {
      final result = splitAreaSpots(
        savedPlaces: [
          place(1, 'Quiet garden', rating: 3.1),
          place(2, 'Famous castle', rating: 4.9, numRatings: 5000),
        ],
        areaPlaces: const [],
        bbox: bbox,
      );
      expect(result.saved.map((p) => p.id), [1, 2],
          reason: 'It is their shelf — re-sorting it by a number they did not '
              'choose makes it harder to find what they put there.');
    });

    test('the rest is best-rated first, review count breaking a tie', () {
      final result = splitAreaSpots(
        savedPlaces: const [],
        areaPlaces: [
          place(1, 'Fine', rating: 3.5, numRatings: 40),
          place(2, 'Same 4.7, well reviewed', rating: 4.7, numRatings: 900),
          place(3, 'Same 4.7, barely reviewed', rating: 4.7, numRatings: 10),
        ],
        bbox: bbox,
      );
      expect(result.rest.map((p) => p.id), [2, 3, 1]);
    });

    test('a saved spot outside the area is not offered', () {
      final result = splitAreaSpots(
        savedPlaces: [place(1, 'Somewhere in Spain', lat: 40.4, lon: -3.7)],
        areaPlaces: const [],
        bbox: bbox,
      );
      expect(result.saved, isEmpty,
          reason: 'Carrying a spot from a previous trip into this one is how '
              'a plan ends up 1,500km wide.');
    });

    test('no area chosen yet yields nothing rather than throwing', () {
      final result = splitAreaSpots(
        savedPlaces: [place(1, 'Castle')],
        areaPlaces: [place(2, 'Holyrood')],
        bbox: null,
      );
      expect(result.saved, isEmpty);
      expect(result.rest, isEmpty);
    });
  });
}
