import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/account_caches.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/case_file_cache.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/widgets/case_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';

/// Stands in for the disk store of people's photos, which AccountCaches
/// empties on its way past and which no test host has.
class _NoDisk extends Fake implements ImageCacheManager {
  @override
  Future<void> emptyCache() async {}
}

/// A support file is private evidence: the server sends it with
/// `Cache-Control: private, no-store` and the stored object is sealed, so the
/// bytes may be held in memory for the length of the session and nowhere
/// else. These tests pin what that costs us: one request per ref however
/// many tiles want it at once, no request at all for a file the server says
/// is gone, a bounded number of refs kept, a way back from a dropped request
/// that does not mean leaving the page, nothing cached that is not really an
/// image, one traveller's evidence never painted into another's row, and
/// none of it outliving the account it belongs to.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// The smallest real PNG — 1x1 transparent RGBA, 70 bytes — so
  /// `Image.memory` is handed bytes a decoder would actually accept.
  const png = <int>[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
    0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, //
    0, 0, 0, 13, 73, 68, 65, 84, 120, 218, 99, 252, 207, 192, 80, 15, //
    0, 4, 133, 1, 128, 132, 169, 140, 33, 0, 0, 0, 0, 73, 69, 78, 68, //
    174, 66, 96, 130,
  ];

  /// A second real PNG — the same 1x1, opaque red — so a test can say WHICH
  /// file painted and not merely that something did.
  const otherPng = <int>[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
    0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, //
    0, 0, 0, 13, 73, 68, 65, 84, 120, 218, 99, 248, 207, 192, 240, 31, //
    0, 5, 0, 1, 255, 86, 199, 47, 13, 0, 0, 0, 0, 73, 69, 78, 68, //
    174, 66, 96, 130,
  ];

  setUp(CaseFileCache.instance.clear);

  /// Every test here installs its own client, so there is nothing to put
  /// back: reading the shipped field even once would build the real
  /// `IOClient` that the lazy seam exists to avoid (see `HomePage.bellClient`
  /// for the same idiom). What is left behind instead refuses, so a later
  /// test that forgot to install a client fails loudly rather than reaching
  /// the network.
  tearDown(() => CaseFileCache.instance.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  /// One tile on a page, big enough that the placeholder's words have room.
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 160, height: 160, child: child),
          ),
        ),
      );

  /// The bytes the one painted picture was built from.
  List<int> painted(WidgetTester tester) =>
      (tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes;

  testWidgets('the same ref is fetched once, however often it is mounted',
      (tester) async {
    final asked = <String>[];
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.toString());
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'abc123')));
    await tester.pumpAndSettle();

    expect(asked, [
      '${ApiConfig.baseUrl}/api/app/support/files/abc123',
    ]);
    expect(find.byType(Image), findsOneWidget);

    // A second mount — a fresh widget on a fresh page, as reopening the
    // thread builds it — reads the bytes already in memory.
    await tester.pumpWidget(host(const SizedBox.shrink()));
    await tester.pumpWidget(host(const CaseImage(ref: 'abc123')));
    await tester.pumpAndSettle();

    expect(asked, hasLength(1), reason: 'the bytes were already held');
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('two tiles of one ref in the same frame spend one request',
      (tester) async {
    final asked = <String>[];
    final answer = Completer<void>();
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.pathSegments.last);
      // Nothing answers until both tiles have asked, which is the case the
      // held-bytes check cannot cover: a message with the same file twice,
      // or a grid and the thumbnail rail beside it, built in one frame.
      await answer.future;
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: const [
          SizedBox(width: 80, height: 80, child: CaseImage(ref: 'twice1')),
          SizedBox(width: 80, height: 80, child: CaseImage(ref: 'twice1')),
        ]),
      ),
    ));

    expect(asked, ['twice1'],
        reason: 'the second tile must join the fetch already in flight');

    answer.complete();
    await tester.pumpAndSettle();

    expect(asked, hasLength(1));
    expect(find.byType(Image), findsNWidgets(2));
  });

  testWidgets('a deleted file asks for nothing and says it has gone',
      (tester) async {
    var calls = 0;
    CaseFileCache.instance.client = MockClient((req) async {
      calls++;
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(
        host(const CaseImage(ref: 'gone999', deleted: true)));
    await tester.pumpAndSettle();

    expect(calls, 0, reason: 'the server already said the file is not there');
    expect(find.byType(Image), findsNothing);
    expect(find.text('No longer available'), findsOneWidget);
  });

  testWidgets('a 503 offers a retry, and tapping it asks again',
      (tester) async {
    var calls = 0;
    CaseFileCache.instance.client = MockClient((req) async {
      calls++;
      if (calls == 1) {
        return http.Response('{"detail":"unavailable"}', 503);
      }
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'flaky1')));
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byType(Image), findsNothing);
    expect(find.text('Tap to try again'), findsOneWidget);

    await tester.tap(find.text('Tap to try again'));
    await tester.pumpAndSettle();

    expect(calls, 2, reason: 'the tap must make the request again');
    expect(find.text('Tap to try again'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('a 200 with no body is not kept, and the retry replaces it',
      (tester) async {
    var calls = 0;
    CaseFileCache.instance.client = MockClient((req) async {
      calls++;
      // A proxy that closed early, a response cut short: a status line is
      // not a picture.
      if (calls == 1) return http.Response.bytes(const <int>[], 200);
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'empty1')));
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsNothing,
        reason: 'an empty body must not reach the decoder as a success');
    expect(CaseFileCache.instance.held('empty1'), isNull,
        reason: 'nor be held for the life of the process');
    expect(find.text('Tap to try again'), findsOneWidget);

    await tester.tap(find.text('Tap to try again'));
    await tester.pumpAndSettle();

    expect(calls, 2, reason: 'nothing was held, so the tap really asks again');
    expect(find.byType(Image), findsOneWidget);
    expect(painted(tester), png);
  });

  testWidgets('an answer for a ref the tile has left does not paint',
      (tester) async {
    final slow = Completer<void>();
    CaseFileCache.instance.client = MockClient((req) async {
      if (req.url.pathSegments.last == 'slowA') {
        await slow.future;
        return http.Response.bytes(png, 200);
      }
      return http.Response.bytes(otherPng, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'slowA')));
    await tester.pump();

    // The same tile, recycled onto another traveller's file while A's
    // request is still out — a list does this on every scroll.
    await tester.pumpWidget(host(const CaseImage(ref: 'fastB')));
    await tester.pumpAndSettle();
    expect(painted(tester), otherPng);

    slow.complete();
    await tester.pumpAndSettle();

    expect(painted(tester), otherPng,
        reason: "A's late answer must not paint into B's row");
  });

  testWidgets('past 24 refs the oldest is dropped, the newest is kept',
      (tester) async {
    final asked = <String>[];
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.pathSegments.last);
      return http.Response.bytes(png, 200);
    });

    Future<void> show(String ref) async {
      await tester.pumpWidget(host(const SizedBox.shrink()));
      await tester.pumpWidget(host(CaseImage(ref: ref)));
      await tester.pumpAndSettle();
    }

    // 25 distinct files, one more than the cache holds.
    for (var i = 0; i < 25; i++) {
      await show('f$i');
    }
    expect(asked, hasLength(25));

    await show('f24');
    expect(asked, hasLength(25), reason: 'the newest ref is still held');

    await show('f0');
    expect(asked.last, 'f0', reason: 'the oldest ref was evicted');
    expect(asked, hasLength(26));
  });

  testWidgets('a ref from the middle of the run is still held', (tester) async {
    final asked = <String>[];
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.pathSegments.last);
      return http.Response.bytes(png, 200);
    });

    Future<void> show(String ref) async {
      await tester.pumpWidget(host(const SizedBox.shrink()));
      await tester.pumpWidget(host(CaseImage(ref: ref)));
      await tester.pumpAndSettle();
    }

    for (var i = 0; i < 25; i++) {
      await show('f$i');
    }
    expect(asked, hasLength(25));

    // The bound is "at least this many", not only "at most": a cache that
    // held one ref would pass the eviction test above and still refetch the
    // whole thread on every scroll back up it.
    await show('f12');
    expect(asked, hasLength(25),
        reason: 'f12 is well inside the bound and must not have been dropped');
  });

  testWidgets('a fetch still out at sign-out is not kept for the next account',
      (tester) async {
    // The gap AccountCaches warns about one function above ApiCache's clear:
    // a request already in flight when the account goes, landing afterwards.
    // Its answer is owed to the tile that asked, but keeping it would leave
    // one traveller's evidence in memory for whoever signs in next.
    final slow = Completer<void>();
    final asked = <String>[];
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.pathSegments.last);
      if (asked.length == 1) await slow.future;
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'priv2')));
    await tester.pump();
    expect(asked, ['priv2']);

    CaseFileCache.instance.clear();   // what clearBeforeWipe does to this one
    slow.complete();
    await tester.pumpAndSettle();

    expect(CaseFileCache.instance.held('priv2'), isNull,
        reason: 'the answer arrived after the account went');

    await tester.pumpWidget(host(const SizedBox.shrink()));
    await tester.pumpWidget(host(const CaseImage(ref: 'priv2')));
    await tester.pumpAndSettle();

    expect(asked, ['priv2', 'priv2'],
        reason: 'the next account must ask the server and be refused');
  });

  testWidgets('sign-out drops the bytes, so the next account asks again',
      (tester) async {
    // AccountCaches empties two disk stores on its way past. Neither is this
    // test's subject, and neither exists on a test host.
    final avatarDisk = AvatarCache.instance.emptyDisk;
    AvatarCache.instance.emptyDisk = () async {};
    PeopleCache.override = _NoDisk();
    addTearDown(() {
      AvatarCache.instance.emptyDisk = avatarDisk;
      PeopleCache.override = null;
    });

    final asked = <String>[];
    CaseFileCache.instance.client = MockClient((req) async {
      asked.add(req.url.pathSegments.last);
      return http.Response.bytes(png, 200);
    });

    await tester.pumpWidget(host(const CaseImage(ref: 'priv1')));
    await tester.pumpAndSettle();
    expect(asked, ['priv1']);

    // Sign-out, as main.dart's _logOut runs it.
    AccountCaches.clearBeforeWipe();

    await tester.pumpWidget(host(const SizedBox.shrink()));
    await tester.pumpWidget(host(const CaseImage(ref: 'priv1')));
    await tester.pumpAndSettle();

    expect(asked, ['priv1', 'priv1'],
        reason: "the previous account's evidence must be asked for again, "
            'so the server can refuse it, not painted out of this process');
  });

  test('a fetch finishing after a sign-out leaves the next one joinable',
      () async {
    // clear() empties the in-flight map wholesale, so the fetch that was
    // already out no longer owns its entry. Retiring it by key on the way
    // through would cut loose the fetch started since -- and the next mount
    // of that ref would ask for a file already on its way.
    final gates = <Completer<http.Response>>[];
    var asked = 0;
    CaseFileCache.instance.client = MockClient((_) async {
      asked++;
      final gate = Completer<http.Response>();
      gates.add(gate);
      return gate.future;
    });

    // A turn of the loop after each: MockClient answers on a microtask, so
    // the handler has not run the moment `bytes` hands back its future.
    final first = CaseFileCache.instance.bytes('r');
    await Future<void>.delayed(Duration.zero);
    CaseFileCache.instance.clear();          // the account goes
    final second = CaseFileCache.instance.bytes('r');   // the next one asks
    await Future<void>.delayed(Duration.zero);
    expect(asked, 2);

    // The signed-out account's answer lands last.
    gates[0].complete(http.Response.bytes(const [1, 2, 3], 200));
    await first;

    // A third mount joins the request still out rather than starting one.
    final third = CaseFileCache.instance.bytes('r');
    await Future<void>.delayed(Duration.zero);
    expect(asked, 2, reason: 'the second fetch is still the one in flight');

    gates[1].complete(http.Response.bytes(const [4, 5, 6], 200));
    expect(await second, await third);
  });
}
