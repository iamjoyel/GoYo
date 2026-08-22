// Covers ItineraryPlan.fromJson's dual-schema normalisation (task D3): the
// legacy v1 plan shape (still returned by /itinerary/build) and the rebuilt
// backend's v2 shape (schema_version: 2, from POST /api/app/itinerary/plan)
// must both parse into the SAME in-memory field names, and v1 plans already
// sitting in users' saved history must keep rendering exactly as they do
// today. Fixtures are built by hand from the real shapes -- no network.
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// A realistic legacy (v1) plan, in the shape /itinerary/build has always
/// returned: leg `type`, `latitude`/`longitude`, `arrival_time`/
/// `departure_time`, unscheduled entries carrying a `name`, and a single
/// `warning` string.
Map<String, dynamic> _v1Fixture() => {
      'days': [
        {
          'day_index': 0,
          'date': '2026-07-01',
          'legs': [
            {
              'type': 'stay',
              'name': 'Hotel Kyoto',
              'latitude': 35.0116,
              'longitude': 135.7681,
              'arrival_time': '08:00',
              'departure_time': '09:00',
              'duration_minutes': 60,
              'place_id': 101,
              'image_url': '/uploads/hotel.jpg',
            },
            {
              'type': 'travel',
              'mode': 'walking',
              'distance_km': 1.2,
              'duration_minutes': 15,
              'departure_time': '09:00',
              'arrival_time': '09:15',
              'note': 'Short hop — walkable',
            },
            {
              'type': 'spot',
              'name': 'Fushimi Inari Shrine',
              'latitude': 34.9671,
              'longitude': 135.7727,
              'arrival_time': '09:15',
              'departure_time': '11:15',
              'duration_minutes': 120,
              'visit_duration_minutes': 120,
              'place_id': 202,
              'categories': [
                {
                  'id': 1,
                  'name': 'Shrine',
                  'icon_name': 'temple',
                  'default_spending_minutes': 90,
                  'points': 15,
                },
              ],
            },
            {
              'type': 'meal',
              'meal': 'lunch',
              'name': 'Local Ramen House',
              'latitude': 34.9700,
              'longitude': 135.7750,
              'arrival_time': '11:30',
              'departure_time': '12:15',
              'duration_minutes': 45,
              'place_id': 303,
            },
          ],
        },
      ],
      'unscheduled': [
        {'place_id': 404, 'name': 'Kinkaku-ji', 'reason': 'ran out of daylight'},
      ],
      'warning': 'One day was tightly packed — consider trimming a spot.',
      'summary': {'total_spots': 3, 'total_distance_km': 4.5},
    };

/// A realistic rebuilt-backend (v2) plan, in the shape
/// POST /api/app/itinerary/plan returns (see backend/itinerary/types.py's
/// Plan/Day/Leg dataclasses): leg `kind`, `lat`/`lon`, `arrival_hhmm`/
/// `departure_hhmm`, plus `reasons`/`buffers` on legs and `warnings` on
/// days that v1 doesn't have at all; unscheduled entries are
/// `{place_id, reason}` with no `name`; and the plan carries `repairs`
/// instead of a single `warning` string.
Map<String, dynamic> _v2Fixture() => {
      'schema_version': 2,
      'days': [
        {
          'day_index': 0,
          'date': '2026-07-01',
          'weather': {'condition': 'sunny'},
          'warnings': ['Trimmed a stop to fit opening hours'],
          'legs': [
            {
              'kind': 'stay',
              'name': 'Hotel Kyoto',
              'lat': 35.0116,
              'lon': 135.7681,
              'arrival_hhmm': '08:00',
              'departure_hhmm': '09:00',
              'duration_minutes': 60,
              'place_id': 101,
              'reasons': <String>[],
              'buffers': <String, int>{},
            },
            {
              'kind': 'spot',
              'name': 'Fushimi Inari Shrine',
              'lat': 34.9671,
              'lon': 135.7727,
              'arrival_hhmm': '09:15',
              'departure_hhmm': '11:15',
              'duration_minutes': 120,
              'place_id': 202,
              'reasons': ['matches interest: shrines', 'high rating'],
              'buffers': {'opening_buffer': 15, 'closing_buffer': 10},
            },
            {
              'kind': 'free',
              'name': 'Free time',
              'lat': 34.9700,
              'lon': 135.7750,
              'arrival_hhmm': '11:15',
              'departure_hhmm': '12:00',
              'duration_minutes': 45,
              'reasons': <String>[],
              'buffers': <String, int>{},
            },
          ],
        },
      ],
      'unscheduled': [
        {'place_id': 404, 'reason': 'ran out of daylight'},
      ],
      'repairs': ['Dropped an overlapping stop on day 1'],
      'summary': {'total_spots': 2, 'total_distance_km': 3.1},
    };

