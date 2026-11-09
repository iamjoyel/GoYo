import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stop "visited" ticks used to live in one device-wide set keyed only
/// `dayIndex:placeId`, so two trips that both visit place 45 on day 1 shared
/// the tick -- visiting it in trip A struck it in trip B, and the last struck
/// stop of a day auto-ticks the day, so B's day could complete on its own.
/// They are kept per stored trip record now.
void main() {
  final g = ItineraryGlobalState.instance;

  ItineraryLeg spot(int? placeId, {String? name}) =>
      ItineraryLeg(type: 'spot', placeId: placeId, name: name ?? 'Spot $placeId');
  ItineraryLeg travel() => ItineraryLeg(type: 'travel');
  ItineraryDay day(int index, List<ItineraryLeg> legs) =>
      ItineraryDay(dayIndex: index, date: '2026-12-0${index + 1}', legs: legs);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    g.clear();
  });

  test('a stop visited in trip A is not visited in trip B', () async {
    final a0 = day(0, [spot(45), travel(), spot(46)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(a0, a0.legs.first);
    expect(g.isSpotDone(a0, a0.legs.first), isTrue);

    // Trip B also visits place 45 on its first day.
    final b0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 202);
    expect(g.isSpotDone(b0, b0.legs.first), isFalse,
        reason: 'trip B inherited trip A\'s tick for the same place');
    expect(g.completedSpots, isEmpty);
  });

  test('marking a stop in A cannot complete B\'s day', () async {
    final a0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 101);
    expect(g.markSpotDone(a0, a0.legs.first), isTrue,
        reason: 'A\'s only stop is done, so A\'s day is');

    final b0 = day(0, [spot(45), spot(46)]);
    await g.beginTrip(historyId: 202);
    expect(g.markSpotDone(b0, b0.legs.last), isFalse,
        reason: '45 was never visited in B, so B\'s day is not done');
  });

  test('ticks survive a restart, each trip with its own', () async {
    final a0 = day(0, [spot(45), spot(46)]);
    final b0 = day(0, [spot(45), spot(46)]);

    await g.beginTrip(historyId: 101);
    g.markSpotDone(a0, a0.legs.first);
    await g.persistCompletedSpots();
    await g.beginTrip(historyId: 202);
    g.markSpotDone(b0, b0.legs.last);
    await g.persistCompletedSpots();

    // "Restart": memory gone, prefs kept.
    g.clear();
    expect(g.completedSpots, isEmpty);

    await g.beginTrip(historyId: 101);
    expect(g.isSpotDone(a0, a0.legs.first), isTrue);
    expect(g.isSpotDone(a0, a0.legs.last), isFalse);

    await g.beginTrip(historyId: 202);
    expect(g.isSpotDone(b0, b0.legs.first), isFalse);
    expect(g.isSpotDone(b0, b0.legs.last), isTrue);
  });

  test('a mark is written without anyone awaiting it', () async {
    final a0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(a0, a0.legs.first);
    await pumpEventQueue();

    g.clear();
    await g.beginTrip(historyId: 101);
    expect(g.isSpotDone(a0, a0.legs.first), isTrue);
  });

  test('the same place on two days of one trip is tracked separately',
      () async {
    final d0 = day(0, [spot(45)]);
    final d1 = day(1, [spot(45)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(d0, d0.legs.first);
    expect(g.isSpotDone(d0, d0.legs.first), isTrue);
    expect(g.isSpotDone(d1, d1.legs.first), isFalse);
  });

  test('the same place twice on one day is two stops', () async {
    final first = spot(45);
    final again = spot(45);
    final d0 = day(0, [first, travel(), spot(46), travel(), again]);
    await g.beginTrip(historyId: 101);
    expect(g.markSpotDone(d0, first), isFalse);
    expect(g.isSpotDone(d0, again), isFalse);
    g.markSpotDone(d0, d0.legs[2]);
    expect(g.markSpotDone(d0, again), isTrue);
  });

  test('a trip saved both in History and on the device keeps one set',
      () async {
    final d0 = day(0, [spot(45), spot(46)]);
    await g.beginTrip(historyId: 101);
    g.activeLocalSaveId = -1700000000000;
    g.markSpotDone(d0, d0.legs.first);
    await g.persistCompletedSpots();

    g.clear();
    await g.beginTrip(localSaveId: -1700000000000);
    expect(g.isSpotDone(d0, d0.legs.first), isTrue,
        reason: 'opening the device copy shows the ticks made before saving');
  });

  test('the old device-wide set is dropped, not guessed into a trip',
      () async {
    SharedPreferences.setMockInitialValues({
      'itinerary_completed_spots': ['0:45', '1:46'],
    });
    g.clear();
    final d0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 101);
    expect(g.isSpotDone(d0, d0.legs.first), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('itinerary_completed_spots'), isFalse);
  });

  test('a slow load for trip A never lands on trip B', () async {
    final d0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(d0, d0.legs.first);
    await g.persistCompletedSpots();
    g.clear();

    // Open A, and switch to B before A's load has come back.
    final loadingA = g.beginTrip(historyId: 101);
    final loadingB = g.beginTrip(historyId: 202);
    await Future.wait([loadingA, loadingB]);
    expect(g.activeHistoryId, 202);
    expect(g.isSpotDone(d0, d0.legs.first), isFalse);
  });

  test('a stop marked before the trip\'s ticks load keeps the stored ones',
      () async {
    final d0 = day(0, [spot(45), spot(46)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(d0, d0.legs.first);
    await g.persistCompletedSpots();
    g.clear();

    // The History sheet does not wait for the load before drawing.
    final loading = g.beginTrip(historyId: 101);
    g.markSpotDone(d0, d0.legs.last);
    await loading;
    await pumpEventQueue();

    g.clear();
    await g.beginTrip(historyId: 101);
    expect(g.isSpotDone(d0, d0.legs.first), isTrue,
        reason: 'the early mark wrote [46] over the stored [45]');
    expect(g.isSpotDone(d0, d0.legs.last), isTrue);
  });

  test('a trip can start with ticks it carries over', () async {
    final d0 = day(0, [spot(45)]);
    await g.beginTrip(completedSpots: ['0:45']);
    expect(g.isSpotDone(d0, d0.legs.first), isTrue);
  });

  test('trip key kinds are told apart', () {
    expect(isLocalTripKey(localTripKey(-5)), isTrue);
    expect(isLocalTripKey(historyTripKey(-5)), isFalse);
    expect(isGuestHistoryKey(historyTripKey(-5)), isTrue);
    expect(isGuestHistoryKey(historyTripKey(5)), isFalse);
    expect(isServerHistoryKey(historyTripKey(5)), isTrue);
    expect(isServerHistoryKey(historyTripKey(-5)), isFalse);
    expect(isServerHistoryKey(localTripKey(5)), isFalse);
  });

  test('a new trip starts with no days ticked and no record', () async {
    await g.beginTrip(historyId: 101, completedDays: [0, 2]);
    g.activeLocalSaveId = -5;
    expect(g.completedDays, {0, 2});

    await g.beginTrip();
    expect(g.completedDays, isEmpty);
    expect(g.activeHistoryId, isNull);
    expect(g.activeLocalSaveId, isNull);
  });

  test('deleting a trip forgets its ticks', () async {
    final d0 = day(0, [spot(45)]);
    await g.beginTrip(historyId: 101);
    g.markSpotDone(d0, d0.legs.first);
    await g.persistCompletedSpots();

    await g.forgetTripMarks((key) => key == historyTripKey(101));
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('itinerary_completed_spots_by_trip');
    final store = raw == null ? const {} : jsonDecode(raw) as Map;
    expect(store.containsKey(historyTripKey(101)), isFalse);
  });

  group('wiring', () {
    String source(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');

    String body(String s, String signature) {
      final start = s.indexOf(signature);
      expect(start, isNonNegative, reason: '$signature not found');
      // The body's brace, not a named-parameter list's.
      final open = RegExp(r'\)\s*(async\s*)?\{').firstMatch(s.substring(start));
      expect(open, isNotNull, reason: '$signature has no body');
      var depth = 0;
      for (var i = start + open!.end - 1; i < s.length; i++) {
        if (s[i] == '{') depth++;
        if (s[i] == '}' && --depth == 0) return s.substring(start, i + 1);
      }
      fail('$signature is never closed');
    }

    test('the spot sheet only ticks a check-in made in that sheet', () {
      final sheet =
          body(source('lib/saved_page.dart'), 'void _openSpotSheet(');
      expect(sheet, contains('checkedInBefore'),
          reason: 'A place checked in on an earlier trip is in the '
              'account-wide set; any save or rating in the sheet then '
              'struck the stop on this trip.');
    });

    test('a History or device save only adopts its id for the same trip', () {
      final saved = source('lib/saved_page.dart');
      for (final fn in [
        'Future<void> _autoSaveToHistory(',
        'Future<void> _saveCurrentLocally(',
      ]) {
        expect(body(saved, fn), contains('tripGeneration'),
            reason: '$fn can return after the traveller opened another '
                'trip, which then inherits this record id and its ticks.');
      }
    });

    test('every path that switches trips goes through beginTrip', () {
      final saved = source('lib/saved_page.dart');
      expect(body(saved, 'void _loadHistoryItinerary('), contains('beginTrip('));
      expect(body(saved, 'Future<void> _quickBuildItinerary('), contains('beginTrip('));
      expect(body(saved, 'Future<void> _openWizard('), contains('beginTrip('));
      expect(body(source('lib/home_page.dart'), '_openUpcomingTrip('),
          contains('beginTrip('));
      expect(saved, isNot(contains('_spotKey(')));
    });

    test('Edit trip keeps the stops already ticked', () {
      final wizard =
          body(source('lib/saved_page.dart'), 'Future<void> _openWizard(');
      expect(wizard, contains('completedSpots:'),
          reason: 'editing a trip rebuilds it as a new record; without '
              'carrying the ticks over, every stop came back unstruck.');
    });
  });
}
