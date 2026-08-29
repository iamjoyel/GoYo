// Covers the duration shown on a timeline spot card.
//
// The card packs an arrival chip, the visit length and a buffer chip onto one
// row, and the long form did not fit: "2 hrs 15 mins" arrived on the device as
// "2 hrs 15 mi...", and "4 hrs 00 mins" as "4 hrs 00 m...". A truncated
// duration is worse than a short one -- the reader cannot tell whether the
// missing characters mattered.
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
