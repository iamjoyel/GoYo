import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/services/map_chooser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:map_launcher/map_launcher.dart';

/// Navigate's maps chooser. Discovery and launch are fakes, so nothing here
/// reaches a platform channel: what is tested is the decision -- which apps
/// are offered, when the list is skipped, and what the caller is told.
void main() {
  late List<String> launched;
  late List<Uri> fallbackUrls;
  late List<String> chosen;
  late List<List<MapApp>> asked;
  late List<LocationCoords> destinations;

  setUp(() {
    launched = [];
    fallbackUrls = [];
    chosen = [];
    asked = [];
    destinations = [];
  });

  SupportedMap app(MapApp map, {bool installed = true, Object? throws}) =>
      SupportedMap.launchable(
        map: map,
        isInstalled: installed,
        launcher: () async {
          if (throws != null) throw throws;
          launched.add(map.id);
        },
      );

  MapDiscovery discovering(List<SupportedMap> found) => (destination, apps) async {
        destinations.add(destination);
        asked.add(apps);
        return found;
      };

  /// Pumps a page whose button runs the chooser, taps it, and hands back the
  /// result once there is one.
  Future<Future<MapHandoff>> press(
    WidgetTester tester,
    MapDiscovery discover, {
    TargetPlatform platform = TargetPlatform.android,
    bool fallbackOpens = true,
  }) async {
    late Future<MapHandoff> result;
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => TextButton(
              key: key,
              onPressed: () => result = chooseAndNavigate(
                context,
                55.95,
                -3.17,
                title: 'Holyrood Park',
                anchorKey: key,
                onChosen: chosen.add,
                discover: discover,
                fallback: (url) async {
                  fallbackUrls.add(url);
                  return fallbackOpens;
                },
                platform: platform,
              ),
              child: const Text('Navigate'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Navigate'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('no maps app installed: Google directions in the browser', (tester) async {
    final result = await press(tester, discovering([]));
    expect(find.text('Choose Application'), findsNothing);
    expect(fallbackUrls, [
      Uri.parse('https://www.google.com/maps/dir/?api=1&destination=55.95,-3.17'),
    ]);
    // "Maps", not "Google Maps": with no maps app this link opens a browser.
    expect(chosen, ['Maps']);
    expect(await result, isA<MapOpened>().having((r) => r.appName, 'app', 'Maps'));
  });

  testWidgets('the browser fallback failing is a failure, not silence', (tester) async {
    final result = await press(tester, discovering([]), fallbackOpens: false);
    expect(await result, isA<MapFailed>());
  });

  testWidgets('discovery that throws still leaves the button working', (tester) async {
    final result = await press(tester, (_, _) async => throw Exception('no plugin'));
    expect(fallbackUrls, hasLength(1));
    expect(await result, isA<MapOpened>());
  });

  testWidgets('a lookup that never answers falls back instead of hanging', (tester) async {
    final result = await press(tester, (_, _) => Completer<List<SupportedMap>>().future);
    expect(fallbackUrls, isEmpty);
    await tester.pump(mapDiscoveryTimeout + const Duration(milliseconds: 100));
    expect(fallbackUrls, hasLength(1));
    expect(await result, isA<MapOpened>());
  });

  testWidgets('a launch that never returns fails, and Navigate works again after', (tester) async {
    final hung = SupportedMap.launchable(
      map: MapApp.waze,
      isInstalled: true,
      launcher: () => Completer<void>().future,
    );
    final first = await press(tester, discovering([hung]));
    await tester.pump(mapLaunchTimeout + const Duration(milliseconds: 100));
    expect(await first, isA<MapFailed>());

    // The guard was released: a second press is not swallowed.
    final second = await press(tester, discovering([app(MapApp.google)]));
    expect(await second, isA<MapOpened>());
    expect(launched, ['google']);
  });

  test('every app Android is asked about is declared for package visibility', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    for (final app in mapAppsFor(TargetPlatform.android)) {
      expect(manifest, contains('android:name="${app.playStoreId}"'),
          reason: '${app.name} would always read as not installed');
    }
  });

  test('every app iOS is asked about has its URL scheme declared', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    for (final app in mapAppsFor(TargetPlatform.iOS)) {
      final scheme = app.iosScheme;
      if (scheme == null || app == MapApp.apple) continue; // Apple Maps needs none
      expect(plist, contains('<string>${scheme.replaceAll('://', '')}</string>'),
          reason: '${app.name} would always read as not installed');
    }
  });

  testWidgets('one app installed opens it with no list', (tester) async {
    final result = await press(tester, discovering([app(MapApp.waze)]));
    expect(find.text('Choose Application'), findsNothing);
    expect(launched, ['waze']);
    expect(chosen, ['Waze']);
    expect(fallbackUrls, isEmpty);
    expect(await result, isA<MapOpened>().having((r) => r.appName, 'app', 'Waze'));
  });

  testWidgets('the exact point and the place name go to discovery', (tester) async {
    await press(tester, discovering([app(MapApp.waze)]));
    expect(destinations.single.lat, 55.95);
    expect(destinations.single.lng, -3.17);
    expect(destinations.single.title, 'Holyrood Park');
  });

  testWidgets('two apps: a list with both names, and a tap opens that one', (tester) async {
    final result = await press(
        tester, discovering([app(MapApp.google), app(MapApp.waze)]));
    expect(find.text('Choose Application'), findsOneWidget);
    expect(find.text('Google Maps'), findsOneWidget);
    expect(find.text('Waze'), findsOneWidget);
    // Platform order: Google first, as discovery returned it.
    expect(tester.getCenter(find.text('Google Maps')).dy,
        lessThan(tester.getCenter(find.text('Waze')).dy));
    // Each row carries the app's own icon, not a glyph.
    expect(find.byType(Image), findsNWidgets(2));
    expect(launched, isEmpty, reason: 'nothing opens before a choice');

    await tester.tap(find.text('Waze'));
    await tester.pumpAndSettle();
    expect(launched, ['waze']);
    expect(chosen, ['Waze']);
    expect(await result, isA<MapOpened>().having((r) => r.appName, 'app', 'Waze'));
  });

  testWidgets('the backdrop cancels: nothing opens and nothing is said', (tester) async {
    final result = await press(
        tester, discovering([app(MapApp.google), app(MapApp.waze)]));
    expect(find.text('Choose Application'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Choose Application'), findsNothing);
    expect(launched, isEmpty);
    expect(chosen, isEmpty);
    expect(fallbackUrls, isEmpty);
    expect(await result, isA<MapCancelled>());
  });

  testWidgets('on iOS only Apple Maps and Google Maps are asked about', (tester) async {
    await press(tester, discovering([app(MapApp.apple)]),
        platform: TargetPlatform.iOS);
    expect(asked.single, [MapApp.apple, MapApp.google]);
  });

  testWidgets('on Android the curated list is asked about, Google first', (tester) async {
    await press(tester, discovering([app(MapApp.google)]));
    expect(asked.single.first, MapApp.google);
    expect(asked.single, containsAll(<MapApp>[MapApp.waze, MapApp.osmand, MapApp.mappls]));
    expect(asked.single, isNot(contains(MapApp.apple)));
  });

  testWidgets('a not-installed app with a web link is not offered', (tester) async {
    // Google has a universal link, so discovery returns it even when it is
    // not installed. It would open a browser, which is not an app.
    final result = await press(tester,
        discovering([app(MapApp.google, installed: false), app(MapApp.waze)]));
    expect(find.text('Choose Application'), findsNothing);
    expect(launched, ['waze']);
    expect(await result, isA<MapOpened>());
  });

  testWidgets('a second press while the first is still deciding does nothing', (tester) async {
    // On the spot sheet the first choice closes the sheet; a second one
    // would close the page under it as well.
    final results = <Future<MapHandoff>>[];
    var lookup = Completer<void>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => results.add(chooseAndNavigate(context, 55.95, -3.17,
                onChosen: chosen.add,
                // The lookup is still out when the second press lands.
                discover: (_, _) async {
                  await lookup.future;
                  return [app(MapApp.waze)];
                },
                platform: TargetPlatform.android)),
            child: const Text('Navigate'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Navigate'));
    await tester.tap(find.text('Navigate'));
    lookup.complete();
    await tester.pumpAndSettle();
    expect(launched, ['waze']);
    expect(chosen, ['Waze']);
    expect(await results[1], isA<MapCancelled>());
    expect(await results[0], isA<MapOpened>());

    // Once it is over, Navigate works again.
    lookup = Completer<void>()..complete();
    await tester.tap(find.text('Navigate'));
    await tester.pumpAndSettle();
    expect(launched, ['waze', 'waze']);
  });

  testWidgets('a launch that throws is a failure', (tester) async {
    final result = await press(
        tester,
        discovering([
          app(MapApp.waze,
              throws: const MapLaunchException('rejected',
                  reason: MapLaunchFailure.exhausted)),
        ]));
    expect(chosen, ['Waze']);
    expect(await result, isA<MapFailed>());
  });
}
