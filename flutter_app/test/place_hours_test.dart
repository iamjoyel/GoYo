import 'dart:convert';

import 'package:flutter_app/models/place_hours.dart';
import 'package:flutter_test/flutter_test.dart';

/// The spot card's week of hours (GET /api/app/places/{id}/hours). The server
/// already resolved every day -- a blank day carries the usual hours -- so the
/// app only reads and words it. Anything that is not a clean week is a failed
/// load, never hours.
void main() {
  String body({List<Map<String, dynamic>>? days, int? lastEntry}) => jsonEncode({
        'days': days ??
            List.generate(7, (d) => {'weekday': d, 'kind': 'open', 'opens': '09:00', 'closes': '17:00'}),
        'last_admission_minutes': lastEntry,
      });

  List<Map<String, dynamic>> week(Map<int, Map<String, dynamic>> overrides) =>
      List.generate(7, (d) => overrides[d] ?? {'weekday': d, 'kind': 'open', 'opens': '09:00', 'closes': '17:00'});

  group('parsing', () {
    test('reads seven days, Monday first, and the last entry', () {
      final w = WeekHours.tryParse(body(lastEntry: 45))!;
      expect(w.days.map((d) => d.weekday), [0, 1, 2, 3, 4, 5, 6]);
      expect(w.lastAdmissionMinutes, 45);
    });

    test('anything but a clean week is null, not hours', () {
      expect(WeekHours.tryParse('not json'), isNull);
      expect(WeekHours.tryParse('{"days": []}'), isNull);
      expect(WeekHours.tryParse(body(days: week({})..removeLast())), isNull);
      expect(WeekHours.tryParse(body(days: week({2: {'weekday': 2, 'kind': 'maybe'}}))), isNull);
      expect(WeekHours.tryParse(body(days: week({3: {'weekday': 3, 'kind': 'open', 'opens': '09:00'}}))),
          isNull);
    });
  });

  group('labels', () {
    final w = WeekHours.tryParse(body(days: week({
      0: {'weekday': 0, 'kind': 'closed'},
      4: {'weekday': 4, 'kind': 'open', 'opens': '22:00', 'closes': '02:00'},
      5: {'weekday': 5, 'kind': 'all_day'},
      6: {'weekday': 6, 'kind': 'unlisted'},
    })))!;

    test('each kind of day reads plainly', () {
      expect(w.days[0].label, 'Closed');
      expect(w.days[1].label, '09:00 – 17:00');
      expect(w.days[4].label, '22:00 – 02:00');
      expect(w.days[5].label, 'Open 24 hours');
      expect(w.days[6].label, 'Hours not listed');
    });

    test("today follows the device's weekday, Monday = 0", () {
      // 2026-11-09 is a Monday, 2026-11-15 a Sunday.
      expect(w.today(DateTime(2026, 11, 9)).weekday, 0);
      expect(w.today(DateTime(2026, 11, 15)).weekday, 6);
      expect(w.todayLabel(DateTime(2026, 11, 9)), 'Closed today');
      expect(w.todayLabel(DateTime(2026, 11, 10)), 'Today 09:00 – 17:00');
      expect(w.todayLabel(DateTime(2026, 11, 14)), 'Open 24 hours today');
      expect(w.todayLabel(DateTime(2026, 11, 15)), 'Hours not listed today');
    });

    test('a week with nothing listed says so', () {
      final none = WeekHours.tryParse(body(days: List.generate(7, (d) => {'weekday': d, 'kind': 'unlisted'})))!;
      expect(none.anyListed, isFalse);
      expect(w.anyListed, isTrue);
    });

    test('the last entry reads in minutes before closing', () {
      expect(WeekHours.tryParse(body(lastEntry: 45))!.lastEntryNote, 'Last entry 45 min before closing');
      expect(WeekHours.tryParse(body(lastEntry: 90))!.lastEntryNote, 'Last entry 1 h 30 min before closing');
      expect(WeekHours.tryParse(body())!.lastEntryNote, isNull);
    });
  });

  test('day names run Monday to Sunday', () {
    expect(WeekHours.dayNames, ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday']);
  });
}
