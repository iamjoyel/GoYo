import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/profile_page.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/profile_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/widgets/soft.dart';

/// Profile cached nothing and made three sequential GETs on every open. Until
/// the last one answered, the saved count read "0 saved spots" and the XP bar
/// sat empty -- neither gated on having asked -- and any ProgressSync ping
/// with no data behind it (sign-out's clear(), the offline queue's notify())
/// put "Level 0 · 0 XP" up as fact.
///
/// These pin the page's side of ProfileCache: what is on disk paints before
/// the network answers and stays through a failure, a live ProgressSync beats
/// the disk copy, nothing unmeasured is shown as zero, live updates are
/// written through, and the avatar is stored in the canonical form the shell
/// reads (an absolute one defeats the thumb, and the two would keep
/// rewriting the key).
const _email = 'ada@example.com';

/// A `/progress` display payload at [level]. No `completed_place_ids`, so
/// applying it never reaches into the offline visit queue.
Map<String, dynamic> _progress(int level) => {
      'total_xp': level * 20,
      'level': level,
      'xp_into_level': 5,
      'xp_for_next_level': 40,
      'level_progress': 0.125,
      'completed_count': level + 1,
    };

/// Which of Profile's three requests a path is.
String _endpoint(String path) {
  if (path.endsWith('/progress')) return 'progress';
  if (path.endsWith('/saved-places')) return 'saved-places';
  return 'user';
}

