import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/profile_page.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/profile_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The one mark on the Get help row, and the rule it lives by.
///
/// The count comes from `GET /api/app/support/unread/{email}`
/// (backend/main.py:7705), which counts support-sent unread messages in every
/// conversation of the account. A dot is a claim that something is waiting,
/// so it is drawn only when the server said so: a transport failure, a
/// deadline, a non-200, a body that will not parse and an `unread` that is
/// not a number all leave the row exactly as it was. The project has been
/// bitten twice by the opposite -- "network failure as fact" and
/// "unmeasured as zero" -- and here they would both end in a dot that sends
/// the traveller to an empty inbox until they stop believing it.
const _email = 'ada@example.com';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  final cache = ProfileCache.instance;
  final avatars = AvatarCache.instance;

  /// Every unread request the page put on the wire, so a test can read whose
  /// address it asked about.
  late List<http.Request> sent;

  /// The page's other three requests (/user, /progress, /saved-places) are
  /// not this file's subject: they answer 500 at once, which is what the
  /// page is already built to survive, and answering rather than holding
  /// leaves no request deadline pending at the end of a test.
  void silenceTheRest() {
    cache.client = MockClient((_) async => http.Response('nope', 500));
    ProgressSync.instance.client =
        MockClient((_) async => http.Response('nope', 500));
    SavedSpotsStore.instance.resetForTest();
    SavedSpotsStore.instance.client =
        MockClient((_) async => http.Response('nope', 500));
  }

  setUp(() {
    sent = [];
    SharedPreferences.setMockInitialValues(
        {'user_email': _email, 'user_name': 'Ada'});
    ProgressSync.instance.clear();
    silenceTheRest();
    // No CacheManager, sqflite or path_provider in a widget test.
    avatars.readDisk = (url) async => null;
    avatars.download = (url) async => throw StateError('offline: $url');
  });

  /// Nothing here is put back: reading a shipped seam even once would build
  /// the real pinned `IOClient` that the lazy field exists to avoid. What is
  /// left behind refuses loudly, so a test added later that forgets to
  /// install its own fails instead of reaching api.goyonders.com.
  tearDown(() {
    final refuse =
        MockClient((_) async => http.Response('no client in this test', 503));
    ProfilePage.supportClient = refuse;
    cache.client = refuse;
    ProgressSync.instance.client = refuse;
    SavedSpotsStore.instance.client = refuse;
    SavedSpotsStore.instance.resetForTest();
    ProgressSync.instance.clear();
  });

  /// Answers the unread route with [body] at [status], recording the request.
  void serve(String body, {int status = 200}) {
    ProfilePage.supportClient = MockClient((req) async {
      sent.add(req);
      return http.Response(body, status);
    });
  }

  /// Answers nothing at all: the wire is down.
  void serveFailure() {
    ProfilePage.supportClient = MockClient((req) async {
      sent.add(req);
      throw http.ClientException('connection closed');
    });
  }

  /// Opens the tab. `pumpAndSettle` is unusable on this page -- a request
  /// deadline falls due inside the fake clock -- so the frames are counted
  /// out by hand.
  Future<void> pumpProfile(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ProfilePage(onLogout: () {})),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  final dot = find.byKey(const Key('support-unread-dot'));

  testWidgets('two waiting replies put a dot on Get help', (tester) async {
    serve(jsonEncode({'unread': 2}));

    await pumpProfile(tester);

    expect(find.text('Get help'), findsOneWidget);
    expect(dot, findsOneWidget);
  });

  testWidgets('nothing waiting is no dot', (tester) async {
    serve(jsonEncode({'unread': 0}));

    await pumpProfile(tester);

    expect(find.text('Get help'), findsOneWidget);
    expect(dot, findsNothing,
        reason: 'zero is an answer, and the answer is that nothing is waiting');
  });

  testWidgets('a request that never arrives is not a dot', (tester) async {
    serveFailure();

    await pumpProfile(tester);

    expect(sent, hasLength(1), reason: 'it did ask');
    expect(dot, findsNothing,
        reason: 'not being able to look is not news that something is waiting');
  });

  testWidgets('a server that refuses is not a dot', (tester) async {
    serve(jsonEncode({'unread': 7}), status: 500);

    await pumpProfile(tester);

    expect(dot, findsNothing,
        reason: 'a 500 is not a count, whatever its body happens to hold');
  });

  testWidgets("a body that will not parse is not a dot", (tester) async {
    serve('<html><body>Bad gateway</body></html>');

    await pumpProfile(tester);

    expect(dot, findsNothing);
  });

  testWidgets('an unread that is not a number is not a dot', (tester) async {
    serve(jsonEncode({'unread': 'lots'}));

    await pumpProfile(tester);

    expect(dot, findsNothing,
        reason: 'unreadable is unknown, and unknown is never a claim');
  });

  testWidgets('the count is asked for under the signed-in account, through '
      "the page's own seam", (tester) async {
    // Not Ada: a test that only ever signs in as one account cannot tell the
    // address being read from an address written into the page.
    const other = 'bob+1@example.com';
    SharedPreferences.setMockInitialValues(
        {'user_email': other, 'user_name': 'Bob'});
    serve(jsonEncode({'unread': 1}));

    await pumpProfile(tester);

    expect(sent, hasLength(1));
    expect(sent.single.method, 'GET');
    expect(sent.single.url.origin, Uri.parse(ApiConfig.baseUrl).origin);
    // Decoded segments: the address is in the path, escaped, as the route
    // (backend/main.py:7705) is addressed.
    expect(sent.single.url.pathSegments,
        ['api', 'app', 'support', 'unread', other]);
    expect(dot, findsOneWidget);
  });

  testWidgets('a signed-out account is never asked about', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    serve(jsonEncode({'unread': 3}));

    await pumpProfile(tester);

    expect(sent, isEmpty,
        reason: 'the route is addressed by an account; there is none');
    expect(dot, findsNothing);
  });
}
