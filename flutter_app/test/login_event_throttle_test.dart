import 'dart:async';
import 'dart:io';

import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every launch while signed in used to post a login event: a row in Login &
/// security's device history per app open, a location lookup per app open,
/// and a second row for every real sign-in (the sign-in records itself, then
/// bumps AuthSync, and `_checkAuth` recorded the same sign-in again).
///
/// Decided: a real sign-in is always recorded; a plain app open at most once
/// every 12 hours per phone. These tests pin the window, the in-flight guard
/// that folds the sign-in's second event into its first, and the wiring.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const email = 'ada@example.com';
  const twelveHours = Duration(hours: 12);
  final settings = SettingsService.instance;

  group('appOpenDue', () {
    final now = DateTime(2026, 10, 1, 12);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
    int ahead(Duration d) => now.add(d).millisecondsSinceEpoch;

    test('nothing recorded yet: due', () {
      expect(SettingsService.appOpenDue(null, now), isTrue);
    });

    test('11 h 59 m ago: not due', () {
      expect(
        SettingsService.appOpenDue(
          ago(const Duration(hours: 11, minutes: 59)),
          now,
        ),
        isFalse,
      );
    });

    test('exactly 12 h ago: due', () {
      expect(SettingsService.appOpenDue(ago(twelveHours), now), isTrue);
    });

    test('2 h in the future (the clock was moved back): due', () {
      expect(
        SettingsService.appOpenDue(ahead(const Duration(hours: 2)), now),
        isTrue,
      );
    });

    test('30 min in the future (ordinary clock drift): not due', () {
      expect(
        SettingsService.appOpenDue(ahead(const Duration(minutes: 30)), now),
        isFalse,
      );
    });

    test('exactly 1 h in the future: not due (more than 1 h is)', () {
      expect(
        SettingsService.appOpenDue(ahead(const Duration(hours: 1)), now),
        isFalse,
      );
    });
  });

  group('recording', () {
    /// Every login event the app posted, in order.
    late List<http.Request> requests;

    /// How the fake server answers; tests replace it.
    late Future<http.Response> Function(http.Request) respond;

    setUp(() {
      requests = [];
      respond = (_) async => http.Response('{"status":"recorded"}', 200);
      settings.client = MockClient((request) async {
        requests.add(request);
        return respond(request);
      });
    });

    int nowMs() => DateTime.now().millisecondsSinceEpoch;

    test('an app open with a fresh stamp sends nothing', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        'login_event_at': nowMs() - const Duration(hours: 1).inMilliseconds,
      });

      await settings.recordAppOpen();

      expect(requests, isEmpty);
    });

    test(
      'an app open 12 h after the last event records and restamps',
      () async {
        final stale = nowMs() - const Duration(hours: 13).inMilliseconds;
        SharedPreferences.setMockInitialValues({
          'user_email': email,
          'login_event_at': stale,
        });

        final before = nowMs();
        await settings.recordAppOpen();

        expect(requests, hasLength(1));
        expect(requests.single.url.path, '/api/app/login-events');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getInt('login_event_at'), greaterThanOrEqualTo(before));
      },
    );

    test('the first app open on a phone records and stamps', () async {
      SharedPreferences.setMockInitialValues({'user_email': email});

      await settings.recordAppOpen();

      expect(requests, hasLength(1));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('login_event_at'), isNotNull);
    });

    test(
      'a refused event is not stamped, so the next open tries again',
      () async {
        SharedPreferences.setMockInitialValues({'user_email': email});
        respond = (_) async => http.Response('nope', 500);

        await settings.recordAppOpen();
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getInt('login_event_at'), isNull);

        respond = (_) async => http.Response('{"status":"recorded"}', 200);
        await settings.recordAppOpen();
        expect(requests, hasLength(2));
      },
    );

    test('a real sign-in always records, however fresh the stamp', () async {
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        'login_event_at': nowMs(),
      });

      await settings.recordLoginEvent();

      expect(requests, hasLength(1));
    });

    test(
      'the open that follows a sign-in finds it in flight: one event',
      () async {
        SharedPreferences.setMockInitialValues({'user_email': email});
        final gate = Completer<void>();
        respond = (_) async {
          await gate.future;
          return http.Response('{"status":"recorded"}', 200);
        };

        // login_page.dart records the sign-in, then AuthSync runs _checkAuth.
        final signIn = settings.recordLoginEvent();
        final again = settings.recordLoginEvent();
        final open = settings.recordAppOpen();
        gate.complete();
        await Future.wait([signIn, again, open]);

        expect(requests, hasLength(1));

        // And once it has landed, the stamp keeps the next open quiet too.
        await settings.recordAppOpen();
        expect(requests, hasLength(1));
      },
    );

    test('signed out: nothing is sent', () async {
      SharedPreferences.setMockInitialValues({});

      await settings.recordAppOpen();
      await settings.recordLoginEvent();

      expect(requests, isEmpty);
    });
  });

  group('wiring', () {
    String read(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    /// From [start] to the end of that member (the next two-space `}`).
    String slice(String src, String start) {
      final from = src.indexOf(start);
      expect(from, isNonNegative, reason: '$start not found');
      final to = src.indexOf('\n  }\n', from);
      expect(to, isNonNegative, reason: 'end of $start not found');
      return src.substring(from, to);
    }

    test("_checkAuth records an app open, not a login event", () {
      final body = slice(read('lib/main.dart'), 'Future<void> _checkAuth(');
      expect(body, contains('recordAppOpen('));
      expect(body, isNot(contains('recordLoginEvent(')));
    });

    test('both real sign-ins still record a login event', () {
      final src = read('lib/login_page.dart');
      expect(
        'recordLoginEvent()'.allMatches(src).length,
        greaterThanOrEqualTo(2),
      );
    });

    test(
      'recordAppOpen reads the stamp and checks the in-flight recording',
      () {
        final body = slice(
          read('lib/services/settings_service.dart'),
          'Future<void> recordAppOpen(',
        );
        expect(body, contains("'login_event_at'"));
        expect(body, contains('_recording != null'));
      },
    );

    test('the launch-time location lookup has a time limit', () {
      final src = read('lib/services/settings_service.dart');
      final at = src.indexOf('getCurrentPosition(');
      expect(at, isNonNegative);
      expect(src.substring(at, src.indexOf(');', at)), contains('timeLimit:'));
    });
  });
}
