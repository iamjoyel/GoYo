import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/services/share_links.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Share on the spot sheet: only a completed spot offers it, a tap fetches
/// the spot's GoYo link once and opens the share sheet with it, and each way
/// the link can be refused says why instead of sharing something else.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const url = 'https://goyonders.com/p/Ab3_-Ab3_-Ab3_-x';

  final spot = PlaceModel(
    id: 7,
    latitude: 55.9486,
    longitude: -3.1999,
    placeName: 'Edinburgh Castle',
    description: 'A fortress on Castle Rock.',
  );

  PlaceSheetDeps deps({
    required bool completed,
    required Future<ShareLinkResult> Function(int) link,
    List<int>? linkCalls,
    List<String>? shared,
    List<Rect?>? origins,
    List<String>? snacks,
  }) =>
      PlaceSheetDeps(
        discoverMaps: (_, _) async => [],
        userEmail: 'ada@example.com',
        savedPlaceIds: <int>{},
        completedPlaceIds: completed ? <int>{7} : <int>{},
        userRatings: <int, double>{},
        userLevel: () => 1,
        fetchPhotos: (_) async => [],
        uploadPhoto: (_) async => false,
        ratePlace: (_, _) async => null,
        claimVisit: (_) async => null,
        toggleSave: (_, _) async {},
        showSnack: (m) => snacks?.add(m),
        fetchHours: (_) async => null,
        fetchTrailheads: (_) async => null,
        shareLink: (id) {
          linkCalls?.add(id);
          return link(id);
        },
        shareText: (text, origin) async {
          shared?.add(text);
          origins?.add(origin);
        },
      );

  Future<void> open(WidgetTester tester, PlaceSheetDeps d) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    showPlaceSheet(host, spot, d);
    await tester.pumpAndSettle();
  }

  Future<void> tapShare(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Share'));
    await tester.tap(find.text('Share'));
  }

  testWidgets('a spot not yet completed offers no Share', (tester) async {
    final calls = <int>[];
    await open(
        tester,
        deps(
            completed: false,
            link: (_) async => const ShareLinkOk(url),
            linkCalls: calls));
    expect(find.text('Share'), findsNothing);
    expect(calls, isEmpty);
  });

  testWidgets('Share opens the share sheet with the spot and its GoYo link',
      (tester) async {
    final calls = <int>[];
    final shared = <String>[];
    final origins = <Rect?>[];
    await open(
        tester,
        deps(
            completed: true,
            link: (_) async => const ShareLinkOk(url),
            linkCalls: calls,
            shared: shared,
            origins: origins));
    await tapShare(tester);
    await tester.pumpAndSettle();
    expect(calls, [7]);
    expect(shared, ['I visited Edinburgh Castle on GoYo 🏆 $url']);
    // The iPad popover unfolds from the button itself.
    expect(origins.single, isNotNull);
    expect(origins.single!.isEmpty, isFalse);
  });

  testWidgets('a second tap while the link loads asks once', (tester) async {
    final calls = <int>[];
    final shared = <String>[];
    final pending = Completer<ShareLinkResult>();
    await open(
        tester,
        deps(
            completed: true,
            link: (_) => pending.future,
            linkCalls: calls,
            shared: shared));
    await tester.ensureVisible(find.text('Share'));
    // The same spot twice: while busy the button may show a spinner instead.
    final at = tester.getCenter(find.text('Share'));
    await tester.tapAt(at);
    await tester.pump();
    await tester.tapAt(at);
    await tester.pump();
    expect(calls, [7]);
    pending.complete(const ShareLinkOk(url));
    await tester.pumpAndSettle();
    expect(shared, hasLength(1));
    expect(find.text('Share'), findsOneWidget);
  });

  testWidgets('a share sheet that fails to open says so', (tester) async {
    final snacks = <String>[];
    final d = PlaceSheetDeps(
      discoverMaps: (_, _) async => [],
      userEmail: 'ada@example.com',
      savedPlaceIds: <int>{},
      completedPlaceIds: <int>{7},
      userRatings: <int, double>{},
      userLevel: () => 1,
      fetchPhotos: (_) async => [],
      uploadPhoto: (_) async => false,
      ratePlace: (_, _) async => null,
      claimVisit: (_) async => null,
      toggleSave: (_, _) async {},
      showSnack: snacks.add,
      fetchHours: (_) async => null,
      fetchTrailheads: (_) async => null,
      shareLink: (_) async => const ShareLinkOk(url),
      shareText: (_, _) async => throw PlatformException(code: 'busy'),
    );
    await open(tester, d);
    await tapShare(tester);
    await tester.pumpAndSettle();
    expect(snacks, ["Couldn't open sharing. Try again."]);
    expect(find.text('Share'), findsOneWidget);
  });

  for (final (result, message) in [
    (
      const ShareLinkNotVisited(),
      "Your visit is still syncing. Try again once you're online."
    ),
    (const ShareLinkUnavailable(), "This spot can't be shared right now."),
    (const ShareLinkSignedOut(), 'Sign in again to share this spot.'),
    (
      const ShareLinkOffline(),
      "You're offline. Try sharing again once you're connected."
    ),
  ]) {
    testWidgets('${result.runtimeType} says so and shares nothing',
        (tester) async {
      final shared = <String>[];
      final snacks = <String>[];
      await open(
          tester,
          deps(
              completed: true,
              link: (_) async => result,
              shared: shared,
              snacks: snacks));
      await tapShare(tester);
      await tester.pumpAndSettle();
      expect(shared, isEmpty);
      expect(snacks, [message]);
      expect(find.text('Share'), findsOneWidget);
    });
  }
}
