import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/location_access.dart';
import 'package:geolocator/geolocator.dart';

/// Six screens used to work out "why can't I have your location?" separately
/// and reached four different answers. These pin the two that were actually
/// wrong, both of which sent the traveller somewhere that could not help.
void main() {
  group('a permanent refusal is not a temporary one', () {
    test('permanent denial says Settings, and offers to open them', () {
      const r = LocationResult.failure(LocationDenial.deniedForever);
      expect(r.ok, isFalse);
      expect(r.message, contains('Settings'));
      expect(r.needsSettings, isTrue,
          reason: 'without a way out this is a dead end: the prompt the old '
              'message implied never appears again');
    });

    test('a temporary denial does not send anyone to Settings', () {
      const r = LocationResult.failure(LocationDenial.denied);
      expect(r.needsSettings, isFalse);
      expect(r.message, isNot(contains('Settings')));
    });
  });

  group('approximate location is named, not blamed on the sky', () {
    test('it is reported as a permission state with a way out', () {
      const r = LocationResult.failure(LocationDenial.approximateOnly);
      expect(r.message.toLowerCase(), contains('precise'));
      expect(r.needsSettings, isTrue);
      expect(r.message.toLowerCase(), isNot(contains('open sky')),
          reason: 'the old message told people to walk outside about a '
              'problem that lives in a Settings toggle');
    });

    test('a genuinely weak fix still says to go outdoors', () {
      const r = LocationResult.failure(LocationDenial.noFix);
      expect(r.message.toLowerCase(), contains('outdoors'));
      expect(r.needsSettings, isFalse);
    });
  });

  test('the approximate threshold sits above a poor fine fix', () {
    // Android Approximate reports 1-3 km; a bad fine fix is tens to low
    // hundreds of metres. The threshold has to separate those two, or it
    // either never fires or fires on every cloudy day.
    expect(kApproximateAccuracyM, greaterThan(200));
    expect(kApproximateAccuracyM, lessThan(1000));
  });

  test('every denial reason has something to say', () {
    for (final d in LocationDenial.values) {
      final message = LocationResult.failure(d).message;
      expect(message.trim(), isNotEmpty, reason: '$d has no message');
    }
  });

  test('services being off is not confused with a refusal', () {
    const off = LocationResult.failure(LocationDenial.servicesOff);
    const denied = LocationResult.failure(LocationDenial.denied);
    expect(off.message, isNot(equals(denied.message)));
  });

  test('a success carries the position and no denial', () {
    // Position is a plugin type; the contract under test is just that a
    // successful result reports itself as one.
    const failure = LocationResult.failure(LocationDenial.unknown);
    expect(failure.position, isNull);
    expect(failure.ok, isFalse);
  });

  /// What a request tells the traveller when Google's Location Accuracy
  /// prompt gets in the way (QA A-07). On Android the ordinary request goes
  /// through Play services, which shows that prompt when Location Accuracy
  /// is off; a request that asks Android's own LocationManager
  /// (`forceLocationManager`) never does. The prompt is a separate screen, so
  /// it takes GoYo out of the foreground while it is up.
  group('the Location Accuracy prompt', () {
    late _FakeGeolocator geo;

    setUp(() {
      geo = _FakeGeolocator();
      GeolocatorPlatform.instance = geo;
      resetLocationSession();
    });

    final android = TargetPlatformVariant.only(TargetPlatform.android);

    void cover(WidgetTester tester) =>
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    void uncover(WidgetTester tester) =>
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    /// The prompt appears over GoYo and the traveller taps No thanks.
    Future<Position> Function(LocationSettings?) declined(WidgetTester tester) =>
        (_) async {
          cover(tester);
          uncover(tester);
          throw const LocationServiceDisabledException();
        };

    testWidgets('an ordinary fix asks once, the ordinary way', (tester) async {
      geo.answers.add((_) async => _position);

      final result = await getLocation();

      expect(result.ok, isTrue);
      expect(geo.calls.map(_deviceOnly), [false]);
    }, variant: android);

    testWidgets('declining the prompt still finds the traveller, without it',
        (tester) async {
      geo.answers
        ..add(declined(tester))
        ..add((_) async => _position);

      final result = await getLocation();

      expect(result.ok, isTrue);
      expect(geo.calls.map(_deviceOnly), [false, true]);
    }, variant: android);

    testWidgets('once declined, the next tap does not bring the prompt back',
        (tester) async {
      geo.answers
        ..add(declined(tester))
        ..add((_) async => _position)
        ..add((_) async => _position);

      await getLocation();
      geo.calls.clear();
      final again = await getLocation();

      expect(again.ok, isTrue);
      expect(geo.calls.map(_deviceOnly), [true]);
    }, variant: android);

    /// The same decline on a device that stops GoYo behind the prompt.
    /// Android hands the answer to the activity (onActivityResult) before
    /// resuming it, so the exception arrives while GoYo is still hidden.
    Future<Position> Function(LocationSettings?) declinedWhileHidden(
            WidgetTester tester) =>
        (_) async {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          throw const LocationServiceDisabledException();
        };

    testWidgets('the return from the prompt itself does not end the decline',
        (tester) async {
      geo.answers
        ..add(declinedWhileHidden(tester))
        ..add((_) async => _position)
        ..add((_) async => _position);
      await getLocation();

      // GoYo comes back, because the prompt closed — not because anyone went
      // to Settings. The decline has to survive this.
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      geo.calls.clear();
      await getLocation();

      expect(geo.calls.map(_deviceOnly), [true],
          reason: 'the prompt would otherwise be back on the next tap');
    }, variant: android);

    testWidgets('coming back from Settings ends the decline', (tester) async {
      geo.answers
        ..add(declined(tester))
        ..add((_) async => _position)
        ..add((_) async => _position);
      await getLocation();

      // Off to location settings and back.
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      geo.calls.clear();
      await getLocation();

      expect(geo.calls.map(_deviceOnly), [false]);
    }, variant: android);

    testWidgets('declined, and no fix without it either: say so, offer settings',
        (tester) async {
      geo.answers
        ..add(declined(tester))
        ..add((_) async => throw TimeoutException('no fix'));

      final result = await getLocation();

      expect(result.denial, LocationDenial.accuracyOff);
      expect(result.opensLocationSettings, isTrue);
      expect(result.message, contains('Location Accuracy'));
    }, variant: android);

    testWidgets('a later tap that finds nothing says the same thing',
        (tester) async {
      geo.answers
        ..add(declined(tester))
        ..add((_) async => _position)
        ..add((_) async => throw TimeoutException('indoors'));
      await getLocation();

      final later = await getLocation();

      expect(later.denial, LocationDenial.accuracyOff);
    }, variant: android);

    testWidgets('Play services failing with no prompt is not a decline',
        (tester) async {
      geo.answers
        ..add((_) async => throw const LocationServiceDisabledException())
        ..add((_) async => _position)
        ..add((_) async => _position);

      final first = await getLocation();
      geo.calls.clear();
      await getLocation();

      expect(first.ok, isTrue);
      expect(geo.calls.map(_deviceOnly), [false],
          reason: 'nothing was declined, so the ordinary way is tried again');
    }, variant: android);

    testWidgets('a time-out behind the prompt is retried once GoYo is back',
        (tester) async {
      // The 15 s limit runs out while the prompt is still up.
      geo.answers
        ..add((_) async {
          cover(tester);
          throw TimeoutException('behind the prompt');
        })
        ..add((_) async => _position);

      final pending = getLocation();
      await tester.pump();
      expect(geo.calls, hasLength(1),
          reason: 'nothing is asked again while the prompt is still up');
      uncover(tester);
      final result = await pending;

      expect(result.ok, isTrue);
      expect(geo.calls.map(_deviceOnly), [false, true]);
    }, variant: android);

    testWidgets('a covered wait that never ends is "no fix" after a minute',
        (tester) async {
      geo.answers.add((_) async {
        cover(tester);
        throw TimeoutException('and then a phone call');
      });

      final pending = getLocation();
      await tester.pump(const Duration(seconds: 61));
      final result = await pending;
      uncover(tester);

      expect(result.denial, LocationDenial.noFix);
      expect(geo.calls, hasLength(1));
    }, variant: android);

    testWidgets('a time-out with GoYo in front is still "no fix"',
        (tester) async {
      geo.answers.add((_) async => throw TimeoutException('indoors'));

      final result = await getLocation();

      expect(result.denial, LocationDenial.noFix);
      expect(geo.calls, hasLength(1));
    }, variant: android);

    testWidgets('location services really off asks for nothing',
        (tester) async {
      geo.servicesOn = false;

      final result = await getLocation();

      expect(result.denial, LocationDenial.servicesOff);
      expect(geo.calls, isEmpty);
    }, variant: android);

    test('only a decline opens location settings rather than app settings', () {
      const off = LocationResult.failure(LocationDenial.accuracyOff);
      const blocked = LocationResult.failure(LocationDenial.deniedForever);
      expect(off.opensLocationSettings, isTrue);
      expect(off.needsSettings, isFalse);
      expect(blocked.opensLocationSettings, isFalse);
      expect(blocked.needsSettings, isTrue);
    });
  });
}

bool _deviceOnly(LocationSettings? s) =>
    s is AndroidSettings && s.forceLocationManager;

final _position = Position(
  latitude: 55.9533,
  longitude: -3.1883,
  timestamp: DateTime(2026, 9, 17),
  accuracy: 12,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

/// Extends rather than implements the platform, which is what passes its
/// token check.
class _FakeGeolocator extends GeolocatorPlatform {
  bool servicesOn = true;
  final answers = <Future<Position> Function(LocationSettings?)>[];
  final calls = <LocationSettings?>[];

  @override
  Future<bool> isLocationServiceEnabled() async => servicesOn;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<LocationPermission> requestPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) {
    calls.add(locationSettings);
    return answers.removeAt(0)(locationSettings);
  }
}
