import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Explore kept its own copy of the saved spot IDs and fetched them itself:
/// on open, on resume, on every SavedSpotsSync bump, and twice more per
/// bookmark tap. Its tap sent a POST or DELETE of its own and ignored a
/// non-200 or a throw, so a save the server refused left the bookmark filled
/// -- a state the server never took. Explore now mirrors SavedSpotsStore:
/// it reads the store's IDs, changes them through the store, and says so
/// when the server refuses.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('source guards', () {
    String source() => File(
      'lib/explore_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    /// From [marker] to the end of that method (its closing brace at
    /// class-member depth).
    String method(String marker) {
      final s = source();
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    /// Each line of the source holding [needle], numbered, so a failure
    /// names the line instead of printing the whole file.
    List<String> linesWith(String needle) {
      final lines = source().split('\n');
      return [
        for (var i = 0; i < lines.length; i++)
          if (lines[i].contains(needle)) '${i + 1}: ${lines[i].trim()}',
      ];
    }

    test('Explore asks the server for no saved spots of its own', () {
      expect(
        linesWith('saved-places'),
        isEmpty,
        reason:
            'the store loads and changes them, once for every page; '
            'Explore asked again on open, on resume, on every bump and '
            'twice per tap',
      );
    });

    test('Explore no longer listens to SavedSpotsSync', () {
      expect(
        linesWith('SavedSpotsSync.instance.addListener'),
        isEmpty,
        reason:
            "the store's notify is the signal now; each bump made Explore "
            'fetch the whole list again',
      );
    });

    test('a bookmark tap goes through the store', () {
      final body = method('Future<void> _toggleSavePlace(');
      expect(body, contains('SavedSpotsStore.instance.save('));
      expect(body, contains('SavedSpotsStore.instance.unsave('));
      expect(
        body,
        isNot(contains('http.')),
        reason: 'a request of its own is one whose refusal nobody undoes',
      );
    });

    test("a refused tap says so, in the Saved page's words", () {
      final body = method('Future<void> _toggleSavePlace(');
      expect(body, contains("Couldn't save that spot. Try again."));
      expect(body, contains("Couldn't remove that spot. Try again."));
    });

    test('Explore listens to the store, and stops when it goes', () {
      expect(
        method('  void initState() {'),
        contains('SavedSpotsStore.instance.addListener('),
      );
      expect(
        method('  void dispose() {'),
        contains('SavedSpotsStore.instance.removeListener('),
        reason: 'a store outliving the page would call a defunct State',
      );
    });
  });

  group('the bookmark on a place card', () {
    final cache = ApiCache.instance;
    final store = SavedSpotsStore.instance;
    const email = 'ada@example.com';
    const spot = 7;

    /// What the server holds, how it answers a save or an unsave, and every
    /// save or unsave it was sent.
    late List<int> server;
    late int changeStatus;
    late List<String> changes;

    setUp(() {
      SharedPreferences.setMockInitialValues({'user_email': email});
      cache.resetForTest();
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
      store.resetForTest();
      server = [];
      changeStatus = 200;
      changes = [];
      store.client = MockClient((req) async {
        if (req.method == 'GET') {
          return http.Response(jsonEncode(server), 200);
        }
        changes.add('${req.method} ${req.url.path}');
        return http.Response('{}', changeStatus);
      });
    });

    tearDown(() {
      cache.resetForTest();
      store.resetForTest();
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpExplore(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildGoYoTheme(
            dark: false,
            systemBars: SystemUiOverlayStyle.dark,
          ),
          // Not active: the 5-minute poll is ForegroundPoller's own business.
          home: const Scaffold(body: ExplorePage(active: false)),
        ),
      );
      await settle(tester);
    }

    final unsaved = find.byTooltip('Save spot');
    final saved = find.byTooltip('Remove from saved');
    final refusedSave = find.text("Couldn't save that spot. Try again.");
    final refusedUnsave = find.text("Couldn't remove that spot. Try again.");

    testWidgets('a save the server refuses empties it again and says so', (
      tester,
    ) async {
      await pumpExplore(tester);
      expect(unsaved, findsOneWidget);

      changeStatus = 500;
      await tester.tap(unsaved);
      await settle(tester);

      expect(
        saved,
        findsNothing,
        reason: 'the server never took it; a filled bookmark says it did',
      );
      expect(unsaved, findsOneWidget);
      expect(refusedSave, findsOneWidget);
      expect(changes, hasLength(1));
      expect(changes.single, startsWith('POST '));
      expect(changes.single, endsWith('/saved-places/$spot'));
      expect(store.ids, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an unsave the server refuses fills it again and says so', (
      tester,
    ) async {
      server = [spot];
      await pumpExplore(tester);
      expect(saved, findsOneWidget, reason: "the store's answer is shown");

      changeStatus = 500;
      await tester.tap(saved);
      await settle(tester);

      expect(saved, findsOneWidget, reason: 'it is still saved');
      expect(refusedUnsave, findsOneWidget);
      expect(changes.single, startsWith('DELETE '));
      expect(store.ids, {spot});
      expect(tester.takeException(), isNull);
    });

    testWidgets('an accepted save stays filled and says nothing', (
      tester,
    ) async {
      await pumpExplore(tester);

      await tester.tap(unsaved);
      await settle(tester);

      expect(saved, findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        store.ids,
        {spot},
        reason: 'every other page reads the store, so it must hold the save',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a save made on another page fills it', (tester) async {
      await pumpExplore(tester);
      expect(unsaved, findsOneWidget);

      // The place sheet on the route map, or the Saved page: the store's
      // notify is the only thing that tells Explore.
      final done = store.save(spot);
      await settle(tester);
      await done;
      await tester.pump();

      expect(saved, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a second open paints what the store already holds', (
      tester,
    ) async {
      // Loaded earlier by another page. Explore's own load then answers the
      // same IDs, which the store does not announce: without reading what
      // it holds at open, the bookmark stayed empty.
      server = [spot];
      await store.load();
      expect(store.status, SavedSpotsStatus.loaded);

      await pumpExplore(tester);

      expect(saved, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
