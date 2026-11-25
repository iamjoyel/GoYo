import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_app/services/secure_http.dart' as sh;
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every session token used to die 30 days after sign-in with nothing to renew
/// it, and the app never looked at its own: it counted itself signed in while
/// it held an email. From 7 to 9 October 2026 the three testers who joined on
/// 7 September found every account screen refusing them -- Home said "We
/// couldn't reach GoYo" over a working connection -- and only a reinstall got
/// them back in. SessionGuard renews a live session, confirms a refused one,
/// and lets a dead one go without taking what the phone holds.

/// A token shaped like the server's (HS256 JWT); the signature is never
/// checked on the phone, so any will do.
String jwtFor({String sub = 'ada@example.com', int tv = 0,
    required DateTime exp, int? uid}) {
  String b64(Map<String, Object> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${b64({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${b64({
        'sub': sub,
        'tv': tv,
        'exp': exp.millisecondsSinceEpoch ~/ 1000,
        'uid': ?uid,
      })}'
      '.c2ln';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const email = 'ada@example.com';
  final guard = SessionGuard.instance;
  // A fixed "now": tokens below are dated against it.
  final t0 = DateTime.utc(2026, 10, 15, 12);
  final renewed = jwtFor(exp: t0.add(const Duration(days: 30)));

  /// Requests the guard sent, and the session-ended reasons it reported.
  late List<http.Request> sent;
  late List<String> ended;

  /// What /api/auth/refresh answers; a thrown error is no answer at all.
  late Future<http.Response> Function(http.Request) server;

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  void signedIn(String token, [Map<String, Object> extra = const {}]) =>
      SharedPreferences.setMockInitialValues(
          {'user_email': email, 'session_token': token, ...extra});

  setUp(() {
    guard.resetForTest();
    guard.now = () => t0;
    sent = [];
    ended = [];
    server = (_) async => http.Response(jsonEncode({'token': renewed}), 200);
    guard.client = MockClient((req) async {
      sent.add(req);
      return server(req);
    });
    guard.reportEnded = (reason, trigger, ageDays) => ended.add(reason);
    guard.reportRenewed = (_) {};
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  tearDown(() => guard.resetForTest());

  group('renewIfDue', () {
    test('a guest has no session to renew', () async {
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, isEmpty);
      expect(ended, isEmpty);
    });

    test('a token with more than 23 days left is left alone', () async {
      // One that names its account; one that does not is renewed at once
      // (local_account_id_test).
      signedIn(jwtFor(exp: t0.add(const Duration(days: 25)), uid: 1));
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, isEmpty);
    });

    test('a week-old token is traded for a fresh one', () async {
      final old = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(old);

      await guard.renewIfDue(trigger: 'launch');

      expect(sent, hasLength(1));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/api/auth/refresh');
      expect(sent.single.headers['Authorization'], 'Bearer $old');
      expect(await SessionTokenStore.instance.read(), renewed);
      expect((await prefs()).getString('session_token'), isNull,
          reason: 'the fresh token goes to the keystore only');
      expect(ended, isEmpty);
    });

    test("this phone's passkey for the account gets the fresh token too",
        () async {
      // The passkey is a copy of the session token: left behind, it would
      // die on the old token's day 30 and offer a sign-in that can only fail.
      final old = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(old);
      await PasskeyStore.instance.save(email: email, name: 'Ada', token: old);

      await guard.renewIfDue(trigger: 'launch');

      expect((await PasskeyStore.instance.read())!.token, renewed);
    });

    test("another account's passkey is not touched", () async {
      final old = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(old);
      await PasskeyStore.instance
          .save(email: 'bob@example.com', name: 'Bob', token: 'bobs');

      await guard.renewIfDue(trigger: 'launch');

      expect((await PasskeyStore.instance.read())!.token, 'bobs');
    });

    test('one attempt per 12 hours, whatever its outcome', () async {
      signedIn(jwtFor(exp: t0.add(const Duration(days: 20))));
      server = (_) async => http.Response('busy', 503);

      await guard.renewIfDue(trigger: 'launch');
      await guard.renewIfDue(trigger: 'resume');

      expect(sent, hasLength(1),
          reason: 'every resume would otherwise ask again');
      expect((await prefs()).getInt('session_renew_attempt_at'),
          t0.millisecondsSinceEpoch);
    });

    test('the server refusing it ends the session', () async {
      signedIn(jwtFor(exp: t0.add(const Duration(days: 20))));
      server = (_) async => http.Response('{"detail":"x"}', 401);

      await guard.renewIfDue(trigger: 'launch');

      expect(ended, ['server']);
    });

    test('no verdict is not a verdict: busy, broken or unreachable', () async {
      final old = jwtFor(exp: t0.add(const Duration(days: 20)));
      final answers = <Future<http.Response> Function(http.Request)>[
        (_) async => http.Response('slow down', 429),
        (_) async => http.Response('oops', 500),
        (_) async => http.Response('down', 503),
        (_) async => throw const SocketException('Failed host lookup'),
        (_) async => throw TimeoutException('too slow'),
      ];
      for (final answer in answers) {
        signedIn(old);
        SessionTokenStore.instance.resetForTest();
        guard.resetForTest();
        guard.now = () => t0;
        guard.reportEnded = (reason, trigger, ageDays) => ended.add(reason);
        guard.reportRenewed = (_) {};
        guard.client = MockClient((req) async {
          sent.add(req);
          return answer(req);
        });

        await guard.renewIfDue(trigger: 'launch');

        expect(await SessionTokenStore.instance.read(), old);
      }
      expect(sent, hasLength(answers.length));
      expect(ended, isEmpty, reason: 'only a 401 means the session is over');
    });

    test('a token replaced while the request was out is not overwritten',
        () async {
      signedIn(jwtFor(exp: t0.add(const Duration(days: 20))));
      server = (_) async {
        // A sign-in landed meanwhile; its token is the one to keep.
        await SessionTokenStore.instance.write('newer');
        return http.Response(jsonEncode({'token': renewed}), 200);
      };

      await guard.renewIfDue(trigger: 'launch');

      expect(await SessionTokenStore.instance.read(), 'newer');
    });

    test("an expired token by this phone's clock still asks the server",
        () async {
      // A clock set ahead must not end a session the server still accepts.
      signedIn(jwtFor(exp: t0.subtract(const Duration(days: 1))));

      await guard.renewIfDue(trigger: 'launch');

      expect(sent, hasLength(1));
      expect(await SessionTokenStore.instance.read(), renewed);
      expect(ended, isEmpty);
    });

    test('a token the phone cannot read is the server\'s to judge', () async {
      signedIn('not-a-jwt');
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, hasLength(1));
    });

    test('signed in with no token at all is no session', () async {
      SharedPreferences.setMockInitialValues({'user_email': email});
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, isEmpty);
      expect(ended, ['missing']);
    });

    test("a token for another account than the one signed in is no session",
        () async {
      signedIn(jwtFor(sub: 'eve@example.com',
          exp: t0.add(const Duration(days: 20))));
      await guard.renewIfDue(trigger: 'launch');
      expect(sent, isEmpty);
      // SessionTokenStore never hands out another account's stored token, so
      // the guard sees none at all: 'missing' rather than 'mismatch'. Either
      // way the session ends and Eve's token is never sent.
      expect(ended, ['missing']);
    });

    test('the same account in other letters is the same account', () async {
      signedIn(jwtFor(sub: 'Ada@Example.COM',
          exp: t0.add(const Duration(days: 25))));
      await guard.renewIfDue(trigger: 'launch');
      expect(ended, isEmpty);
    });
  });

  group('reportUnauthorized', () {
    // secure_http reports every 401 our API gives a request carrying a token.
    // One 401 is not proof: it is confirmed before anything ends.
    Future<void> report(String token) async {
      guard.reportUnauthorized(token);
      await guard.pending;
    }

    test('a guest has no session to end', () async {
      await report('whatever');
      expect(sent, isEmpty);
      expect(ended, isEmpty);
    });

    test('a 401 for a token the phone no longer holds is a race, not news',
        () async {
      // A sign-in replaced the token while that request was out.
      signedIn(jwtFor(exp: t0.add(const Duration(days: 20))));
      await report(jwtFor(exp: t0.subtract(const Duration(days: 3))));
      expect(sent, isEmpty);
      expect(ended, isEmpty);
    });

    test('a refused token past its own expiry ends without another request',
        () async {
      final dead = jwtFor(exp: t0.subtract(const Duration(days: 3)));
      signedIn(dead);
      await report(dead);
      expect(sent, isEmpty, reason: 'the server already said no');
      expect(ended, ['expired_local']);
    });

    test('a refused token that should be live is checked with the server',
        () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);

      await report(live);

      expect(sent.single.url.path, '/api/auth/refresh');
      expect(ended, isEmpty, reason: 'the server renewed it: still live');
      expect(await SessionTokenStore.instance.read(), renewed);
    });

    test('the server refusing it too ends the session', () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async => http.Response('{"detail":"x"}', 401);

      await report(live);

      expect(ended, ['server']);
    });

    test('a check that gets no verdict ends nothing', () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      for (final answer in <Future<http.Response> Function(http.Request)>[
        (_) async => http.Response('slow down', 429),
        (_) async => http.Response('oops', 502),
        (_) async => throw const SocketException('Failed host lookup'),
      ]) {
        signedIn(live);
        guard.resetForTest();
        guard.now = () => t0;
        guard.reportEnded = (reason, trigger, ageDays) => ended.add(reason);
        guard.reportRenewed = (_) {};
        guard.client = MockClient((req) async {
          sent.add(req);
          return answer(req);
        });
        await report(live);
      }
      expect(sent, hasLength(3));
      expect(ended, isEmpty);
    });

    test('a launch burst of 401s is one check', () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async => http.Response('{"detail":"x"}', 401);

      for (var i = 0; i < 5; i++) {
        guard.reportUnauthorized(live);
      }
      await guard.pending;

      expect(sent, hasLength(1));
      expect(ended, ['server']);
    });

    test('a launch renewal counts as the check a 401 would make', () async {
      // Both happen at a cold start; the limiter is 15 a minute per IP.
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async => http.Response('down', 503);

      await guard.renewIfDue(trigger: 'launch');
      await report(live);

      expect(sent, hasLength(1));
    });

    test('at most one server check a minute', () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async => http.Response('down', 503);
      var clock = t0;
      guard.now = () => clock;

      await report(live);
      clock = t0.add(const Duration(seconds: 30));
      await report(live);
      expect(sent, hasLength(1));

      clock = t0.add(const Duration(seconds: 61));
      await report(live);
      expect(sent, hasLength(2));
    });
  });

  group('when a session ends', () {
    /// Everything a phone signed in for a while holds, beside the session.
    final kept = <String, Object>{
      'local_saved_itineraries': '[{"id":-1,"name":"Skye"}]',
      'guest_saved_place_ids': '[3]',
      'guest_itinerary_history': '[]',
      'api_cache:home:$email': '1|{}',
      'saved_spots_v1': '{"email":"$email","ids":[1]}',
      'offline_visit_queue': '[{"place_id":7}]',
      'dismissed_update_id': 'u1',
      'theme_mode': 'dark',
    };
    final dead = jwtFor(exp: t0.subtract(const Duration(days: 3)));

    Future<void> endIt() async {
      guard.reportUnauthorized(dead);
      await guard.pending;
    }

    setUp(() async {
      signedIn(dead, {
        'user_name': 'ada',
        'first_name': 'Ada',
        'profile_image_url': '/uploads/ada.jpg',
        'session_renew_attempt_at': 1,
        ...kept,
      });
      await PasskeyStore.instance.save(email: email, name: 'Ada', token: dead);
    });

    test('only the session goes; what the phone holds stays', () async {
      // Reinstalling was the only way back in, and it took trips saved on the
      // phone with it. Letting go of a session must not.
      await endIt();

      final p = await prefs();
      for (final key in ['session_token', 'user_email', 'user_name',
          'first_name', 'profile_image_url', 'session_renew_attempt_at']) {
        expect(p.containsKey(key), isFalse, reason: '$key outlived it');
      }
      expect(
          await const FlutterSecureStorage().read(key: 'goyo_session_token'),
          isNull,
          reason: 'the keystore copy outlived it');
      for (final e in kept.entries) {
        expect(p.get(e.key), e.value, reason: '${e.key} was lost');
      }
      expect(p.getString(SessionGuard.endedEmailKey), email);
      expect(await PasskeyStore.instance.read(), isNotNull);
    });

    test('the shell lets go first, then hears the account changed', () async {
      String? atRelease = 'unset';
      String? atBump = 'unset';
      guard.start(onSessionEnded: (who) async {
        expect(who, email);
        atRelease = (await prefs()).getString('user_email');
      });
      void listener() async =>
          atBump = (await prefs()).getString('user_email');
      AuthSync.instance.addListener(listener);
      addTearDown(() => AuthSync.instance.removeListener(listener));

      await endIt();
      await Future<void>.delayed(Duration.zero);

      expect(atRelease, email,
          reason: 'push sign-out reads the session before it goes');
      expect(atBump, isNull,
          reason: 'the shell re-checks auth and must find a guest');
    });

    test('it says why, how, and how old the token was -- nothing else',
        () async {
      final seen = <String>[];
      guard.reportEnded =
          (reason, trigger, ageDays) => seen.add('$reason|$trigger|$ageDays');
      await endIt();
      // Minted 30 days before its expiry, t0 - 3 d: 33 days old.
      expect(seen, ['expired_local|401|33']);
    });

    test('a sign-in that landed meanwhile is left alone', () async {
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async {
        await (await prefs()).setString('user_email', 'bob@example.com');
        return http.Response('{"detail":"x"}', 401);
      };

      guard.reportUnauthorized(live);
      await guard.pending;

      expect((await prefs()).getString('user_email'), 'bob@example.com');
      expect(await SessionTokenStore.instance.read(), live);
      expect((await prefs()).containsKey(SessionGuard.endedEmailKey), isFalse);
      expect(ended, isEmpty);
    });

    test('asked for by the traveller, it ends and asks for the sign-in tab',
        () async {
      await guard.endNow(trigger: 'home');

      expect((await prefs()).getString('user_email'), isNull);
      expect(ended, ['user']);
      expect(guard.takeSignInRequest(), isTrue);
      expect(guard.takeSignInRequest(), isFalse, reason: 'taken once');
    });

    test('a session ends once, even when letting go of it causes another 401',
        () async {
      // Releasing the shell unregisters push with the dead token: another
      // 401, reported while the first end is still under way.
      final live = jwtFor(exp: t0.add(const Duration(days: 20)));
      signedIn(live);
      server = (_) async => http.Response('{"detail":"x"}', 401);
      var released = 0;
      guard.start(onSessionEnded: (_) async {
        released++;
        guard.reportUnauthorized(live);
        await guard.pending;
      });

      await guard.renewIfDue(trigger: 'launch');

      expect(ended, ['server']);
      expect(released, 1);
    });

    test('two ends started together end it once', () async {
      // Home's "Sign in" and a 401 report, in the same turn.
      var released = 0;
      guard.start(onSessionEnded: (_) async => released++);
      final asked = guard.endNow(trigger: 'home');
      guard.reportUnauthorized(dead);
      await Future.wait([asked, guard.pending ?? Future.value()]);

      expect(ended, hasLength(1));
      expect(released, 1);
    });

    test('a "Sign in" that lost the race asks for no tab later', () async {
      // The report's end wins; endNow's bails, and its request must not
      // linger to send some later, unrelated sign-in to the sign-in tab.
      guard.reportUnauthorized(dead);
      final asked = guard.endNow(trigger: 'home');
      await Future.wait([asked, guard.pending ?? Future.value()]);

      expect(ended, ['expired_local']);
      expect(guard.takeSignInRequest(), isFalse);
    });

    test('start() is what hears secure_http', () async {
      guard.start(onSessionEnded: (_) async {});
      sh.onSessionRejected!(dead);
      await guard.pending;
      expect(ended, ['expired_local']);
    });
  });

  group('settleEndedSession', () {
    // The wipe reaches the two photo stores, whose real disks need
    // path_provider; their own seams stand in, as in their own tests.
    late Future<void> Function() avatarDisk;
    setUp(() {
      avatarDisk = AvatarCache.instance.emptyDisk;
      AvatarCache.instance.emptyDisk = () async {};
      PeopleCache.override = _NoDisk();
    });
    tearDown(() {
      AvatarCache.instance.emptyDisk = avatarDisk;
      PeopleCache.override = null;
    });

    test('the same traveller signing back in finds everything', () async {
      SharedPreferences.setMockInitialValues({
        SessionGuard.endedEmailKey: email,
        SessionGuard.endedAccountKey: 1,
        'local_saved_itineraries': '[{"id":-1}]',
      });
      await SessionGuard.settleEndedSession(1);
      final p = await prefs();
      expect(p.containsKey(SessionGuard.endedEmailKey), isFalse);
      expect(p.containsKey(SessionGuard.endedAccountKey), isFalse);
      expect(p.getString('local_saved_itineraries'), '[{"id":-1}]');
    });

    test("someone else signing in gets the wipe a sign-out would have done",
        () async {
      SharedPreferences.setMockInitialValues({
        SessionGuard.endedEmailKey: email,
        SessionGuard.endedAccountKey: 1,
        'local_saved_itineraries': '[{"id":-1}]',
        'offline_visit_queue': '[{"place_id":7}]',
      });
      await PasskeyStore.instance.save(email: email, name: 'Ada', token: 't');

      await SessionGuard.settleEndedSession(2);

      final p = await prefs();
      expect(p.getKeys().where((k) => !k.startsWith('goyo_passkey')), isEmpty,
          reason: "Ada's trips must not be handed to Bob");
      expect(await PasskeyStore.instance.read(), isNotNull,
          reason: 'kept as sign-out keeps it; the sign-in decides its fate');
    });

    test('no ended session, nothing to settle', () async {
      SharedPreferences.setMockInitialValues({'local_saved_itineraries': '[]'});
      await SessionGuard.settleEndedSession(2);
      expect((await prefs()).getString('local_saved_itineraries'), '[]');
    });
  });

  group('readSessionClaims', () {
    test('reads who the token is for and when it ends', () {
      final exp = DateTime.utc(2026, 11, 14, 9, 30);
      final c = readSessionClaims(
          jwtFor(sub: 'Ada@Example.com', tv: 2, exp: exp));
      expect(c, isNotNull);
      expect(c!.sub, 'Ada@Example.com');
      expect(c.tv, 2);
      expect(c.expires, exp);
      expect(c.expires.isUtc, isTrue);
    });

    test('anything that is not a token reads as unknown, never a crash', () {
      final noExp = '${base64Url.encode(utf8.encode('{}'))}.'
          '${base64Url.encode(utf8.encode('{"sub":"a@b.c"}'))}.x';
      final notJson = 'a.${base64Url.encode(utf8.encode('not json'))}.c';
      for (final t in ['', 'a.b', 'a.!!!.c', notJson, noExp, 'a.b.c.d']) {
        expect(readSessionClaims(t), isNull, reason: '"$t"');
      }
    });
  });
}

/// The people-photo store with nothing behind it.
class _NoDisk extends Fake implements ImageCacheManager {
  @override
  Future<void> emptyCache() async {}
}