void main() {
  group('v1 (legacy) plan parsing', () {
    test('a realistic v1 fixture parses into the existing field names', () {
      final plan = ItineraryPlan.fromJson(_v1Fixture());

      expect(plan.schemaVersion, 1);
      expect(plan.repairs, isEmpty);
      expect(plan.warning,
          'One day was tightly packed — consider trimming a spot.');
      expect(plan.summary, {'total_spots': 3, 'total_distance_km': 4.5});
      expect(plan.days, hasLength(1));

      final day = plan.days.single;
      expect(day.dayIndex, 0);
      expect(day.date, '2026-07-01');
      expect(day.warnings, isEmpty);
      expect(day.legs, hasLength(4));

      final stay = day.legs[0];
      expect(stay.type, 'stay');
      expect(stay.name, 'Hotel Kyoto');
      expect(stay.latitude, 35.0116);
      expect(stay.longitude, 135.7681);
      expect(stay.arrivalTime, '08:00');
      expect(stay.departureTime, '09:00');
      expect(stay.imageUrl, '/uploads/hotel.jpg');

      final travel = day.legs[1];
      expect(travel.type, 'travel');
      expect(travel.mode, 'walking');
      expect(travel.distanceKm, 1.2);
      expect(travel.note, 'Short hop — walkable');

      final spot = day.legs[2];
      expect(spot.type, 'spot');
      expect(spot.visitDurationMinutes, 120);
      expect(spot.categories, hasLength(1));
      expect(spot.categories!.first.name, 'Shrine');

      final meal = day.legs[3];
      expect(meal.type, 'meal');
      expect(meal.meal, 'lunch');

      expect(plan.unscheduled, hasLength(1));
      expect(plan.unscheduled.single.name, 'Kinkaku-ji');
      expect(plan.unscheduled.single.placeId, 404);
      expect(plan.unscheduled.single.reason, 'ran out of daylight');
    });

    test('v2-only fields are empty but safe when reading a v1 plan', () {
      final plan = ItineraryPlan.fromJson(_v1Fixture());

      expect(plan.schemaVersion, 1);
      expect(plan.repairs, isEmpty);
      for (final day in plan.days) {
        expect(day.warnings, isEmpty);
        for (final leg in day.legs) {
          expect(leg.reasons, isEmpty);
          expect(leg.buffers, isEmpty);
        }
      }
    });
  });

  group('v2 (rebuilt backend) plan parsing', () {
    test('a realistic v2 fixture normalises into the same field names as v1',
        () {
      final plan = ItineraryPlan.fromJson(_v2Fixture());

      expect(plan.schemaVersion, 2);
      expect(plan.repairs, ['Dropped an overlapping stop on day 1']);
      expect(plan.days, hasLength(1));

      final day = plan.days.single;
      expect(day.warnings, ['Trimmed a stop to fit opening hours']);
      expect(day.legs, hasLength(3));

      final stay = day.legs[0];
      expect(stay.type, 'stay'); // normalised from `kind`
      expect(stay.latitude, 35.0116); // normalised from `lat`
      expect(stay.longitude, 135.7681); // normalised from `lon`
      expect(stay.arrivalTime, '08:00'); // normalised from `arrival_hhmm`
      expect(stay.departureTime, '09:00'); // normalised from `departure_hhmm`
      expect(stay.reasons, isEmpty);
      expect(stay.buffers, isEmpty);

      final spot = day.legs[1];
      expect(spot.type, 'spot');
      expect(spot.latitude, 34.9671);
      expect(spot.longitude, 135.7727);
      expect(spot.reasons, ['matches interest: shrines', 'high rating']);
      expect(spot.buffers, {'opening_buffer': 15, 'closing_buffer': 10});

      final free = day.legs[2];
      expect(free.type, 'free');
      expect(free.arrivalTime, '11:15');
      expect(free.departureTime, '12:00');

      expect(plan.unscheduled, hasLength(1));
      expect(plan.unscheduled.single.placeId, 404);
      expect(plan.unscheduled.single.reason, 'ran out of daylight');
    });

    test('a v2 unscheduled entry without a name still yields something displayable',
        () {
      final spot =
          UnscheduledSpot.fromJson({'place_id': 55, 'reason': 'closed on Mondays'});

      expect(spot.name, isNotEmpty);
      expect(spot.name, contains('55'));
      expect(spot.placeId, 55);
      expect(spot.reason, 'closed on Mondays');
    });

    test('a v1 unscheduled entry keeps its explicit name', () {
      final spot = UnscheduledSpot.fromJson(
          {'place_id': 55, 'name': 'Kinkaku-ji', 'reason': 'ran out of daylight'});

      expect(spot.name, 'Kinkaku-ji');
    });
  });

  group('round-trip through toJson/fromJson', () {
    test('a v1 plan round-trips unchanged', () {
      final original = ItineraryPlan.fromJson(_v1Fixture());
      final roundTripped = ItineraryPlan.fromJson(original.toJson());

      expect(roundTripped.toJson(), equals(original.toJson()));
      expect(roundTripped.schemaVersion, 1);
    });

    test('a v2 plan round-trips unchanged, schemaVersion included', () {
      final original = ItineraryPlan.fromJson(_v2Fixture());
      final roundTripped = ItineraryPlan.fromJson(original.toJson());

      expect(roundTripped.toJson(), equals(original.toJson()));
      expect(roundTripped.schemaVersion, 2);
      expect(roundTripped.repairs, original.repairs);
    });
  });

  group('defensive parsing of malformed input', () {
    test('an empty plan map parses to an empty, safe plan without throwing',
        () {
      expect(() => ItineraryPlan.fromJson({}), returnsNormally);

      final plan = ItineraryPlan.fromJson({});
      expect(plan.days, isEmpty);
      expect(plan.unscheduled, isEmpty);
      expect(plan.warning, isNull);
      expect(plan.summary, isNull);
      expect(plan.schemaVersion, 1);
      expect(plan.repairs, isEmpty);
    });

    test('an entirely empty leg parses to safe defaults without throwing', () {
      final leg = ItineraryLeg.fromJson({});

      expect(leg.type, '');
      expect(leg.name, isNull);
      expect(leg.latitude, isNull);
      expect(leg.longitude, isNull);
      expect(leg.arrivalTime, isNull);
      expect(leg.departureTime, isNull);
      expect(leg.reasons, isEmpty);
      expect(leg.buffers, isEmpty);
    });

    test('wrong-shaped list entries and wrong-typed fields are dropped, not thrown',
        () {
      final json = {
        'schema_version': 'v2', // not parseable as int -> falls back to 1
        'days': [
          'not a day at all', // wrong shape entirely, dropped
          {
            'day_index': 'zero', // unparseable -> falls back to 0
            'date': 42, // wrong type -> coerced to string
            'warnings': 'not-a-list', // wrong type -> empty list
            'legs': [
              'not a leg', // wrong shape entirely, dropped
              {
                'kind': 'spot',
                'lat': 'not-a-number', // unparseable -> null
                'lon': null,
                'arrival_hhmm': 900, // wrong type -> coerced to string
                'buffers': {'bad': 'nope', 'good': 10}, // one bad entry
                'reasons': 'not-a-list', // wrong type -> empty list
              },
            ],
          },
        ],
        'unscheduled': 'not-a-list',
        'summary': 'not-a-map',
      };

      expect(() => ItineraryPlan.fromJson(json), returnsNormally);
      final plan = ItineraryPlan.fromJson(json);

      expect(plan.schemaVersion, 1);
      expect(plan.summary, isNull);
      expect(plan.unscheduled, isEmpty);
      expect(plan.days, hasLength(1)); // the string entry was dropped

      final day = plan.days.single;
      expect(day.dayIndex, 0);
      expect(day.date, '42');
      expect(day.warnings, isEmpty);
      expect(day.legs, hasLength(1)); // the string entry was dropped

      final leg = day.legs.single;
      expect(leg.type, 'spot');
      expect(leg.latitude, isNull);
      expect(leg.longitude, isNull);
      expect(leg.arrivalTime, '900');
      expect(leg.reasons, isEmpty);
      expect(leg.buffers, {'good': 10}); // the unparseable entry was skipped
    });

    test('a leg with a non-list categories value does not throw', () {
      final leg = ItineraryLeg.fromJson({'type': 'spot', 'categories': 'oops'});

      expect(leg.type, 'spot');
      expect(leg.categories, isNull);
    });
  });
  group('copyWith', () {
    test('editing the days keeps everything the engine said about the plan', () {
      // A drag-reorder rebuilds the plan in place. Doing that with the bare
      // constructor reset schemaVersion to 1 and emptied unscheduled/repairs/
      // summary, which made the next rebuild treat a v2 trip as legacy and
      // take its area from global state — rebuilding a different city's trip,
      // or failing outright.
      final plan = ItineraryPlan.fromJson(_v2Fixture());
      expect(plan.schemaVersion, 2);

      final reordered = plan.copyWith(days: plan.days.reversed.toList());

      expect(reordered.schemaVersion, 2);
      expect(reordered.unscheduled.length, plan.unscheduled.length);
      expect(reordered.repairs, plan.repairs);
      expect(reordered.summary, plan.summary);
      expect(reordered.warning, plan.warning);
      expect(reordered.days.length, plan.days.length);
    });

    test('the bare constructor still means v1', () {
      // The default is load-bearing: an absent schema_version IS v1, and
      // ItineraryPlan.fromJson relies on it.
      expect(ItineraryPlan(days: const []).schemaVersion, 1);
    });
  });

  // v2's summary carries only num_days, spots_scheduled, total_distance_km
  // and total_travel_minutes. The trip-summary card also wants visiting
  // time, a meal count and a left-out count, and reading those missing keys
  // is what printed "0 mins visiting" on every rebuilt trip.
  group('totals the v2 summary omits', () {
    test('visitMinutes counts spot time on a v2 plan', () {
      final plan = ItineraryPlan.fromJson(_v2Fixture());

      // Only the spot counts: not the stay's 60 and not free time's 45.
      expect(plan.visitMinutes, 120);
    });

    test('visitMinutes counts a v1 leg once, not twice', () {
      // A v1 spot leg carries the same figure in visit_duration_minutes AND
      // duration_minutes; adding them would report double the real time.
      final plan = ItineraryPlan.fromJson(_v1Fixture());

      expect(plan.visitMinutes, 120);
    });

    test('a plan with no spots visits for no minutes', () {
      expect(ItineraryPlan(days: const []).visitMinutes, 0);
      expect(ItineraryPlan(days: const []).mealCount, 0);
    });

    test('mealCount counts meal legs across every day', () {
      final plan = ItineraryPlan.fromJson({
        'schema_version': 2,
        'days': [
          {
            'day_index': 0,
            'legs': [
              {'kind': 'meal', 'name': 'Lunch'},
              {'kind': 'spot', 'name': 'A', 'duration_minutes': 30},
            ],
          },
          {
            'day_index': 1,
            'legs': [
              {'kind': 'meal', 'name': 'Lunch'},
              {'kind': 'meal', 'name': 'Dinner'},
            ],
          },
        ],
      });

      expect(plan.mealCount, 3);
      expect(plan.visitMinutes, 30);
    });
  });

  group('unscheduled entries', () {
    test('a place turned away by two stages is listed once', () {
      // The planner can reject the same place at more than one stage and
      // list it for each. On live data 17 dropped places arrived as 33
      // entries, which the summary card reported as "36 left out" for an
      // area holding 25 spots. The backend dedupes now; a plan already
      // saved on a device does not.
      final plan = ItineraryPlan.fromJson({
        'schema_version': 2,
        'days': const [],
        'unscheduled': [
          {'place_id': 20, 'reason': 'respect_order is set'},
          {'place_id': 21, 'reason': 'respect_order is set'},
          {'place_id': 20, 'reason': "exceeded the trip's pace limit"},
          {'place_id': 21, 'reason': "exceeded the trip's pace limit"},
        ],
      });

      expect(plan.unscheduled.map((u) => u.placeId), [20, 21]);
      // the earliest reason survives -- it says why the place never reached
      // the stage that would have turned it away again
      expect(plan.unscheduled.first.reason, 'respect_order is set');
    });
  });

  // The home screen's upcoming-trip card reads the STORED plan JSON rather
  // than parsing it, and counted every leg — travel hops, meals and the base
  // bookends included — calling a seven-spot trip "26 spots".
  group('countSpotLegs', () {
    test('counts only sightseeing stops in a v2 plan', () {
      expect(countSpotLegs(_v2Fixture()['days']), 1);
    });

    test('counts only sightseeing stops in a v1 plan', () {
      expect(countSpotLegs(_v1Fixture()['days']), 1);
    });

    test('a malformed or missing plan counts as none, never throws', () {
      expect(countSpotLegs(null), 0);
      expect(countSpotLegs('days'), 0);
      expect(countSpotLegs(const []), 0);
      expect(countSpotLegs(const [null, 'day', 7]), 0);
      expect(countSpotLegs(const [{'legs': 'oops'}]), 0);
      expect(countSpotLegs(const [{'day_index': 0}]), 0);
    });
  });
}
