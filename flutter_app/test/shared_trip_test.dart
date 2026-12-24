import 'dart:convert';

import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/saved_page.dart' show clock12, freeTimeLabel;
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/local_itinerary_store.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/trips/shared_trip.dart';
import 'package:flutter_app/trips/trip_actions.dart';
import 'package:flutter_app/trips/trip_share_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what the server says of a trip', () {
    test('a card', () {
      final card = SharedTripCard.fromJson(tripCard())!;
      expect(card.shared, isTrue);
      expect(card.when, '12–13 Mar 2027 · 2 days');
    });

    test('one that is shared no more has nothing to open', () {
      final card = SharedTripCard.fromJson(tripCard(shared: false))!;
      expect(card.shared, isFalse);
      expect(card.ref, isNull);
    });

    test('no trip, and rubbish, throw nothing', () {
      expect(SharedTripCard.fromJson(null), isNull);
      expect(SharedTripCard.fromJson('x'), isNull);
      final odd = SharedTripCard.fromJson(
          {'ref': 3, 'title': 4, 'days': 'two', 'shared': 'yes'})!;
      expect(odd.shared, isFalse);
      expect(odd.when, '');
      expect(SharedTrip.fromJson({...tripBody(), 'plan': null}), isNull);
    });

    test('dates read as people write them', () {
      final d = DateTime(2027, 3, 30);
      expect(tripDates(d, d), '30 Mar 2027');
      expect(tripDates(d, DateTime(2027, 4, 2)), '30 Mar – 2 Apr 2027');
      expect(tripDates(DateTime(2027, 12, 30), DateTime(2028, 1, 2)),
          '30 Dec 2027 – 2 Jan 2028');
    });
  });

  group('the words it travels with', () {
    test('only an older app is told to update', () {
      final words = tripWordsForOldApps('Skye', 1);
      expect(words, 'Shared a trip: Skye, 1 day. Update GoYo to open it.');
      expect(withoutUpdateLine(words), 'Shared a trip: Skye, 1 day.');
      expect(withoutUpdateLine('Update GoYo to open it.'),
          'Update GoYo to open it.');
    });

    test('the name it is given says the area and never the stay', () {
      final destination = tripDestination({
        ...tripRequest,
        'stay_location': {'name': 'Rose Cottage'},
      });
      expect(suggestedTripTitle(destination, 2), contains('Isle of Skye'));
      expect(suggestedTripTitle(null, 2), 'My trip');
    });
  });

  test('a leg without a time or a length claims neither', () {
    expect(clock12(null), isNull);
    expect(clock12('00:05'), '12:05 am');
    expect(clock12('13:30'), '1:30 pm');
    expect(freeTimeLabel(null, null), 'Free to explore');
    expect(freeTimeLabel(null, 90), '1h 30m free to explore');
  });

  group('sending', () {
    late FakeGroupServer server;
    late List<Map<String, dynamic>> sent;
    late List<http.Response> refusals;

    setUp(() async {
      server = FakeGroupServer();
      await server.start();
      sent = [];
      refusals = [];
      GroupApi.client = MockClient((request) async {
        if (request.url.path != '/api/connect/trips') {
          return server.answer(request);
        }
        sent.add(json.decode(request.body) as Map<String, dynamic>);
        if (refusals.isNotEmpty) return refusals.removeAt(0);
        return http.Response(
            json.encode({
              'trip': {},
              'sent': [
                for (final _ in sent.last['targets'] as List) {'message': {}},
              ],
            }),
            200);
      });
    });

    Future<int> share() => const TripShareApi().share(
          clientId: 'one-client-id',
          title: 'Skye',
          plan: aTrip(),
          payload: tripRequest,
          includeStay: false,
          to: const [TripChat.friend(7, 'Ben'), TripChat.group('g-1', 'Skye')],
        );

    test('each chat gets words sealed for it', () async {
      expect(await share(), 2);
      final [friend, group] = sent.single['targets'] as List;
      expect(friend['match_id'], 7);
      expect(group['group_ref'], 'g-1');
      expect(group['encrypted'], isTrue);
      expect(
          await ConnectCrypto.decryptGroup(
              'g-1', group['key_version'] as int, group['text'] as String),
          'Shared a trip: Skye, 2 days.');
      expect(sent.single['include_stay'], isFalse);
    });

    test('a group that changed its key is sealed for again, once', () async {
      await share();
      server.version = 2;
      refusals.add(FakeGroupServer.refuse(409, {'code': 'key_changed'}));
      expect(await share(), 2);
      expect(sent, hasLength(3));
      expect((sent.last['targets'] as List).last['key_version'], 2);
      expect(sent.last['client_id'], sent[1]['client_id']);
    });

    test('an answer that lists nothing is not a success', () async {
      refusals.add(http.Response('{}', 200));
      await expectLater(share(), throwsA(isA<GroupFailure>()));
    });
  });

  group('a saved copy', () {
    setUp(() async => FakeGroupServer().start());

    test('is kept once, with its dates', () async {
      final trip = SharedTrip.fromJson(tripBody())!;
      expect(await keepSharedTrip(trip), startsWith('Saved'));
      expect(await keepSharedTrip(trip), startsWith('Already'));
      final saved = (await LocalItineraryStore.list()).single;
      expect(saved['name'], 'Skye in spring');
      expect(saved['payload']['start_date'], '2027-03-12');
      expect(saved['shared_ref'], 't-1');
    });

    test("does not take on the traveller's own last stay", () {
      final g = ItineraryGlobalState.instance;
      g.stayIsSet = true;
      g.stayController.text = 'My hotel in Paris';
      g.areaName = 'Paris';
      g.endLat = 48.8;
      g.mustSeePlaceIds.add(3);
      forgetTripAnswers();
      restoreTripAnswers({'start_date': '2027-03-12'});
      expect(g.stayIsSet, isFalse);
      expect(g.stayController.text, isEmpty);
      expect(g.areaName, isNull);
      expect(g.endLat, isNull);
      expect(g.mustSeePlaceIds, isEmpty);
      expect(g.startDate, DateTime(2027, 3, 12));
    });
  });
}
