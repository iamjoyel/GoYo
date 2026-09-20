// Covers the duration shown on a timeline spot card.
//
// The card packs an arrival chip, the visit length and a buffer chip onto one
// row, and the long form did not fit: "2 hrs 15 mins" arrived on the device as
// "2 hrs 15 mi...", and "4 hrs 00 mins" as "4 hrs 00 m...". A truncated
// duration is worse than a short one -- the reader cannot tell whether the
// missing characters mattered.
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_app/services/plurals.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _endpointSuffixTests();
  _wallClockTests();
  _countLabelTests();
  group('freeTimeLabel', () {
    test('fits on the timeline rather than trailing off', () {
      // Seen on a device: "Open time · 1:32 pm · 2 hrs 24 mins — spontaneo..."
      // The trailing explanation was the part that got cut, which is the
      // worst outcome: a sentence that stops mid-word reads as a glitch.
      final label = freeTimeLabel('1:32 pm', 144);

      expect(label, '1:32 pm · 2h 24m free to explore');
      expect(label.length, lessThanOrEqualTo(34));
    });

    test('an unknown length still reads as a sentence', () {
      expect(freeTimeLabel('1:32 pm', null), '1:32 pm · free to explore');
    });

    test('a short block is still worth labelling', () {
      expect(freeTimeLabel('4:10 pm', 25), '4:10 pm · 25m free to explore');
    });
  });


  group('compactDuration', () {
    test('hours and minutes fit in a handful of characters', () {
      expect(compactDuration(135), '2h 15m');
      expect(compactDuration(255), '4h 15m');
    });

    test('a whole number of hours does not pad with empty minutes', () {
      // "4 hrs 00 mins" was long enough to be ellipsised away entirely.
      expect(compactDuration(240), '4h');
      expect(compactDuration(60), '1h');
    });

    test('under an hour reads as minutes alone', () {
      expect(compactDuration(45), '45m');
      expect(compactDuration(5), '5m');
    });

    test('an unknown duration says so rather than inventing a plausible one', () {
      expect(compactDuration(null), '—');
    });

    test('zero is a real answer, not a missing one', () {
      expect(compactDuration(0), '0m');
    });

    test('every result is short enough to sit on the card', () {
      for (final minutes in [0, 5, 45, 60, 135, 240, 600, 1439]) {
        expect(compactDuration(minutes).length, lessThanOrEqualTo(7),
            reason: 'compactDuration($minutes) = ${compactDuration(minutes)}');
      }
    });
  });
}

void _countLabelTests() {
  group('countLabel', () {
    test('one is singular, everything else is plural', () {
      expect(countLabel(1, 'meal'), '1 meal');
      expect(countLabel(2, 'meal'), '2 meals');
      expect(countLabel(0, 'meal'), '0 meals');
      expect(countLabel(1, 'spot'), '1 spot');
      expect(countLabel(3, 'spot'), '3 spots');
    });
  });
}

void _wallClockTests() {
  ItineraryLeg leg(String type, String arrive, String depart) =>
      ItineraryLeg.fromJson({
        'type': type,
        'arrival_hhmm': arrive,
        'departure_hhmm': depart,
        'duration_minutes': 30,
      });

  group('dayWallClockMinutes', () {
    test('measures first arrival to last departure, buffers included', () {
      // The reported day: 9:00am start, 5:58pm return. Summing the legs gave
      // 7h32m because the per-stop buffers sit BETWEEN legs.
      final legs = [
        leg('stay', '09:00', '09:00'),
        leg('travel', '09:00', '09:14'),
        leg('spot', '09:41', '10:43'),   // 27m buffer before this one
        leg('travel', '17:44', '17:58'),
        leg('stay', '17:58', '17:58'),
      ];
      expect(dayWallClockMinutes(legs), 538);   // 8h58m, what a clock shows
    });

    test('an empty or unreadable day is zero, never a guess', () {
      expect(dayWallClockMinutes(const []), 0);
      expect(dayWallClockMinutes([leg('spot', 'nonsense', 'also bad')]), 0);
    });
  });

  group('hhmmToMinutes', () {
    test('reads both padded and unpadded times', () {
      expect(hhmmToMinutes('09:39'), 579);
      expect(hhmmToMinutes('9:39'), 579);
      expect(hhmmToMinutes('00:00'), 0);
      expect(hhmmToMinutes('23:59'), 1439);
    });

    test('rejects what it cannot trust rather than throwing', () {
      for (final bad in [null, '', 'later', '25:00', '10:75', '10']) {
        expect(hhmmToMinutes(bad), isNull, reason: 'for ${bad ?? "null"}');
      }
    });
  });
}

void _endpointSuffixTests() {
  group('shortPlaceLabel', () {
    test('drops the tag the card already says in its heading', () {
      expect(shortPlaceLabel('City of Edinburgh (start)'), 'City of Edinburgh');
      expect(shortPlaceLabel('City of Edinburgh (end)'), 'City of Edinburgh');
    });

    test('keeps the part a person would say, not the whole address', () {
      // The guided wizard sends the base as the chosen area, which is
      // Nominatim's display_name -- the card read it truncated mid-word.
      expect(
          shortPlaceLabel('City of Edinburgh, Alba / Scotland, United Kingdom'),
          'City of Edinburgh');
      expect(shortPlaceLabel('The Balmoral, 1 Princes Street'), 'The Balmoral');
    });

    test('leaves a plain name alone', () {
      expect(shortPlaceLabel('Edinburgh'), 'Edinburgh');
      expect(shortPlaceLabel(''), '');
      expect(shortPlaceLabel('The Kelpies (Falkirk)'), 'The Kelpies (Falkirk)');
    });
  });
}
