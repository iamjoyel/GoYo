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
