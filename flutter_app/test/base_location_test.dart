// The wizard showed "Edinburgh Base" as the pre-filled accommodation for
// every trip, whatever the destination -- a fabricated place name presented
// as if the traveller had chosen it. The payload was already guarded
// (itinerary_wizard._baseLoc falls back to the area centre when the base is
// not set), so this was the SCREEN disagreeing with what was actually sent.
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _tripTitleTests();
  _restoredAreaTests();
  _staleAreaTests();
  _correctedAreaTests();
  group('effectiveBaseName', () {
    test('an unset base reads as the area, which is what is actually used', () {
      expect(
        effectiveBaseName(
            stayIsSet: false, stayName: '', areaName: 'City of Edinburgh'),
        'City of Edinburgh',
      );
      // ...and for a trip nowhere near Scotland it says the right city.
      expect(
        effectiveBaseName(stayIsSet: false, stayName: '', areaName: 'Paris'),
        'Paris',
      );
    });

    test('a base the traveller chose is shown as they set it', () {
      expect(
        effectiveBaseName(
            stayIsSet: true,
            stayName: 'The Balmoral',
            areaName: 'City of Edinburgh'),
        'The Balmoral',
      );
    });

    test('nothing known reads as nothing, never as an invented place', () {
      expect(effectiveBaseName(stayIsSet: false, stayName: '', areaName: null),
          '');
      // A set-but-blank base falls back rather than showing an empty label.
      expect(
        effectiveBaseName(stayIsSet: true, stayName: '', areaName: 'Paris'),
        'Paris',
      );
    });
  });
}

void _correctedAreaTests() {
  // Quick Build has no picker: when the server read a typo as some other
  // spelling, the traveller must be told which place the trip is for.
  group('areaNameWasCorrected', () {
    test('a typo the geocoder fixed is a correction', () {
      expect(areaNameWasCorrected('edinbrugh', 'Edinburgh, Scotland, United Kingdom'),
          isTrue);
      expect(areaNameWasCorrected('lake distrcit',
              'Lake District National Park, England, United Kingdom'),
          isTrue);
    });

    test('what was typed, found inside a longer official name, is not', () {
      expect(areaNameWasCorrected('Edinburgh',
              'City of Edinburgh, Alba / Scotland, United Kingdom'),
          isFalse);
      expect(areaNameWasCorrected('  lake   district ',
              'Lake District National Park, England'),
          isFalse);
      expect(areaNameWasCorrected('st andrews', 'St. Andrews, Fife'), isFalse,
          reason: 'punctuation is not a correction');
    });

    test('nothing typed is never a correction', () {
      expect(areaNameWasCorrected('', 'Edinburgh'), isFalse);
    });
  });
}

void _staleAreaTests() {
  group('isStaleAreaResponse', () {
    test('a reply for what is still typed is used', () {
      expect(isStaleAreaResponse('Edinburgh', 'Edinburgh'), isFalse);
      expect(isStaleAreaResponse('Edinburgh', '  Edinburgh '), isFalse);
    });

    test('a reply that lost the race to the traveller is dropped', () {
      // They typed "Edinburgh", then picked a result before it came back --
      // the field now holds the full name, and applying the reply put their
      // own choice back in the list beneath its own confirmation card.
      expect(
        isStaleAreaResponse(
            'Edinburgh', 'City of Edinburgh, Alba / Scotland, United Kingdom'),
        isTrue,
      );
      // Or they simply kept typing.
      expect(isStaleAreaResponse('Edin', 'Edinburgh'), isTrue);
    });
  });
}

void _restoredAreaTests() {
  group('areaFromPayload', () {
    // The trip survives an app restart because it is reloaded from history,
    // but the wizard's own answers live only in memory -- so "Edit trip"
    // showed "Area to explore: Not chosen yet" for a trip plainly built for
    // Edinburgh, and the area had to be picked again before it would
    // regenerate. The stored request already carries it.
    const payload = {
      'area': {
        'name': 'City of Edinburgh, Alba / Scotland, United Kingdom',
        'osm_type': 'relation',
        'osm_id': 1,
        // Nominatim order, the same the backend reads: south, north, west, east.
        'bbox': [55.85, 56.02, -3.45, -3.05],
      },
    };

    test('recovers what the wizard needs to show the answer', () {
      final area = areaFromPayload(payload);
      expect(area, isNotNull);
      expect(area!.name, 'City of Edinburgh, Alba / Scotland, United Kingdom');
      expect(area.osmType, 'relation');
      expect(area.osmId, 1);
      expect(area.bbox, [55.85, 56.02, -3.45, -3.05]);
    });

    test('derives the centre, because the payload carries no coordinates', () {
      // Without this the wizard has no area centre to plan from, and
      // _baseLoc falls back to the stay fields -- which is how a trip
      // anywhere ends up routed from a default.
      final area = areaFromPayload(payload)!;
      expect(area.lat, closeTo((55.85 + 56.02) / 2, 1e-9));
      expect(area.lon, closeTo((-3.45 + -3.05) / 2, 1e-9));
    });

    test('prefers the coordinates the payload carries over the bbox', () {
      // A trip built since the payload started carrying the area's geocode
      // point restores THAT point. Deriving the midpoint instead handed the
      // wizard Colinton as the base of an Edinburgh trip.
      final area = areaFromPayload(const {
        'area': {
          'name': 'City of Edinburgh, Alba / Scotland, United Kingdom',
          'bbox': [55.85, 56.02, -3.45, -3.05],
          'lat': 55.9533,
          'lon': -3.1884,
        },
      })!;
      expect(area.lat, 55.9533);
      expect(area.lon, -3.1884);
    });

    test('a payload with nothing usable restores nothing', () {
      expect(areaFromPayload(null), isNull);
      expect(areaFromPayload(const {}), isNull);
      expect(areaFromPayload(const {'area': 'not a map'}), isNull);
      expect(areaFromPayload(const {'area': {'name': ''}}), isNull);
    });

    test('a malformed bbox costs the centre, not the area', () {
      final area = areaFromPayload(const {
        'area': {'name': 'Paris', 'bbox': [1, 2]},
      });
      expect(area!.name, 'Paris');
      expect(area.lat, isNull);
      expect(area.lon, isNull);
    });
  });
}

void _tripTitleTests() {
  group('tripHistoryLabel', () {
    test('a quick build is named after where it went', () {
      expect(
        tripHistoryLabel(quickDestination: 'City of Edinburgh, Alba / Scotland'),
        'Quick build · City of Edinburgh',
      );
    });

    test('a wizard trip is named after the base when one was chosen', () {
      expect(
        tripHistoryLabel(stayName: 'The Balmoral', areaName: 'Paris'),
        'Trip · The Balmoral',
      );
    });

    test('with no base it names the area, not nothing', () {
      // Removing the fabricated "Edinburgh Base" seed left wizard trips
      // titled "My trip" in History, where they used to carry a place name.
      // The area is the honest one.
      expect(
        tripHistoryLabel(
            stayName: '', areaName: 'City of Edinburgh, Alba / Scotland'),
        'Trip · City of Edinburgh',
      );
    });

    test('with nothing at all it still has a name', () {
      expect(tripHistoryLabel(stayName: '', areaName: null), 'My trip');
      expect(tripHistoryLabel(), 'My trip');
    });
  });
}
