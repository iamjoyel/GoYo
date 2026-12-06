import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/services/offline_visit_queue.dart';

Position _pos(double lat, double lon, {double accuracy = 10}) => Position(
      latitude: lat,
      longitude: lon,
      timestamp: DateTime.now(),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

PlaceModel _place(int id, double lat, double lon, {List<String>? cats}) =>
    PlaceModel(
      id: id,
      latitude: lat,
      longitude: lon,
      placeName: 'Spot $id',
      categories: [
        for (final (i, name) in (cats ?? const <String>[]).indexed)
          CategoryModel(id: i + 1, name: name, iconName: name.toLowerCase()),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('completion radius mirrors the server rings', () {
    expect(OfflineVisitQueue.completionRadiusM(_place(1, 0, 0)), 150);
    expect(
        OfflineVisitQueue.completionRadiusM(
            _place(2, 0, 0, cats: ['Mountain'])),
        200);
    expect(
        OfflineVisitQueue.completionRadiusM(_place(3, 0, 0, cats: ['Cafe'])),
        150);
  });

  test('a cave gets the wide-area ring, as on the server', () {
    expect(
        OfflineVisitQueue.completionRadiusM(_place(4, 0, 0, cats: ['Cave'])),
        200);
    expect(
        OfflineVisitQueue.completionRadiusM(_place(5, 0, 0, cats: ['Park'])),
        150);
  });

  test('within the geofence: claim is queued with a timestamp', () async {
    final q = OfflineVisitQueue.instance;
    // ~100 m north of the target — inside the 150 m ring.
    final res = await q.handleOffline(
      place: _place(42, 51.5000, -0.1200),
      email: 't@t.com',
      pos: _pos(51.5009, -0.1200),
    );
    expect(res['status'], 'queued_offline');
    expect(q.pendingPlaceIds, contains(42));

    // Duplicate slide while still offline: no double entry.
    final res2 = await q.handleOffline(
      place: _place(42, 51.5000, -0.1200),
      email: 't@t.com',
      pos: _pos(51.5009, -0.1200),
    );
    expect(res2['status'], 'queued_offline');
    expect(res2['queued'], 1);
  });

  test('outside the geofence: rejected with the live distance', () async {
    // ~1.1 km away — far outside the ring.
    final res = await OfflineVisitQueue.instance.handleOffline(
      place: _place(7, 51.5000, -0.1200),
      email: 't@t.com',
      pos: _pos(51.5100, -0.1200),
    );
    expect(res['status'], 'too_far');
    expect(res['distance_m'], greaterThan(1000));
    expect(OfflineVisitQueue.instance.pendingPlaceIds, isNot(contains(7)));
  });

  group('sync', () {
    final q = OfflineVisitQueue.instance;
    late Future<http.Response> Function(Uri url,
        {Map<String, String>? headers, Object? body}) realPost;
    late int status;
    late int posts;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'user_email': 't@t.com'});
      posts = 0;
      realPost = q.post;
      q.post = (url, {headers, body}) async {
        posts++;
        return http.Response(status == 200 ? '{}' : '{"detail":"no"}', status);
      };
      q.clearForSignOut(); // an empty queue, whatever earlier tests left
      await q.handleOffline(
        place: _place(50, 51.5000, -0.1200),
        email: 't@t.com',
        pos: _pos(51.5009, -0.1200),
      );
    });

    tearDown(() {
      q.post = realPost;
      q.clearForSignOut();
    });

    test('a refused session keeps the claim for when it signs back in',
        () async {
      // A 401 says the session is over, nothing about the claim. Dropping
      // it threw away a spot the traveller had climbed to, for good.
      status = 401;
      await q.syncNow();
      expect(q.pendingPlaceIds, contains(50));
      final saved =
          (await SharedPreferences.getInstance()).getString('offline_visit_queue');
      expect(saved, contains('"place_id":50'));
    });

    test('a retry-later conflict keeps the claim', () async {
      // The server answers 409 "Please try again in a moment." when the
      // account's address moved under the check-in (iamjoyel/GoYo#111) and
      // nothing was written. Dropping it lost the visit for good.
      status = 409;
      await q.syncNow();
      expect(q.pendingPlaceIds, contains(50));
      final saved =
          (await SharedPreferences.getInstance()).getString('offline_visit_queue');
      expect(saved, contains('"place_id":50'));
    });

    test('nobody signed in, nothing is sent', () async {
      // After a session ended the claims wait for their account; sending
      // them meanwhile was a refused request every minute, for ever.
      status = 401;
      await (await SharedPreferences.getInstance()).remove('user_email');
      await q.syncNow();
      expect(posts, 0);
      expect(q.pendingPlaceIds, contains(50));
    });

    test("the server's own verdict on a claim still drops it", () async {
      status = 422;
      await q.syncNow();
      expect(q.pendingPlaceIds, isNot(contains(50)));
    });

    test('an accepted claim leaves the queue', () async {
      status = 200;
      await q.syncNow();
      expect(q.pendingPlaceIds, isEmpty);
    });
  });

  test('weak GPS fix cannot fake presence', () async {
    final res = await OfflineVisitQueue.instance.handleOffline(
      place: _place(9, 51.5000, -0.1200),
      email: 't@t.com',
      pos: _pos(51.5000, -0.1200, accuracy: 400),
    );
    expect(res['status'], 'weak_gps');
  });
}