void main() {
  final cache = ProfileCache.instance;
  final avatars = AvatarCache.instance;
  final realReadDisk = avatars.readDisk;
  final realDownload = avatars.download;
  late http.Client realClient;
  late http.Client realProgressClient;

  /// Every request waits on this until the test releases it. Made inside the
  /// test body, not in setUp: a Completer completes in the zone it was made
  /// in, and only the test's fake-async zone is driven by pump().
  late Completer<void> gate;

  /// What each endpoint answers once released; a 500 for any not set.
  late Map<String, http.Response> answers;

  /// URLs the avatar warm-up asked the disk for.
  late List<String> diskReads;

  setUpAll(() {
    realClient = cache.client;
    realProgressClient = ProgressSync.instance.client;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(
        {'user_email': _email, 'user_name': 'Ada'});
    ProgressSync.instance.clear();
    answers = {};
    diskReads = [];
    cache.client = MockClient((req) async {
      await gate.future;
      return answers[_endpoint(req.url.path)] ?? http.Response('error', 500);
    });
    // /progress goes out through ProgressSync's client; forwarded, so it is
    // held and answered like the other two.
    ProgressSync.instance.client =
        MockClient((req) => cache.client.get(req.url, headers: req.headers));
    // The count is SavedSpotsStore's now, and /saved-places goes out through
    // its client: forwarded the same way.
    SavedSpotsStore.instance.resetForTest();
    SavedSpotsStore.instance.client =
        MockClient((req) => cache.client.get(req.url, headers: req.headers));
    // The unread count behind the Get help dot goes out through its own
    // seam. Stubbed refusing rather than left alone: unstubbed it reaches
    // the shipped pinned client, and although flutter_test answers that 400
    // -- no dot, nothing leaked, these tests still green -- it is a live
    // request on a real seam, which is the thing a stub exists to stop.
    ProfilePage.supportClient =
        MockClient((_) async => http.Response('no client in this test', 503));
    // No CacheManager, sqflite or path_provider: nothing on disk, and the
    // network is down.
    avatars.readDisk = (url) async {
      diskReads.add(url);
      return null;
    };
    avatars.download = (url) async => throw StateError('offline: $url');
  });

  tearDown(() {
    // Left refusing rather than put back: reading the shipped field even
    // once builds the real IOClient the lazy seam exists to avoid.
    ProfilePage.supportClient =
        MockClient((_) async => http.Response('no client in this test', 503));
    cache.client = realClient;
    ProgressSync.instance.client = realProgressClient;
    avatars.readDisk = realReadDisk;
    avatars.download = realDownload;
    ProgressSync.instance.clear();
    SavedSpotsStore.instance.resetForTest();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
  }

  /// Opens the tab signed in as Ada with all three requests held.
  Future<void> pumpProfile(WidgetTester tester) async {
    gate = Completer<void>();
    // Wider than a phone: the test font's glyphs are a full em each, so
    // "Explorer progress · Level 9" beside its XP overflows 480 px.
    tester.view.physicalSize = const Size(2400, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ProfilePage(onLogout: () {})),
    ));
    await settle(tester);
  }

  /// Lets every held request answer. Each test calls it before it ends, or
  /// the 10 s request timeouts are left pending.
  Future<void> release(WidgetTester tester) async {
    if (!gate.isCompleted) gate.complete();
    await settle(tester);
  }

  testWidgets('cached level and saved count paint before the network, '
      'and survive it failing', (tester) async {
    await cache.writeProgress(_email, _progress(7));
    await cache.writeSavedCount(_email, 12);

    await pumpProfile(tester);

    expect(find.text('Explorer progress · Level 7'), findsOneWidget);
    expect(find.text('12 saved spots'), findsOneWidget);

    await release(tester); // all three answer 500

    expect(find.text('Explorer progress · Level 7'), findsOneWidget,
        reason: 'a network failure is not news about the traveller');
    expect(find.text('12 saved spots'), findsOneWidget);
  });

  testWidgets('a live ProgressSync beats the disk copy', (tester) async {
    await cache.writeProgress(_email, _progress(7));
    ProgressSync.instance.apply(_progress(5));

    await pumpProfile(tester);

    expect(find.text('Explorer progress · Level 5'), findsOneWidget);
    expect(find.textContaining('Level 7'), findsNothing);

    await release(tester);

    expect(find.text('Explorer progress · Level 5'), findsOneWidget);
  });

  testWidgets("sign-out's clear() does not put Level 0 on screen",
      (tester) async {
    answers['progress'] = http.Response(jsonEncode(_progress(3)), 200);
    await pumpProfile(tester);
    await release(tester);
    expect(find.text('Explorer progress · Level 3'), findsOneWidget);

    ProgressSync.instance.clear();
    await settle(tester);

    expect(find.textContaining('Level 0'), findsNothing);
  });

  testWidgets("the offline queue's notify() with no data is not a level",
      (tester) async {
    await pumpProfile(tester);
    expect(find.text('Loading your progress…'), findsOneWidget);

    ProgressSync.instance.notify();
    await settle(tester);

    expect(find.text('Loading your progress…'), findsOneWidget);
    expect(find.textContaining('Level 0'), findsNothing);

    await release(tester);
  });

  testWidgets('nothing cached: no zero count and no empty bar until measured',
      (tester) async {
    answers['saved-places'] = http.Response(jsonEncode([1]), 200);
    await pumpProfile(tester);

    expect(find.text('Saved spots'), findsOneWidget);
    expect(find.text('0 saved spots'), findsNothing);
    expect(find.byType(SoftProgressBar), findsNothing,
        reason: 'an empty bar reads as 0% progress');
    expect(find.byType(SoftSkeleton), findsOneWidget);
    // In a start-aligned Column with no child to size it, a skeleton with no
    // width lays out at zero: present in the tree, invisible on screen.
    expect(tester.getSize(find.byType(SoftSkeleton)).width, greaterThan(0));

    await release(tester);

    expect(find.text('1 saved spot'), findsOneWidget);
  });

  testWidgets('a cached level stored as 7.0 still paints, without a crash',
      (tester) async {
    await cache.writeProgress(_email, {..._progress(7), 'level': 7.0});

    await pumpProfile(tester);

    expect(find.text('Explorer progress · Level 7'), findsOneWidget);

    await release(tester);
  });

  testWidgets('a served /progress the shared state rejects does not crash',
      (tester) async {
    // ProgressSync.apply throws on a non-int id; the old code swallowed that
    // in its catch-all, and an escape from the unawaited load is a crash.
    answers['progress'] = http.Response(
        jsonEncode({
          ..._progress(7),
          'completed_place_ids': ['x'],
        }),
        200);
    await pumpProfile(tester);
    await release(tester);

    expect(find.text('Explorer progress · Level 7'), findsOneWidget,
        reason: 'the server did answer; the page can still show it');
  });

  testWidgets('a live progress update is written through to disk',
      (tester) async {
    await pumpProfile(tester);

    ProgressSync.instance.apply(_progress(9));
    await settle(tester);

    final snap = await cache.read(_email);
    expect(snap?.progress?['level'], 9,
        reason: 'the next cold open should paint the level just earned');

    await release(tester);
  });

  testWidgets('the avatar from /user is stored canonical and warmed',
      (tester) async {
    answers['user'] = http.Response(
        jsonEncode({'profile_image_url': '${ApiConfig.mediaBase}/abc.jpg'}),
        200);
    await pumpProfile(tester);
    await release(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('profile_image_url'), '/uploads/abc.jpg',
        reason: 'the absolute form makes mediaUrl skip the thumb, and the '
            'shell would rewrite the key back on every open');
    expect(
      diskReads,
      contains(ApiConfig.mediaUrl('/uploads/abc.jpg',
          variant: ImageVariant.thumb)),
      reason: 'warmed, so the hero paints the thumb from disk',
    );
  });
}
