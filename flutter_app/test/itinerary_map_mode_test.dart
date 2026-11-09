import 'package:flutter_app/itinerary_map_page.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// "Walking and cycling trips open driving directions."
///
/// The route map asked OSRM for a car route and showed the car's minutes, and
/// "Open in Google Maps" always sent travelmode=driving, whatever the trip was
/// planned for. The trip's mode now travels with it -- the plan's
/// summary.travel_mode, else the request it was built from -- and the map uses
/// it for the minutes it shows and the directions it hands off.
void main() {
  group('tripTravelMode', () {
    test('the plan says which mode it was built for', () {
      expect(tripTravelMode({'travel_mode': 'walking'}, null), 'walking');
      expect(tripTravelMode({'travel_mode': 'transit'}, {'travel_mode': 'driving'}),
          'transit');
    });

    test('a trip saved before plans carried a mode falls back to its request',
        () {
      expect(tripTravelMode(null, {'travel_mode': 'cycling'}), 'cycling');
      expect(tripTravelMode(const {}, {'travel_mode': 'bus'}), 'transit');
    });

    test('with neither, the stated default is driving', () {
      expect(kDefaultTravelMode, 'driving');
      expect(tripTravelMode(null, null), 'driving');
      expect(tripTravelMode(const {}, const {}), 'driving');
    });

    test('a value no planner sends is skipped, not trusted', () {
      expect(tripTravelMode({'travel_mode': 'teleport'}, {'travel_mode': 'walking'}),
          'walking');
      expect(tripTravelMode({'travel_mode': 7}, null), 'driving');
    });
  });

  group('Google Maps hand-off', () {
    const points = [
      LatLng(55.95, -3.19),
      LatLng(55.948, -3.2),
      LatLng(55.946, -3.21),
    ];

    test('each trip mode opens the matching Google mode', () {
      expect(googleMapsTravelMode('driving'), 'driving');
      expect(googleMapsTravelMode('walking'), 'walking');
      expect(googleMapsTravelMode('cycling'), 'bicycling');
      expect(googleMapsTravelMode('transit'), 'transit');
    });

    test('a walking trip no longer opens driving directions', () {
      final uri = googleMapsDirectionsUri(points, 'walking');
      expect(uri.queryParameters['travelmode'], 'walking');
      expect(uri.queryParameters['origin'], '55.950000,-3.190000');
      expect(uri.queryParameters['destination'], '55.946000,-3.210000');
      expect(uri.queryParameters['waypoints'], '55.948000,-3.200000');
    });

    test('a cycling trip opens bicycling directions', () {
      expect(googleMapsDirectionsUri(points, 'cycling').queryParameters['travelmode'],
          'bicycling');
    });

    test('a transit trip hands off to Google\'s live transit directions', () {
      expect(googleMapsDirectionsUri(points, 'transit').queryParameters['travelmode'],
          'transit');
    });

    test('no more than nine waypoints are sent', () {
      final many = [
        for (var i = 0; i < 20; i++) LatLng(55.9 + i / 1000, -3.2),
      ];
      final wp = googleMapsDirectionsUri(many, 'walking').queryParameters['waypoints']!;
      expect(wp.split('|').length, 9);
    });
  });

  group('route minutes on the map', () {
    test('driving keeps the router\'s own minutes', () {
      expect(mapRouteMinutes('driving', 9.0, 12), 12);
    });

    test('walking and cycling are timed at their own pace, not the car\'s', () {
      expect(mapRouteMinutes('walking', 4.5, 6), 60);
      expect(mapRouteMinutes('cycling', 15.0, 20), 60);
    });

    test('transit draws no road route at all', () {
      expect(drawsRoadRoute('driving'), isTrue);
      expect(drawsRoadRoute('walking'), isTrue);
      expect(drawsRoadRoute('cycling'), isTrue);
      expect(drawsRoadRoute('transit'), isFalse);
      expect(mapRouteMinutes('transit', 9.0, 12), isNull);
    });

    test('a transit day shows the planner\'s own estimate', () {
      final day = ItineraryDay(dayIndex: 0, date: '2026-07-01', legs: [
        ItineraryLeg(type: 'stay'),
        ItineraryLeg(type: 'travel', durationMinutes: 17),
        ItineraryLeg(type: 'spot', durationMinutes: 60),
        ItineraryLeg(type: 'travel', durationMinutes: 24),
      ]);
      expect(plannedTravelMinutes(day), 41);
      expect(plannedTravelMinutes(ItineraryDay(dayIndex: 1, date: '2026-07-02', legs: [])), isNull);
    });
  });

  test('the timeline badge also falls back to the trip\'s request', () {
    final leg = ItineraryLeg(type: 'travel');
    expect(legTravelMode(leg, null, {'travel_mode': 'walking'}), 'walking');
    expect(legTravelMode(leg, {'travel_mode': 'transit'}, {'travel_mode': 'walking'}),
        'transit');
  });
}
