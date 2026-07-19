import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/explore_page.dart';

/// Mirrors the real payload of GET /api/app/places/search.
Map<String, dynamic> samplePayload() => {
      'query': 'Edinburgh',
      'resolved_location': {
        'name': 'City of Edinburgh, Alba / Scotland, United Kingdom',
        'latitude': 55.9533456,
        'longitude': -3.1883749,
        'bounding_box': {
          'south': 55.8188093,
          'north': 55.9917668,
          'west': -3.4495326,
          'east': -3.0777599,
        },
        'match': 'boundary',
      },
      'count': 2,
      'results': [
        {
          'id': 4,
          'place_name': 'Edinburgh Castle',
          'latitude': 55.9486,
          'longitude': -3.1999,
          'image_url': '',
          'description': 'A historic castle.',
          'rating': 5.0,
          'num_ratings': 0,
          'categories': [],
          'distance': {'value': 0.55, 'unit': 'mi', 'km': 0.89},
        },
        {
          'id': 1,
          'place_name': 'gilmerton',
          'latitude': 55.9041,
          'longitude': -3.1456,
          'image_url': '/uploads/x.jpeg',
          'description': 'desc',
          'rating': 5.0,
          'num_ratings': 0,
          'categories': [
            {'id': 2, 'name': 'Mountain', 'icon_name': 'terrain'},
          ],
          'distance': {'value': 3.78, 'unit': 'mi', 'km': 6.09},
        },
      ],
    };

void main() {
  group('NearbySearchResult.fromJson', () {
    test('parses resolved location and shortens the label', () {
      final r = NearbySearchResult.fromJson(samplePayload(), 'edinburgh');
      expect(r.label, 'City of Edinburgh');
      expect(r.centerLat, closeTo(55.9533, 0.001));
      expect(r.centerLon, closeTo(-3.1884, 0.001));
    });

    test('parses the area bounding box for the camera fit', () {
      final r = NearbySearchResult.fromJson(samplePayload(), 'x');
      expect(r.bounds, isNotNull);
      expect(r.bounds!.south, closeTo(55.8188, 0.001));
      expect(r.bounds!.north, closeTo(55.9918, 0.001));
      expect(r.bounds!.west, closeTo(-3.4495, 0.001));
      expect(r.bounds!.east, closeTo(-3.0778, 0.001));
    });

    test('keeps the server order (rating desc, distance tiebreak)', () {
      final r = NearbySearchResult.fromJson(samplePayload(), 'x');
      expect(r.places.map((p) => p.placeName).toList(),
          ['Edinburgh Castle', 'gilmerton']);
    });

    test('maps distances by place id', () {
      final r = NearbySearchResult.fromJson(samplePayload(), 'x');
      expect(r.distances[4], closeTo(0.55, 0.001));
      expect(r.distances[1], closeTo(3.78, 0.001));
    });

    test('parses place fields including categories', () {
      final r = NearbySearchResult.fromJson(samplePayload(), 'x');
      final gilmerton = r.places[1];
      expect(gilmerton.id, 1);
      expect(gilmerton.rating, 5.0);
      expect(gilmerton.categories?.single.name, 'Mountain');
    });

    test('handles empty results and missing resolved name gracefully', () {
      final r = NearbySearchResult.fromJson({
        'resolved_location': {'latitude': 51.5, 'longitude': -0.12},
        'results': [],
      }, 'London');
      expect(r.label, 'London');
      expect(r.places, isEmpty);
      expect(r.distances, isEmpty);
      expect(r.centerLat, 51.5);
      expect(r.bounds, isNull);
    });
  });
}
