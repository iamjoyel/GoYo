// Covers tripDateFromPayload: restoring a reopened trip's dates from whichever
// engine wrote the stored payload.
//
// Quick-build and every legacy record store v1's `start_datetime`/`end_datetime`
// as full ISO timestamps. The rebuilt planner (task D7) stores v2's `start_date`
// /`end_date` as bare YYYY-MM-DD. The loader only ever read the v1 keys, and
// swallowed the miss in a bare catch — so reopening a v2 trip from History came
// back with no dates at all. That is worse than a stale header: the rebuild path
// early-returns when the dates are null, so Recalculate and drag-reorder both
// silently did nothing until the traveller re-picked dates by hand.
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('tripDateFromPayload', () {
    test('reads v1 timestamps, dropping the time component', () {
      final payload = {
        'start_datetime': '2026-09-01T09:00:00',
        'end_datetime': '2026-09-04T18:00:00',
      };
      expect(tripDateFromPayload(payload, 'start_datetime', 'start_date'),
          DateTime(2026, 9, 1));
      expect(tripDateFromPayload(payload, 'end_datetime', 'end_date'),
          DateTime(2026, 9, 4));
    });

    test('reads v2 bare dates', () {
      final payload = {'start_date': '2026-09-01', 'end_date': '2026-09-04'};
      expect(tripDateFromPayload(payload, 'start_datetime', 'start_date'),
          DateTime(2026, 9, 1));
      expect(tripDateFromPayload(payload, 'end_datetime', 'end_date'),
          DateTime(2026, 9, 4));
    });

    test('prefers the v1 key when a payload somehow carries both', () {
      final payload = {
        'start_datetime': '2026-09-01T09:00:00',
        'start_date': '2030-01-01',
      };
      expect(tripDateFromPayload(payload, 'start_datetime', 'start_date'),
          DateTime(2026, 9, 1));
    });

    test('returns null rather than throwing on missing or unusable values', () {
      expect(tripDateFromPayload(null, 'start_datetime', 'start_date'), isNull);
      expect(tripDateFromPayload({}, 'start_datetime', 'start_date'), isNull);
      expect(
          tripDateFromPayload(
              {'start_date': 'not-a-date'}, 'start_datetime', 'start_date'),
          isNull);
      expect(
          tripDateFromPayload(
              {'start_date': 20260901}, 'start_datetime', 'start_date'),
          isNull);
    });
  });
}
