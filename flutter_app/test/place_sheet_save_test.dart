import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/guest_store.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The place sheet opened from the Saved page and the itinerary map
/// (PlaceSheetDeps.standalone) sent its own POST or DELETE: it dropped a
/// guest's save outright, ignored a refusal so the bookmark kept a state
/// the server never took, and never told the store, so Explore never heard.
/// And the open sheet redrew on nothing but its own taps, for every host: a
/// refused save left its bookmark filled while the card behind it, and the
/// store, said unsaved. A second tap then sent an unsave the store treated
/// as a no-op, and the save the traveller meant to make was silently lost.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  final store = SavedSpotsStore.instance;
  const email = 'ada@example.com';
  const spot = 7;
  const refusedSave = "Couldn't save that spot. Try again.";
  const refusedUnsave = "Couldn't remove that spot. Try again.";

  /// What the server answers a save or an unsave with, after [delay];
  /// every save or unsave it was sent.
  late int changeStatus;
  late Duration delay;
  late List<String> changes;

  setUp(() {
    SharedPreferences.setMockInitialValues({'user_email': email});
    store.resetForTest();
    changeStatus = 200;
    delay = Duration.zero;
    changes = [];
    store.client = MockClient((req) async {
      if (req.method == 'GET') return http.Response('[]', 200);
      changes.add('${req.method} ${req.url.path}');
      await Future<void>.delayed(delay);
      return http.Response('{}', changeStatus);
    });
  });

  tearDown(store.resetForTest);

  Widget app(Widget home) => MaterialApp(
    theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
    home: home,
  );

  /// A host page like Saved or the route map: a Scaffold to snack on.
  Future<BuildContext> pumpHost(WidgetTester tester) async {
    late BuildContext host;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: Builder(
            builder: (context) {
              host = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return host;
  }

  PlaceSheetDeps standalone(
    BuildContext context,
    Set<int> saved, {
    String userEmail = email,
  }) => PlaceSheetDeps.standalone(
    context: context,
    userEmail: userEmail,
    savedPlaceIds: saved,
    userRatings: {},
  );

  group('source guard', () {
    test('the sheet sends no saved-places request of its own', () {
      final source = File(
        'lib/widgets/place_sheet.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final lines = source.split('\n');
      expect(
        [
          for (var i = 0; i < lines.length; i++)
            if (lines[i].contains('saved-places')) '${i + 1}: ${lines[i]}',
        ],
        isEmpty,
        reason:
            'the store saves and unsaves for every page, and takes a '
            'refusal back; a request of its own is one nobody undoes',
      );
    });
  });

  group('PlaceSheetDeps.standalone toggleSave', () {
    /// Run on the real clock, then a frame for any snack. Under
    /// testWidgets' fake one, an await on the store's guest queue (a
    /// future made in setUp, outside the fake zone) never resumes.
    Future<void> toggle(
      WidgetTester tester,
      PlaceSheetDeps deps,
      int placeId, {
      required bool unsave,
    }) async {
      await tester.runAsync(() => deps.toggleSave(placeId, unsave));
      await tester.pump();
    }

    testWidgets("a guest's save is kept on the device, not dropped", (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final host = await pumpHost(tester);
      final saved = <int>{};

      await toggle(
        tester,
        standalone(host, saved, userEmail: ''),
        5,
        unsave: false,
      );

      expect(await tester.runAsync(GuestStore.savedPlaceIds), contains(5));
      expect(saved, contains(5));
      expect(store.ids, contains(5));
      expect(changes, isEmpty, reason: 'a guest has no account to ask');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a save the server refuses is taken back and said so', (
      tester,
    ) async {
      final host = await pumpHost(tester);
      // As the sheet does: filled at the tap, before the server answers.
      final saved = <int>{spot};
      changeStatus = 500;

      await toggle(tester, standalone(host, saved), spot, unsave: false);

      expect(changes, [
        'POST /api/app/users/ada%40example.com/saved-places/$spot',
      ]);
      expect(store.ids, isEmpty);
      expect(
        saved,
        isNot(contains(spot)),
        reason: 'the server never took it; a filled bookmark says it did',
      );
      expect(find.text(refusedSave), findsOneWidget);
    });

    testWidgets('an unsave the server refuses comes back and says so', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        'saved_spots_v1': jsonEncode({
          'email': email,
          'ids': [spot],
          'at': 0,
        }),
      });
      final host = await pumpHost(tester);
      // Emptied at the tap, as the sheet does.
      final saved = <int>{};
      changeStatus = 500;

      await toggle(tester, standalone(host, saved), spot, unsave: true);

      expect(changes.single, startsWith('DELETE '));
      expect(store.ids, {spot});
      expect(saved, {spot}, reason: 'it is still saved');
      expect(find.text(refusedUnsave), findsOneWidget);
    });

    testWidgets('an accepted save stays, in the store too', (tester) async {
      final host = await pumpHost(tester);
      final saved = <int>{spot};

      await toggle(tester, standalone(host, saved), spot, unsave: false);

      expect(saved, contains(spot));
      expect(
        store.ids,
        contains(spot),
        reason: 'Explore mirrors the store: a save it never hears of is '
            'missing from the map',
      );
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('the open sheet redraws on a refusal', () {
    final sheet = find.byType(BottomSheet);
    Finder inSheet(Finder f) => find.descendant(of: sheet, matching: f);
    final filled = inSheet(find.byIcon(Icons.bookmark_rounded));
    final outline = inSheet(find.byIcon(Icons.bookmark_outline_rounded));

    /// Taps the sheet's bookmark against a 500 that answers 300 ms later,
    /// and checks the bookmark on both sides of the reply.
    Future<void> saveRefusedLate(WidgetTester tester) async {
      expect(outline, findsOneWidget);
      changeStatus = 500;
      delay = const Duration(milliseconds: 300);

      await tester.tap(inSheet(find.byTooltip('Save spot')));
      await tester.pump(const Duration(milliseconds: 100));

      expect(filled, findsOneWidget, reason: 'it fills at the tap');
      expect(changes, hasLength(1));

      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      expect(store.ids, isEmpty);
      expect(
        outline,
        findsOneWidget,
        reason:
            'the server refused it: a filled bookmark invites a second tap, '
            'an unsave the store ignores, and the save is lost',
      );
      expect(filled, findsNothing);
      expect(inSheet(find.byTooltip('Save spot')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    testWidgets('opened from Saved or the route map', (tester) async {
      final host = await pumpHost(tester);
      final place = PlaceModel(
        id: spot,
        latitude: 51.5055,
        longitude: -0.0754,
        placeName: 'Tower Bridge',
      );

      showPlaceSheet(host, place, standalone(host, <int>{}));
      await tester.pumpAndSettle();

      await saveRefusedLate(tester);
    });

    testWidgets('opened from Explore', (tester) async {
      final cache = ApiCache.instance;
      cache.resetForTest();
      addTearDown(cache.resetForTest);
      cache.fetcher = (uri, {headers}) async => http.Response(
        uri.path == '/api/app/places'
            ? jsonEncode([
                {
                  'id': spot,
                  'latitude': 51.5055,
                  'longitude': -0.0754,
                  'place_name': 'Tower Bridge',
                },
              ])
            : '[]',
        200,
      );
      await tester.pumpWidget(
        // Not active: the 5-minute poll is ForegroundPoller's own business.
        app(const Scaffold(body: ExplorePage(active: false))),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      await tester.tap(find.text('Tower Bridge'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(sheet, findsOneWidget);

      await saveRefusedLate(tester);

      // The card behind the sheet agrees with it, and with the store.
      expect(find.byTooltip('Save spot'), findsNWidgets(2));
      expect(find.byTooltip('Remove from saved'), findsNothing);
    });
  });
}
