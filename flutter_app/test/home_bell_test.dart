import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/services/case_file_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Home's notification bell. It made two raw GETs one after the other, so a
/// failed notifications request skipped the app-update check, and kept
/// nothing, so a cold start offline showed an empty bell ("You're all caught
/// up!") over notifications the phone had already seen: a network failure
/// rendered as a fact. Viewing left the badge up until the next 30-second
/// poll, and pulling Home down inside the feed's 2-min TTL fetched nothing
/// and never touched the bell.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Both support seams are left refusing. Reading either shipped seam
  /// once builds the real IOClient, so a test added later that forgets to
  /// install one fails loudly instead of reaching api.goyonders.com.
  tearDown(() {
    SupportService.client =
        MockClient((_) async => http.Response('no client in this test', 503));
    CaseFileCache.instance.client =
        MockClient((_) async => http.Response('no client in this test', 503));
  });

  group('source guards', () {
    String source() =>
        File('lib/home_page.dart').readAsStringSync().replaceAll('\r\n', '\n');

    /// From [marker] to the end of that method (its closing brace at
    /// class-member depth).
    String method(String s, String marker) {
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    test('pulling Home down forces the feed and the bell', () {
      final s = source();
      final at = s.indexOf('RefreshIndicator(');
      expect(at, isNonNegative);
      final indicator = s.substring(
        at,
        s.indexOf('child: SingleChildScrollView', at),
      );
      expect(
        indicator,
        contains('fetchData(force: true)'),
        reason:
            'inside the 2-min TTL an unforced get answers from the '
            'cache, so the pull fetched nothing',
      );
      expect(
        indicator,
        contains('_fetchNotifications(force: true)'),
        reason: 'the pull never refreshed the bell',
      );
    });

    test('the 30-second poll stays unforced', () {
      final s = source();
      final at = s.indexOf('onTick: () {');
      expect(at, isNonNegative);
      final tick = s.substring(at, s.indexOf('\n      },', at));
      expect(tick, contains('fetchData();'));
      expect(tick, contains('_fetchNotifications();'));
      expect(
        tick,
        isNot(contains('force: true')),
        reason: 'a forced poll would skip the cache every 30 s',
      );
    });

    test('no raw GET of the bell\'s endpoints remains', () {
      final s = source();
      final raw = RegExp(
        r'http\.get\([^;]*(/api/connect/notifications|/api/app/app-updates)',
      );
      expect(
        raw.hasMatch(s),
        isFalse,
        reason: 'a raw GET keeps nothing to show offline',
      );
      expect(
        method(s, 'Future<void> _fetchNotifications('),
        contains('Future.wait('),
        reason:
            'one after the other, a failed notifications request '
            'skipped the app-update check',
      );
    });

    test('opening the sheet fetches fresh', () {
      expect(
        method(source(), 'Future<void> _showNotificationsSheet()'),
        contains('await _fetchNotifications(force: true)'),
      );
    });

    test('every change to the list fences off the replies before it', () {
      final s = source();
      final changed = method(s, 'void _bellChanged()');
      expect(changed, contains('_bellFloor = _bellSeq'));
      expect(
        changed,
        contains("invalidate('notifs:')"),
        reason:
            'the offline fallback would answer with the list from before '
            'the change',
      );
      for (final m in [
        'Future<void> _markNotificationsViewed()',
        'Future<void> _dismissNotification(',
        'Future<void> _clearAllNotifications()',
      ]) {
        expect(
          '_bellChanged();'.allMatches(method(s, m)).length,
          2,
          reason:
              '$m: once when the change is made and once when its request '
              'returns, for the replies sent while it was on its way',
        );
      }
    });

    test('a change on its way is always released', () {
      final s = source();
      for (final m in [
        'Future<void> _markNotificationsViewed()',
        'Future<void> _dismissNotification(',
        'Future<void> _clearAllNotifications()',
      ]) {
        final body = method(s, m);
        expect('_bellPending++'.allMatches(body).length, 1, reason: m);
        final fin = body.indexOf('} finally {');
        expect(
          fin,
          isNonNegative,
          reason: '$m: a throw or a timeout would hold every reply forever',
        );
        expect(body.indexOf('_bellPending--'), greaterThan(fin), reason: m);
      }
      final dismiss = method(s, 'Future<void> _dismissNotification(');
      expect(
        dismiss.indexOf('_bellPending++'),
        greaterThan(dismiss.indexOf('isEmpty) return;')),
        reason: 'counted before the early return, it was never released',
      );
    });

    test('viewing clears the badge before the stamp is sent', () {
      final m = method(source(), 'Future<void> _markNotificationsViewed()');
      final seen = m.indexOf("n['seen'] = true");
      final post = m.indexOf('.post(');
      expect(seen, isNonNegative);
      expect(post, isNonNegative);
      expect(
        seen,
        lessThan(post),
        reason: 'the badge waited on the stamp, which has a 30 s timeout',
      );
    });

    test('every poll asks the server for the list', () {
      expect(
        method(source(), 'Future<void> _fetchNotifications('),
        contains('ttl: Duration.zero'),
        reason:
            'inside a TTL a poll answered from the cache, and the '
            'half-TTL refresh behind it was never painted',
      );
    });

    test('a swiped row is removed by its id', () {
      final s = source();
      expect(
        s,
        isNot(contains('_notifications.remove(n)')),
        reason:
            'by identity it missed once a poll had replaced the list, and '
            'the dismissed row stayed in the tree',
      );
      expect(
        RegExp(
          r"_notifications\s*\.removeWhere\(\(x\) => x\['id'\] == n\['id'\]\)",
        ).hasMatch(s),
        isTrue,
      );
    });

    test('no comment says viewing deletes', () {
      expect(
        source(),
        isNot(contains('deleted server-side')),
        reason:
            'the server marks them seen and keeps them an hour; '
            'pinned team notices stay until cleared',
      );
    });
  });

  group('the bell', () {
    const email = 'ada@example.com';
    final cache = ApiCache.instance;
    late List<Uri> requests;

    /// The feed, so Home paints its header (and the bell) rather than the
    /// skeleton or the error page. No photos: the test cannot load them.
    final lastFeed = jsonEncode({
      'highlights': <Object>[],
      'destinations': <Object>[],
      'config': {
        'categories': ['Waterfalls'],
      },
    });

    final oneUnseen = jsonEncode({
      'notifications': [
        {
          'id': 7,
          'type': 'admin',
          'payload': {'title': 'Ridge path closed', 'body': 'Until Friday.'},
          'created_at': '2026-10-01 09:00:00',
          'seen': false,
          'pinned': false,
        },
      ],
    });
    final oneUpdate = jsonEncode({
      'updates': [
        {'id': 'v41', 'title': 'GoYo got faster', 'body': 'Update today.'},
      ],
    });
    final noUpdates = jsonEncode({'updates': <Object>[]});
    final twoUnseen = jsonEncode({
      'notifications': [
        {
          'id': 8,
          'type': 'admin',
          'payload': {'title': 'Lagoon open again', 'body': 'From today.'},
          'created_at': '2026-10-02 09:00:00',
          'seen': false,
          'pinned': false,
        },
        ...(jsonDecode(oneUnseen)['notifications'] as List),
      ],
    });

    String hoursOld(String body) =>
        '${DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch}'
        '|$body';

    void seed({String? notifs}) => SharedPreferences.setMockInitialValues({
      'user_email': email,
      'api_cache:home:$email': hoursOld(lastFeed),
      if (notifs != null) 'api_cache:notifs:$email': hoursOld(notifs),
    });

    bool isNotifs(Uri u) => u.path.startsWith('/api/connect/notifications/');
    bool isUpdates(Uri u) => u.path == '/api/app/app-updates';

    /// Answers each request with [answer] for its kind; null never answers.
    void serve({
      Future<http.Response> Function()? notifs,
      Future<http.Response> Function()? updates,
      Future<http.Response> Function()? home,
    }) {
      cache.fetcher = (uri, {headers}) {
        requests.add(uri);
        final answer = isNotifs(uri)
            ? notifs
            : isUpdates(uri)
            ? updates
            : uri.path == '/api/app/home'
            ? home
            : null;
        return answer?.call() ?? Completer<http.Response>().future;
      };
    }

    Future<http.Response> offline() async =>
        throw const SocketException('Failed host lookup');
    Future<http.Response> Function() ok(String body) =>
        () async => http.Response(body, 200);

    /// What the bell sent: the stamp, swipes, Clear all.
    late List<http.Request> sent;

    /// The client HomePage ships with, put back after each test so a later
    /// HomePage test in this run cannot inherit a mock.
    late http.Client shipped;
    setUpAll(() => shipped = HomePage.bellClient);

    setUp(() {
      GeolocatorPlatform.instance = _FakeGeolocator(); // no fix
      requests = [];
      cache.resetForTest();
      sent = [];
      HomePage.bellClient = MockClient((req) async {
        sent.add(req);
        return http.Response('{"status": "ok"}', 200);
      });
    });

    tearDown(() {
      cache.resetForTest();
      HomePage.bellClient = shipped;
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpHome(
      WidgetTester tester, {
      bool active = false,
      VoidCallback? onOpenConnect,
    }) async {
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildGoYoTheme(
            dark: false,
            systemBars: SystemUiOverlayStyle.dark,
          ),
          // Not active unless a test needs the 30-second poll; the poll
          // itself is ForegroundPoller's own business.
          home: Scaffold(
            body: HomePage(active: active, onOpenConnect: onOpenConnect),
          ),
        ),
      );
      await settle(tester);
    }

    Future<void> pull(WidgetTester tester) async {
      await tester.fling(
        find.text('New places. New stories. Same you.'),
        const Offset(0, 300),
        1000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // the scroll settles
      await tester.pump(const Duration(seconds: 1)); // the indicator settles
      await settle(tester);
    }

    Future<void> openSheet(WidgetTester tester, String label) async {
      await tester.tap(find.byTooltip(label));
      await settle(tester);
    }

    /// A tap on the scrim above the sheet closes it.
    Future<void> closeSheet(WidgetTester tester) async {
      await tester.tapAt(const Offset(200, 40));
      await settle(tester);
    }

    // The count is in the bell's label: the badge alone is a red dot a
    // screen reader cannot see.
    // Getters: the finder checks semantics are on when it is built, which is
    // only inside a test.
    Finder oneNew() => find.bySemanticsLabel('Notifications, 1 new');
    Finder noneNew() => find.bySemanticsLabel('Notifications');

    testWidgets('offline, a cold start shows the last known list', (
      tester,
    ) async {
      seed(notifs: oneUnseen);
      serve(notifs: offline, updates: offline, home: offline);

      await pumpHome(tester);

      expect(
        requests.where(isNotifs),
        hasLength(1),
        reason: 'hours old, the list is still asked for',
      );
      expect(
        oneNew(),
        findsOneWidget,
        reason: 'a network failure is not an empty bell',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets("an answer to a photo report can be read to its end", (
      tester,
    ) async {
      final reply = '${'We checked the photo you reported. ' * 8}Thank you.';
      final notice = jsonEncode({
        'notifications': [
          for (final (id, kind) in [(9, 'photo_report_reply'), (8, null)])
            {
              'id': id,
              'type': 'admin',
              'payload': {'title': 'Notice $id', 'body': reply, 'kind': kind},
              'created_at': '2026-12-03 09:00:00',
              'seen': false,
              'pinned': true,
            },
        ],
      });
      seed(notifs: notice);
      serve(notifs: ok(notice), updates: ok(noUpdates), home: ok(lastFeed));
      await pumpHome(tester);
      await openSheet(tester, 'Notifications, 2 new');

      final shown = tester.widgetList<Text>(find.text(reply)).toList();
      expect(shown, hasLength(2));
      expect(shown[0].maxLines, isNull, reason: 'the answer, whole');
      expect(shown[1].maxLines, 2, reason: 'other notices are as they were');
    });

    testWidgets('app updates do not wait for notifications', (tester) async {
      seed();
      serve(updates: ok(oneUpdate), home: ok(lastFeed)); // notifs hang

      await pumpHome(tester);

      expect(requests.where(isNotifs), hasLength(1));
      expect(
        requests.where(isUpdates),
        hasLength(1),
        reason:
            'one after the other, a slow notifications request held '
            'the app-update check behind it',
      );
      expect(oneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed notifications still show the app update', (
      tester,
    ) async {
      seed();
      serve(notifs: offline, updates: ok(oneUpdate), home: ok(lastFeed));

      await pumpHome(tester);

      expect(
        oneNew(),
        findsOneWidget,
        reason: 'a throw in the first request skipped the second',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed app-update check still shows notifications', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: offline, home: ok(lastFeed));

      await pumpHome(tester);

      expect(oneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the sheet clears the badge without another fetch', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));

      await pumpHome(tester);
      expect(oneNew(), findsOneWidget);

      await tester.tap(find.byTooltip('Notifications, 1 new'));
      await settle(tester);
      expect(
        find.text('Ridge path closed'),
        findsOneWidget,
        reason: 'the sheet did not open',
      );
      expect(
        requests.where(isNotifs),
        hasLength(2),
        reason: 'opening the sheet fetches fresh',
      );

      // A tap on the scrim above the sheet closes it.
      await tester.tapAt(const Offset(200, 40));
      await settle(tester);
      expect(find.text('Ridge path closed'), findsNothing);

      expect(requests.where(isNotifs), hasLength(2));
      expect(
        oneNew(),
        findsNothing,
        reason: 'the badge stayed up until the next 30-second poll',
      );
      expect(noneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pulling Home down refetches the feed and the bell', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));

      await pumpHome(tester);
      final feeds = requests.where((u) => u.path == '/api/app/home').length;
      final bells = requests.where(isNotifs).length;
      expect(feeds, 1);

      await pull(tester);

      expect(
        requests.where((u) => u.path == '/api/app/home').length,
        feeds + 1,
        reason: 'inside the 2-min TTL the feed answered from the cache',
      );
      expect(
        requests.where(isNotifs).length,
        bells + 1,
        reason: 'the pull never refreshed the bell',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('online, a cold start shows the list on disk at once', (
      tester,
    ) async {
      seed(notifs: oneUnseen);
      serve(updates: ok(noUpdates), home: ok(lastFeed)); // notifs hang

      await pumpHome(tester);

      expect(requests.where(isNotifs), hasLength(1));
      expect(
        oneNew(),
        findsOneWidget,
        reason:
            'the unseen list on disk showed no badge until the network '
            'answered: unmeasured, shown as zero',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('every 30-second poll paints what the server says', (
      tester,
    ) async {
      seed();
      var calls = 0;
      serve(
        notifs: () => ok(++calls == 1 ? oneUnseen : twoUnseen)(),
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );

      await pumpHome(tester, active: true);
      expect(oneNew(), findsOneWidget);

      await tester.pump(const Duration(seconds: 30));
      await settle(tester);

      expect(
        calls,
        2,
        reason: 'inside its TTL the poll answered from the cache',
      );
      expect(find.bySemanticsLabel('Notifications, 2 new'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a reply sent before viewing does not bring the badge back', (
      tester,
    ) async {
      seed();
      final held = Completer<http.Response>();
      var calls = 0;
      serve(
        notifs: () => ++calls == 2 ? held.future : ok(oneUnseen)(),
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );

      await pumpHome(tester);
      expect(oneNew(), findsOneWidget);

      // A pull whose bell reply is still on its way while the sheet is
      // opened and closed.
      await pull(tester);
      expect(calls, 2);
      await openSheet(tester, 'Notifications, 1 new');
      expect(find.text('Ridge path closed'), findsOneWidget);
      await closeSheet(tester);
      expect(oneNew(), findsNothing);

      // The server's answer from before the viewing lands last.
      held.complete(http.Response(oneUnseen, 200));
      await settle(tester);

      expect(
        oneNew(),
        findsNothing,
        reason:
            'a reply sent before the viewing put the cleared badge back '
            'until the next poll',
      );
      expect(noneNew(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a poll sent while the sheet was open does not either', (
      tester,
    ) async {
      seed();
      final held = Completer<http.Response>();
      var calls = 0;
      serve(
        notifs: () => ++calls == 3 ? held.future : ok(oneUnseen)(),
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );

      await pumpHome(tester, active: true);
      await openSheet(tester, 'Notifications, 1 new');
      // The 30-second poll asks again behind the open sheet, newer than the
      // sheet's own list, and is still on its way when the sheet closes.
      await tester.pump(const Duration(seconds: 30));
      await settle(tester);
      expect(calls, 3);
      await closeSheet(tester);
      expect(oneNew(), findsNothing);

      held.complete(http.Response(oneUnseen, 200));
      await settle(tester);

      expect(
        oneNew(),
        findsNothing,
        reason:
            'sent before the viewing, it is the server\'s answer from '
            'before the stamp',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('an older reply does not land over a newer one', (
      tester,
    ) async {
      seed();
      final held = Completer<http.Response>();
      var calls = 0;
      serve(
        notifs: () => switch (++calls) {
          1 => ok(oneUnseen)(),
          2 => held.future,
          _ => ok(twoUnseen)(),
        },
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );

      await pumpHome(tester);
      await pull(tester); // its bell reply is held
      await openSheet(tester, 'Notifications, 1 new'); // the sheet's is not
      expect(find.text('Lagoon open again'), findsOneWidget);

      held.complete(http.Response(oneUnseen, 200));
      await settle(tester);

      // Behind the sheet, so the bell's route is not the current one.
      expect(
        find.bySemanticsLabel('Notifications, 2 new', skipOffstage: false),
        findsOneWidget,
        reason: 'the pull\'s reply, sent before the sheet\'s, replaced its '
            'newer list',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the badge clears before the stamp comes back', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));
      final stamp = Completer<http.Response>();
      HomePage.bellClient = MockClient((req) {
        sent.add(req);
        return stamp.future;
      });

      await pumpHome(tester);
      await openSheet(tester, 'Notifications, 1 new');
      await closeSheet(tester);

      expect(
        sent.where((r) => r.url.path.endsWith('/seen')),
        hasLength(1),
        reason: 'the stamp is still on its way',
      );
      expect(
        oneNew(),
        findsNothing,
        reason: 'the badge waited on the stamp, which has a 30 s timeout',
      );

      stamp.complete(http.Response('{"status": "ok"}', 200));
      await settle(tester);
      expect(oneNew(), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a poll answered while the stamp is on its way is ignored', (
      tester,
    ) async {
      seed();
      // The stamped list, plus one that arrived after it.
      final afterStamp = jsonEncode({
        'notifications': [
          for (final n in (jsonDecode(twoUnseen)['notifications'] as List))
            {...n, 'seen': n['id'] == 7},
        ],
      });
      var calls = 0;
      serve(
        notifs: () => ok(++calls <= 3 ? oneUnseen : afterStamp)(),
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );
      final stamp = Completer<http.Response>();
      HomePage.bellClient = MockClient((req) {
        sent.add(req);
        return stamp.future;
      });

      await pumpHome(tester, active: true);
      await openSheet(tester, 'Notifications, 1 new');
      await closeSheet(tester); // the stamp goes out and is held
      expect(oneNew(), findsNothing);

      // The 30-second poll reaches the server before the stamp does and
      // comes back unseen, all while the stamp is still out. Short of the
      // stamp's own 30 s timeout, which would release it.
      await tester.pump(const Duration(seconds: 29, milliseconds: 500));
      await tester.pump();
      expect(requests.where(isNotifs), hasLength(3));
      expect(
        oneNew(),
        findsNothing,
        reason:
            'sent after the first fence, the poll was above the floor and '
            'put the badge back',
      );

      stamp.complete(http.Response('{"status": "ok"}', 200));
      await settle(tester);
      expect(oneNew(), findsNothing);

      // Once the stamp is back, the next poll paints as usual.
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(requests.where(isNotifs), hasLength(4));
      expect(
        oneNew(),
        findsOneWidget,
        reason: 'the bell stopped painting after the change was released',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a bell that could not be fetched does not claim to be empty', (
      tester,
    ) async {
      seed(); // a first launch: nothing on disk for the bell
      serve(notifs: offline, updates: offline, home: offline);

      await pumpHome(tester);
      await openSheet(tester, 'Notifications');

      expect(
        find.text("You're all caught up!"),
        findsNothing,
        reason: 'a network failure is not an empty list',
      );
      expect(find.text("Couldn't check for notifications"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a swipe after a poll replaced the list removes the row', (
      tester,
    ) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));

      await pumpHome(tester, active: true);
      await openSheet(tester, 'Notifications, 1 new');
      // The 30-second poll lands behind the open sheet with a new copy of
      // the same list.
      await tester.pump(const Duration(seconds: 30));
      await settle(tester);

      await tester.drag(find.text('Ridge path closed'), const Offset(-500, 0));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(
        tester.takeException(),
        isNull,
        reason:
            'removed by identity, the swiped row stayed in the poll\'s '
            'copy: "A dismissed Dismissible widget is still part of the '
            'tree"',
      );
      expect(find.text('Ridge path closed'), findsNothing);
      expect(
        sent.where((r) => r.method == 'DELETE' && r.url.path.endsWith('/7')),
        hasLength(1),
      );
    });

    // ── A message from us ──────────────────────────────────────────────
    //
    // The bell row `_support_bell` writes for a conversation with us
    // (backend/main.py:7838). Its type stays 'admin' on purpose, so a build
    // that knows nothing about support still renders it as a plain notice —
    // which is the trap worth pinning here twice over. The discriminator is
    // payload['kind'], so an ordinary team notice, a path that has shipped
    // for months, must still stay put when it is tapped; and the payload
    // carries no message text at all, because a notification shade is read
    // over somebody's shoulder.

    /// One bell row exactly as the server sends it. [kind] null is an
    /// ordinary notice; [extra] adds a field the server never sends, so a
    /// test can say the row does not reach for one.
    Map<String, dynamic> supportRow(
      int id,
      String title, {
      Object? ref = 'general',
      String? kind = 'support_message',
      Map<String, dynamic> extra = const {},
    }) => {
      'id': id,
      'type': 'admin',
      'payload': {
        'title': title,
        // SUPPORT_NOTICE_BODY (backend/main.py:7811): one fixed line for
        // every conversation, never the message.
        'body': 'Sent you a message.',
        'kind': ?kind,
        'ref': ?ref,
        ...extra,
      },
      'created_at': '2026-12-13 09:00:00',
      'seen': false,
      'pinned': false,
    };

    String bell(List<Map<String, dynamic>> list) =>
        jsonEncode({'notifications': list});

    /// A conversation with nothing in it yet, so the chat a tap opens builds
    /// as itself rather than as its offline line.
    void serveThread() => SupportService.client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'conversation': {
            'ref': 'general',
            'kind': 'general',
            'title': 'GoYo Chat Support',
            'status': null,
            'unread': 0,
            'last_at': '2026-12-13T10:00:00',
            'last_text': 'Sent you a message.',
            'last_from': 'support',
            'case': null,
          },
          'messages': <Object>[],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );

    /// Home with [list] in the bell and its sheet open.
    Future<void> openWith(
      WidgetTester tester,
      List<Map<String, dynamic>> list, {
      VoidCallback? onOpenConnect,
    }) async {
      seed();
      serve(
        notifs: ok(bell(list)),
        updates: ok(noUpdates),
        home: ok(lastFeed),
      );
      await pumpHome(tester, onOpenConnect: onOpenConnect);
      await openSheet(tester, 'Notifications, ${list.length} new');
    }

    testWidgets('a message from us wears the chat icon', (tester) async {
      await openWith(tester, [supportRow(11, 'GoYo Chat Support')]);

      expect(
        find.byIcon(Icons.chat_bubble_rounded),
        findsOneWidget,
        reason: 'the one admin row that is also a conversation',
      );
      expect(
        find.byIcon(Icons.campaign_rounded),
        findsNothing,
        reason: 'the megaphone is a team notice, which this is not',
      );
    });

    testWidgets('it says what the server said and nothing else', (
      tester,
    ) async {
      // The text of the message, in the payload the server would never put
      // it in: a row that reached for a preview would find this.
      await openWith(tester, [
        supportRow(
          11,
          'GoYo Chat Support',
          extra: const {'text': 'About the card ending 4321'},
        ),
      ]);

      expect(find.text('GoYo Chat Support'), findsOneWidget);
      expect(find.text('Sent you a message.'), findsOneWidget);
      expect(
        find.text('About the card ending 4321'),
        findsNothing,
        reason:
            'a shade is read over somebody\'s shoulder, so the payload '
            'carries no message text and the row invents none',
      );
    });

    testWidgets('tapping one opens that conversation', (tester) async {
      serveThread();
      // Two conversations with their own refs, and the SECOND is tapped: a
      // row that opened a hardcoded ref, or the first row's, would pass a
      // test that only ever had one.
      await openWith(tester, [
        supportRow(11, 'Dunluce Castle', ref: 'qK3n8dX1yR0bTfU7sPzLm2A'),
        supportRow(12, 'GoYo Chat Support', ref: 'general'),
      ]);

      await tester.tap(find.text('GoYo Chat Support'));
      await settle(tester);
      await settle(tester);

      expect(find.byType(SupportChatPage), findsOneWidget);
      expect(
        tester.widget<SupportChatPage>(find.byType(SupportChatPage)).ref,
        'general',
        reason: 'the tapped row\'s own ref, not the first row\'s',
      );
      expect(
        AppRouting.openSupportRef.value,
        isNull,
        reason:
            'left set, the next rebuild would push this chat again over '
            'somebody who has already arrived',
      );
      expect(tester.takeException(), isNull);
      // Down, so nothing the chat started leaves a pending Timer.
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the other conversation opens too', (tester) async {
      serveThread();
      // The same two rows, tapped the other way round, so neither ref can be
      // the one this page always opens.
      await openWith(tester, [
        supportRow(11, 'Dunluce Castle', ref: 'qK3n8dX1yR0bTfU7sPzLm2A'),
        supportRow(12, 'GoYo Chat Support', ref: 'general'),
      ]);

      await tester.tap(find.text('Dunluce Castle'));
      await settle(tester);
      await settle(tester);

      expect(
        tester.widget<SupportChatPage>(find.byType(SupportChatPage)).ref,
        'qK3n8dX1yR0bTfU7sPzLm2A',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (kind, title, says, icon) in [
      ('group_message', 'New group message',
        'You have a new message in a group.', Icons.forum_rounded),
      ('group_invite', 'Group invitation',
        'You have been invited to a group.', Icons.group_add_rounded),
      ('connection_request', 'New connection request',
        'Someone would like to connect with you.', Icons.person_add_rounded),
    ]) {
      testWidgets('$kind says what it is and leads to Connect', (tester) async {
        var opened = 0;
        await openWith(
          tester,
          [
            // The body is for an app that does not know the kind.
            supportRow(11, title, kind: kind, ref: 'g-1',
                extra: const {'body': 'Update GoYo to see it.'}),
          ],
          onOpenConnect: () => opened++,
        );
        expect(find.text(title), findsOneWidget);
        expect(find.text(says), findsOneWidget);
        expect(find.textContaining('Update GoYo'), findsNothing);
        expect(find.byIcon(icon), findsOneWidget);

        await tester.tap(find.text(title));
        await settle(tester);
        await settle(tester);

        expect(opened, 1);
        expect(find.text(title), findsNothing, reason: 'the sheet closed');
        expect(AppRouting.openGroupRef.value,
            kind == 'group_message' ? 'g-1' : isNull);
        expect(AppRouting.openChatsList.value, kind != 'group_message');
        AppRouting.consumeGroup();
        AppRouting.consumeChatsList();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a connection that began with a link opens the trip',
        (tester) async {
      var opened = 0;
      await openWith(
        tester,
        [
          {
            ...supportRow(11, ''),
            'type': 'match',
            'payload': {'match_id': 42, 'trip_ref': 't-1',
              'other': {'first_name': 'Asha'}},
          },
        ],
        onOpenConnect: () => opened++,
      );
      expect(find.text('You and Asha are now connected. Open the trip they '
          'shared.'), findsOneWidget);
      await tester.tap(find.text('New connection'));
      await settle(tester);
      await settle(tester);
      expect(opened, 0);
      expect(find.text('New connection'), findsNothing);
      expect(AppRouting.openTab.value, NotificationTarget.sharedTrip);
      expect(AppRouting.takeTrip(), 't-1');
      AppRouting.consumeTab();
    });

    testWidgets('a shared trip says so and opens its chat', (tester) async {
      var opened = 0;
      await openWith(
        tester,
        [
          {
            ...supportRow(11, ''),
            'type': 'message',
            'payload': {'kind': 'trip', 'match_id': 42,
              'text': 'Someone shared a trip with you'},
          },
        ],
        onOpenConnect: () => opened++,
      );
      await tester.tap(find.text('Someone shared a trip with you'));
      await settle(tester);
      await settle(tester);
      expect((opened, AppRouting.openChatMatchId.value), (1, 42));
      AppRouting.consumeChat();
    });

    testWidgets('an ordinary team notice still stays put', (tester) async {
      seed();
      serve(notifs: ok(oneUnseen), updates: ok(noUpdates), home: ok(lastFeed));
      await pumpHome(tester);
      await openSheet(tester, 'Notifications, 1 new');

      await tester.tap(find.text('Ridge path closed'));
      await settle(tester);
      await settle(tester);

      expect(
        find.byType(SupportChatPage),
        findsNothing,
        reason:
            'a notice with no kind is the message; sending somebody who '
            'tapped one into a chat with us is the live regression',
      );
      expect(
        find.text('Ridge path closed'),
        findsOneWidget,
        reason: 'the sheet it was read in is still open',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('so does a kind this build has never heard of', (tester) async {
      await openWith(tester, [
        supportRow(11, 'Something new', kind: 'future_thing'),
      ]);

      expect(
        find.byIcon(Icons.campaign_rounded),
        findsOneWidget,
        reason: 'from a newer server, and a notice until this build knows it',
      );
      await tester.tap(find.text('Something new'));
      await settle(tester);
      await settle(tester);

      expect(find.byType(SupportChatPage), findsNothing);
      expect(find.text('Something new'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a message from us with no usable ref stays put', (
      tester,
    ) async {
      // No ref at all, and a ref that is not a string: 'general' is a real
      // thread we read, so falling back to it would land somebody's reply
      // about their own case where nobody is looking for it.
      await openWith(tester, [
        supportRow(11, 'No ref at all', ref: null),
        supportRow(12, 'A number for a ref', ref: 42),
      ]);

      for (final title in ['No ref at all', 'A number for a ref']) {
        await tester.tap(find.text(title));
        await settle(tester);
        await settle(tester);
        expect(find.byType(SupportChatPage), findsNothing, reason: title);
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(AppRouting.openSupportRef.value, isNull);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Extends rather than implements the platform, which is what passes its
/// token check. Location services off: Home's quiet lookup gives up at once.
class _FakeGeolocator extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => false;
}
