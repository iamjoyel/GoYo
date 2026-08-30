import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/time_window.dart';
import 'package:flutter_test/flutter_test.dart';

TimeOfDay _t(int h, [int m = 0]) => TimeOfDay(hour: h, minute: m);

int _mins(TimeOfDay t) => t.hour * 60 + t.minute;

const _nineToSix = TimeWindow(TimeOfDay(hour: 9, minute: 0),
    TimeOfDay(hour: 18, minute: 0));

void main() {
  _payloadWindowTests();
  group('timeLabel', () {
    test('reads the way a person says it', () {
      expect(timeLabel(_t(9)), '9:00 AM');
      expect(timeLabel(_t(18, 30)), '6:30 PM');
      expect(timeLabel(_t(0, 5)), '12:05 AM');
      expect(timeLabel(_t(12)), '12:00 PM');
    });
  });

  group('windowWithStart', () {
    test('leaves the end alone when the new start still fits', () {
      final w = windowWithStart(_nineToSix, _t(11));
      expect(w.start, _t(11));
      expect(w.end, _t(18));
    });

    test('carries the end forward only when the start would swallow it', () {
      // A two-hour morning dragged to 2pm stays a two-hour afternoon, rather
      // than becoming an arbitrary window.
      const morning = TimeWindow(TimeOfDay(hour: 10, minute: 0),
          TimeOfDay(hour: 12, minute: 0));
      final w = windowWithStart(morning, _t(14));
      expect(w.start, _t(14));
      expect(w.end, _t(16));
      expect(_mins(w.end) - _mins(w.start), 2 * 60);
    });

    test('a start at the very end of the day still leaves room to plan', () {
      final w = windowWithStart(_nineToSix, _t(23, 59));
      expect(_mins(w.end) - _mins(w.start), greaterThanOrEqualTo(minWindowMinutes));
      expect(w.end.hour, lessThanOrEqualTo(23));
    });
  });

  group('windowWithEnd', () {
    test('leaves the start alone when the new end still fits', () {
      final w = windowWithEnd(_nineToSix, _t(15));
      expect(w.start, _t(9));
      expect(w.end, _t(15));
    });

    test('carries the start back only when the end would swallow it', () {
      const morning = TimeWindow(TimeOfDay(hour: 10, minute: 0),
          TimeOfDay(hour: 12, minute: 0));
      final w = windowWithEnd(morning, _t(9));
      expect(w.end, _t(9));
      expect(w.start, _t(7));
      expect(_mins(w.end) - _mins(w.start), 2 * 60);
    });

    test('an end just after the start still opens the window properly', () {
      // 9:30 against a 9:00 start is only thirty minutes -- shorter than any
      // day worth planning, so the start gives way.
      final w = windowWithEnd(_nineToSix, _t(9, 30));
      expect(w.end, _t(9, 30));
      expect(_mins(w.end) - _mins(w.start),
          greaterThanOrEqualTo(minWindowMinutes));
    });

    test('an end at the very start of the day still leaves room to plan', () {
      final w = windowWithEnd(_nineToSix, _t(0, 0));
      expect(_mins(w.end) - _mins(w.start), greaterThanOrEqualTo(minWindowMinutes));
      expect(w.start.hour, greaterThanOrEqualTo(0));
    });
  });

  group('the invariant the backend depends on', () {
    test('no pick of either end can produce a window it would reject', () {
      // itinerary/requirements._build_day_windows raises on `end <= start`,
      // and that 400 would surface to the traveller as a failed build. The
      // sheet must make the state unreachable rather than report it.
      var window = _nineToSix;
      for (var hour = 0; hour <= 23; hour++) {
        for (final minute in const [0, 30, 59]) {
          window = windowWithStart(window, TimeOfDay(hour: hour, minute: minute));
          expect(_mins(window.end), greaterThan(_mins(window.start)),
              reason: 'start $hour:$minute produced $window');
          expect(_mins(window.end) - _mins(window.start),
              greaterThanOrEqualTo(minWindowMinutes));

          window = windowWithEnd(window, TimeOfDay(hour: hour, minute: minute));
          expect(_mins(window.end), greaterThan(_mins(window.start)),
              reason: 'end $hour:$minute produced $window');
          expect(_mins(window.end) - _mins(window.start),
              greaterThanOrEqualTo(minWindowMinutes));
        }
      }
    });

    test('every result stays inside the day', () {
      for (var hour = 0; hour <= 23; hour++) {
        final a = windowWithStart(_nineToSix, TimeOfDay(hour: hour, minute: 59));
        final b = windowWithEnd(_nineToSix, TimeOfDay(hour: hour, minute: 0));
        for (final w in [a, b]) {
          expect(_mins(w.start), inInclusiveRange(0, 24 * 60 - 1));
          expect(_mins(w.end), inInclusiveRange(0, 24 * 60 - 1));
        }
      }
    });
  });
}

void _payloadWindowTests() {
  group('touringWindowFromPayload', () {
    test('reads back the hours the trip was built with', () {
      final w = touringWindowFromPayload(const {
        'day_windows': [['11:00', '16:00'], ['09:00', '18:00']],
      });
      expect(w!.start, const TimeOfDay(hour: 11, minute: 0));
      expect(w.end, const TimeOfDay(hour: 16, minute: 0));
    });

    test('nothing usable restores nothing, so the default stands', () {
      for (final payload in <Map<String, dynamic>?>[
        null,
        const {},
        const {'day_windows': []},
        const {'day_windows': 'nope'},
        const {'day_windows': [['09:00']]},
        const {'day_windows': [['bad', 'worse']]},
        const {'day_windows': [['25:00', '26:00']]},
        // An inverted pair is one the backend would reject anyway.
        const {'day_windows': [['18:00', '09:00']]},
      ]) {
        expect(touringWindowFromPayload(payload), isNull, reason: '$payload');
      }
    });
  });
}
