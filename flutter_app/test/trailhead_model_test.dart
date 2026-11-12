import 'dart:convert';

import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/models/trailhead.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// The trailheads a spot sheet shows, as GET /api/app/places/{id}/trailheads
/// sends them. A garbled entry is dropped rather than drawn, and the card's
/// distance line never states a time nobody measured.
void main() {
  const spot = LatLng(55.9445, -3.1619);

  Map<String, dynamic> route({
    int id = 11,
    String name = 'Radical Road',
    bool primary = true,
    num distance = 1120,
    num? gain = 85,
    int? minutes = 18,
    List<List<num>>? path,
  }) =>
      {
        'id': id,
        'name': name,
        'is_primary': primary,
        'distance_m': distance,
        'elevation_gain_m': gain,
        'duration_min': minutes,
        'path': path ??
            [
              [55.9500, -3.1700],
              [55.9470, -3.1660],
              [55.9445, -3.1619],
            ],
      };

  Map<String, dynamic> trailhead({
    int id = 1,
    String name = 'Holyrood Park Main Entrance',
    String? description = 'Best starting point for Salisbury Crags.',
    bool recommended = true,
    List<Map<String, dynamic>>? routes,
  }) =>
      {
        'id': id,
        'name': name,
        'description': description,
        'latitude': 55.9500,
        'longitude': -3.1700,
        'is_recommended': recommended,
        'routes': routes ?? [route()],
      };

  String body(List<Map<String, dynamic>> ths) => jsonEncode({'trailheads': ths});

  group('TrailheadList.tryParse', () {
    test('reads a sample, in the order the server sent it', () {
      final list = TrailheadList.tryParse(body([
        trailhead(),
        trailhead(id: 2, name: 'Dunsapie Loch', recommended: false, description: null, routes: []),
      ]))!;

      expect(list, hasLength(2));
      final th = list.first;
      expect(th.id, 1);
      expect(th.name, 'Holyrood Park Main Entrance');
      expect(th.description, 'Best starting point for Salisbury Crags.');
      expect(th.lat, 55.95);
      expect(th.lon, -3.17);
      expect(th.isRecommended, isTrue);
      expect(th.routes, hasLength(1));

      final r = th.primaryRoute!;
      expect(r.id, 11);
      expect(r.name, 'Radical Road');
      expect(r.isPrimary, isTrue);
      expect(r.distanceM, 1120);
      expect(r.elevationGainM, 85);
      expect(r.durationMin, 18);
      expect(r.path, hasLength(3));
      expect(r.path.last, const LatLng(55.9445, -3.1619));

      expect(list[1].description, isNull);
      expect(list[1].primaryRoute, isNull);
    });

    test('an empty list is a real answer, not a failure', () {
      expect(TrailheadList.tryParse(body([])), isEmpty);
    });

    test('a body that is not the expected shape is a failure', () {
      expect(TrailheadList.tryParse('<html>502</html>'), isNull);
      expect(TrailheadList.tryParse('[]'), isNull);
      expect(TrailheadList.tryParse(jsonEncode({'trailheads': 'none'})), isNull);
    });

    test('a malformed route is skipped, and so is one with under 2 points', () {
      final th = TrailheadList.tryParse(body([
        trailhead(routes: [
          route(id: 1, path: [
            [55.95, -3.17],
          ]),
          {
            ...route(id: 2),
            'path': [
              [55.95, -3.17],
              [55.96, 'east'],
            ],
          },
          {...route(id: 3), 'distance_m': 'far'},
          route(id: 4, primary: false),
        ]),
      ]))!.single;

      expect(th.routes.map((r) => r.id), [4]);
    });

    test('a malformed trailhead is skipped, the rest still read', () {
      final list = TrailheadList.tryParse(body([
        {...trailhead(id: 1), 'latitude': 'north'},
        {...trailhead(id: 2), 'name': '  '},
        {...trailhead(id: 3), 'longitude': 200},
        trailhead(id: 4),
      ]))!;
      expect(list.map((t) => t.id), [4]);
    });

    test('an unmeasured time or climb stays unmeasured', () {
      final r = TrailheadList.tryParse(body([
        trailhead(routes: [route(gain: null, minutes: null)]),
      ]))!.single.primaryRoute!;
      expect(r.elevationGainM, isNull);
      expect(r.durationMin, isNull);

      // A zero time is not a time either: it would read "0 min walk".
      final zero = TrailheadList.tryParse(body([
        trailhead(routes: [route(minutes: 0)]),
      ]))!.single.primaryRoute!;
      expect(zero.durationMin, isNull);
    });

    test('the primary route is the flagged one, else the first', () {
      final th = TrailheadList.tryParse(body([
        trailhead(routes: [
          route(id: 1, primary: false),
          route(id: 2, primary: true),
        ]),
      ]))!.single;
      expect(th.primaryRoute!.id, 2);

      final none = TrailheadList.tryParse(body([
        trailhead(routes: [route(id: 5, primary: false), route(id: 6, primary: false)]),
      ]))!.single;
      expect(none.primaryRoute!.id, 5);
    });
  });

  group('distance line', () {
    Trailhead parse(Map<String, dynamic> th) => TrailheadList.tryParse(body([th]))!.single;

    test('a route with a time: distance to the spot and the walk', () {
      expect(trailheadDistanceLine(parse(trailhead()), spot), '1.1 km to spot · 18 min walk');
    });

    test('a route with no time: the distance alone, never "0 min"', () {
      final th = parse(trailhead(routes: [route(minutes: null)]));
      expect(trailheadDistanceLine(th, spot), '1.1 km to spot');
    });

    test('no route: the straight-line distance, said to be one', () {
      final th = parse(trailhead(routes: []));
      final metres = th.straightLineMetres(spot);
      expect(metres, closeTo(793, 5));
      expect(trailheadDistanceLine(th, spot), '${metres.round()} m straight line');
    });

    test('under a kilometre reads in metres; a long walk in hours', () {
      final th = parse(trailhead(routes: [route(distance: 850, minutes: 65)]));
      expect(trailheadDistanceLine(th, spot), '850 m to spot · 1 h 05 min walk');
      // Decided on the rounded value, so 999.7 m is a kilometre.
      expect(formatTrailDistance(999.7), '1.0 km');
    });

    test('another route can be asked for by name', () {
      final th = parse(trailhead(routes: [
        route(id: 1),
        route(id: 2, primary: false, distance: 2400, minutes: 41),
      ]));
      expect(trailheadDistanceLine(th, spot, route: th.routes[1]), '2.4 km to spot · 41 min walk');
    });
  });

  group('PlaceModel.trailheadsEnabled', () {
    Map<String, dynamic> place([Map<String, dynamic> extra = const {}]) =>
        {'id': 7, 'latitude': 55.9445, 'longitude': -3.1619, 'place_name': 'Salisbury Crags', ...extra};

    test('reads the switch when the server sends it', () {
      expect(PlaceModel.fromJson(place({'trailheads_enabled': true})).trailheadsEnabled, isTrue);
      expect(PlaceModel.fromJson(place({'trailheads_enabled': false})).trailheadsEnabled, isFalse);
    });

    test('is off when the field is missing or null (an older server)', () {
      expect(PlaceModel.fromJson(place()).trailheadsEnabled, isFalse);
      expect(PlaceModel.fromJson(place({'trailheads_enabled': null})).trailheadsEnabled, isFalse);
    });
  });
}
