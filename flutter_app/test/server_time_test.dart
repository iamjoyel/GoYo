import 'package:flutter_app/services/server_time.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reported from the UK in August: a message sent at 16:00 showed 15:00, and
/// Edit and Delete never appeared on it. One cause — the backend writes
/// `datetime.now()` on a UTC machine with no zone marker, and Dart reads such
/// a string as LOCAL time. In BST that shifts every message an hour into the
/// past, which is also an hour outside the ten-minute edit window.
void main() {
  group('a naive server stamp is read as UTC', () {
    test('it is not taken at face value as local time', () {
      final t = ServerTime.parse('2026-08-19 15:00:14');
      expect(t, isNotNull);
      expect(t!.isUtc, isFalse, reason: 'callers want it in local time');
      expect(t.toUtc().hour, 15, reason: 'the instant is 15:00 UTC');
    });

    test('the clock shows the local hour, not the stored one', () {
      // Whatever zone this runs in, the rendered time must match what
      // converting that instant to local gives — the bug was that it matched
      // the raw string instead.
      const stamp = '2026-08-19 15:00:14';
      final local = DateTime.utc(2026, 8, 19, 15, 0, 14).toLocal();
      final expected = '${local.hour.toString().padLeft(2, '0')}:'
          '${local.minute.toString().padLeft(2, '0')}';
      expect(ServerTime.clock(stamp), expected);
    });

    test('a stamp that already carries a zone is left alone', () {
      final z = ServerTime.parse('2026-08-19T15:00:14Z');
      final offset = ServerTime.parse('2026-08-19T16:00:14+01:00');
      expect(z, isNotNull);
      expect(offset, isNotNull);
      // Same instant expressed two ways.
      expect(z!.toUtc(), offset!.toUtc());
    });
  });

  group('the edit window', () {
    test('a message just sent reads as seconds old, not an hour', () {
      // This is the assertion that matters: `since` is what decides whether
      // Edit and Delete appear.
      final now = DateTime.now().toUtc();
      final stamp = '${now.year}-${_pad(now.month)}-${_pad(now.day)} '
          '${_pad(now.hour)}:${_pad(now.minute)}:${_pad(now.second)}';
      final age = ServerTime.since(stamp);
      expect(age, isNotNull);
      expect(age!.inMinutes, lessThan(1),
          reason: 'in BST the old code made this 60 minutes and hid the menu');
    });

    test('an old message really is old', () {
      final then = DateTime.now().toUtc().subtract(const Duration(hours: 3));
      final stamp = '${then.year}-${_pad(then.month)}-${_pad(then.day)} '
          '${_pad(then.hour)}:${_pad(then.minute)}:${_pad(then.second)}';
      expect(ServerTime.since(stamp)!.inMinutes, greaterThan(150));
    });
  });

  group('nothing throws on a shape the server never sent', () {
    test('empty, malformed and partial values', () {
      for (final bad in ['', '   ', 'nonsense', '2026-08-19', '2026-08-19 9:1',
                         null, 42]) {
        expect(() => ServerTime.clock(bad), returnsNormally, reason: '$bad');
        expect(() => ServerTime.day(bad), returnsNormally, reason: '$bad');
        expect(() => ServerTime.since(bad), returnsNormally, reason: '$bad');
      }
      expect(ServerTime.clock(''), '');
      expect(ServerTime.clock('nonsense'), '');
      expect(ServerTime.since(null), isNull);
    });

    test('a date-only stamp still yields a day', () {
      // The notification list shows dates; a bare date must not come back
      // blank just because it has no time on it.
      expect(ServerTime.day('2026-08-19'), isNotEmpty);
    });
  });
}

String _pad(int n) => n.toString().padLeft(2, '0');
