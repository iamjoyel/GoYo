import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/api_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// The whole places list was downloaded and stored under several keys: with
/// `?email=` (Home, Explore's later fetches), without it (Saved, Explore's
/// first fetch, which ran before the email was read), and not cached at all
/// (the itinerary wizard and map). Each key is its own copy on disk, its own
/// ETag and its own download. Saved's itinerary history did the same with
/// `@` against Home's `%40`. One helper builds the places URL, and these
/// tests keep every reader on it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('ApiConfig.placesUri', () {
    final list = '${ApiConfig.baseUrl}/api/app/places';

    test('a guest gets the shared list, with no query', () {
      for (final email in [null, '', '  ']) {
        final uri = ApiConfig.placesUri(email);
        expect(uri.toString(), list, reason: '"$email"');
        expect(uri.hasQuery, isFalse, reason: '"$email"');
      }
    });

    test('a signed-in caller sends the email, encoded', () {
      final uri = ApiConfig.placesUri('a@b.com');
      expect(uri.toString(), '$list?email=a%40b.com');
      expect(uri.queryParameters['email'], 'a@b.com');
    });

    test('the email is trimmed, so stray spaces are not a second entry', () {
      expect(
        ApiConfig.placesUri(' A@b.com '),
        Uri.parse('$list?email=A%40b.com'),
      );
    });

    test('the key is the one the earlier builds stored under', () {
      // Explore and Home wrote `Uri.parse('...places?email=<encoded>')`;
      // the same string keeps every phone's copy on disk readable.
      const email = 'ada.l+trips@example.com';
      expect(
        ApiConfig.placesUri(email).toString(),
        Uri.parse('$list?email=${Uri.encodeComponent(email)}').toString(),
      );
    });
  });

  group('source guards', () {
    String source(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    /// From [marker] to the end of that method (its closing brace at
    /// class-member depth).
    String method(String s, String marker) {
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    /// Every call that opens with [opener], to its balancing paren, with
    /// where it starts.
    List<({int at, String text})> calls(String s, String opener) {
      final out = <({int at, String text})>[];
      for (
        var at = s.indexOf(opener);
        at >= 0;
        at = s.indexOf(opener, at + 1)
      ) {
        var depth = 0;
        for (var i = at + opener.length - 1; i < s.length; i++) {
          if (s[i] == '(') depth++;
          if (s[i] == ')' && --depth == 0) {
            out.add((at: at, text: s.substring(at, i + 1)));
            break;
          }
        }
      }
      return out;
    }

    /// The list endpoint inside a string literal: `/api/app/places` closed
    /// by a quote, a query or an interpolation, not `/search` or `/<id>/...`.
    final listLiteral = RegExp(r'''/api/app/places(?=['"?$])''');

    test('no file spells the places-list URL by hand', () {
      final offenders = <String>[];
      final files = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));
      for (final f in files) {
        final path = f.path.replaceAll('\\', '/');
        if (path == 'lib/api_config.dart') continue; // the helper itself
        final s = source(f.path);
        // Submitting a spot POSTs to the same path; that is not a read.
        final posts = calls(s, 'http.post(');
        for (final m in listLiteral.allMatches(s)) {
          final inPost = posts.any(
            (p) => m.start > p.at && m.start < p.at + p.text.length,
          );
          if (inPost) continue;
          final line = '\n'.allMatches(s.substring(0, m.start)).length + 1;
          offenders.add('$path:$line');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'build it with ApiConfig.placesUri(email); a hand-built '
            'URL is how the list ended up under three keys',
      );
    });

    /// Each places-list read, by the method that makes it.
    const readers = {
      'lib/explore_page.dart': 'Future<void> _fetchPlaces(',
      'lib/home_page.dart': 'Future<void> _loadTripImage(',
      'lib/saved_page.dart': 'Future<void> _loadSaved(',
      'lib/itinerary_wizard.dart': 'Future<void> _fetchAllPlaces(',
      'lib/itinerary_map_page.dart': 'Future<void> _loadPlaceData(',
    };

    for (final MapEntry(key: path, value: marker) in readers.entries) {
      test('$path reads the list through ApiCache and placesUri', () {
        final body = method(source(path), marker);
        final gets = calls(
          body,
          'ApiCache.instance.get(',
        ).where((c) => c.text.contains('ApiConfig.placesUri(')).toList();
        expect(
          gets,
          hasLength(1),
          reason: 'one cached read of the list, keyed by placesUri',
        );
        expect(gets.single.text, contains('ttl: const Duration(minutes: 2)'));
        expect(
          gets.single.text,
          contains('persist: true'),
          reason:
              'a memory-only read leaves nothing for the next launch '
              'or for offline',
        );
        for (final c in calls(body, 'http.get(')) {
          expect(
            c.text,
            isNot(contains('/api/app/places')),
            reason:
                'a raw GET of the list skips the cache: a full '
                'download on every open',
          );
          expect(c.text, isNot(contains('placesUri')));
        }
      });
    }

    test('readers that had the guest list still leave pending spots out', () {
      // Saved and the wizard sent no email, so a traveller's own pending
      // spots never reached the saved list, the wizard's suggestions or the
      // trips built from them. Sharing the signed-in entry must not change
      // what they show.
      for (final (path, marker) in [
        // Saved works its list out from the store's IDs here.
        ('lib/saved_page.dart', 'void _showSaved('),
        ('lib/itinerary_wizard.dart', 'Future<void> _fetchAllPlaces('),
      ]) {
        expect(
          method(source(path), marker),
          contains('!p.isPending'),
          reason: path,
        );
      }
    });

    test("Saved's itinerary history shares Home's entry", () {
      /// The URL argument of the cached itineraries GET in [path],
      /// whitespace removed and the encoded variable's name blanked.
      String url(String path) {
        final gets = calls(
          source(path),
          'ApiCache.instance.get(',
        ).where((c) => c.text.contains('/itineraries')).toList();
        expect(gets, hasLength(1), reason: path);
        final arg = calls(gets.single.text, 'Uri.parse(').first.text;
        expect(
          arg,
          contains('Uri.encodeComponent('),
          reason: "'@' and '%40' are two cache entries for one list",
        );
        return arg
            .replaceAll(RegExp(r'\s'), '')
            .replaceAll(RegExp(r'Uri\.encodeComponent\([^)]*\)'), 'E');
      }

      expect(url('lib/saved_page.dart'), url('lib/home_page.dart'));
    });
  });

  group("Explore's first fetch", () {
    final cache = ApiCache.instance;
    late List<Uri> requests;

    setUp(() {
      requests = [];
      cache.resetForTest();
      cache.fetcher = (uri, {headers}) async {
        requests.add(uri);
        return http.Response('[]', 200);
      };
    });

    tearDown(() => cache.resetForTest());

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
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Iterable<Uri> placesRequests() =>
        requests.where((u) => u.path == '/api/app/places');

    testWidgets('a signed-in traveller is asked for under their own key', (
      tester,
    ) async {
      const email = 'ada@example.com';
      SharedPreferences.setMockInitialValues({'user_email': email});

      await pumpExplore(tester);

      expect(placesRequests(), isNotEmpty);
      expect(
        placesRequests().first,
        ApiConfig.placesUri(email),
        reason:
            'the first fetch ran before the email was read, so the '
            'map came from a second, guest-keyed copy without the '
            "traveller's pending spots",
      );
      expect(placesRequests().toSet(), {ApiConfig.placesUri(email)});
      expect(tester.takeException(), isNull);
    });

    testWidgets('a guest is asked for the shared list', (tester) async {
      SharedPreferences.setMockInitialValues({});

      await pumpExplore(tester);

      expect(placesRequests().toSet(), {ApiConfig.placesUri(null)});
      expect(tester.takeException(), isNull);
    });

    testWidgets('the saved list shows while the server is still answering', (
      tester,
    ) async {
      // An expired copy used to wait for the network.
      final at = DateTime.now().subtract(const Duration(hours: 3));
      SharedPreferences.setMockInitialValues({
        'api_cache:${ApiConfig.placesUri(null)}':
            '${at.millisecondsSinceEpoch}|[{"id":1,"latitude":9.9,'
                '"longitude":76.2,"place_name":"Saved Fort","rating":4.0}]',
      });
      final reply = Completer<http.Response>();
      cache.fetcher = (uri, {headers}) {
        requests.add(uri);
        return uri.path == '/api/app/places'
            ? reply.future
            : Future.value(http.Response('[]', 200));
      };

      await pumpExplore(tester);
      expect(placesRequests(), hasLength(1), reason: 'still asked for');
      expect(find.text('Saved Fort'), findsWidgets);

      // The server's answer then replaces it: a removed spot goes.
      reply.complete(http.Response(
        '[{"id":2,"latitude":9.9,"longitude":76.2,'
        '"place_name":"New Beach","rating":4.0}]',
        200,
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Saved Fort'), findsNothing);
      expect(find.text('New Beach'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
