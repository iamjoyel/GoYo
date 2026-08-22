// Covers rebuildStartLocation: which base a rebuild (drag-reorder, swipe to
// remove, move to another day) sends as the v2 request's `start_location`.
//
// ItineraryGlobalState seeds its stay fields with an "Edinburgh Base" at
// 55.95/-3.20 that ONLY the wizard's location step ever replaces. Sending
// them regardless moved the base of every rebuilt trip to Edinburgh whatever
// city it was actually in — a Glasgow or London trip would be rescheduled
// around a point in Scotland it had never been given — and it also relabelled
// an Edinburgh trip's own start from the area name to "Edinburgh Base", which
// is how the bug was first spotted on a device.
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('rebuildStartLocation', () {
    test('a base the traveller chose is sent as-is', () {
      final base = rebuildStartLocation(
        stayIsSet: true,
        stayLat: 48.8566,
        stayLon: 2.3522,
        stayName: 'Hôtel du Louvre',
        storedStartLocation: const {'lat': 55.95, 'lon': -3.20, 'name': 'old'},
      );

      expect(base, {
        'lat': 48.8566,
        'lon': 2.3522,
        'name': 'Hôtel du Louvre',
      });
    });

    test('a chosen base with no name still gets a usable label', () {
      final base = rebuildStartLocation(
        stayIsSet: true,
        stayLat: 48.8566,
        stayLon: 2.3522,
        stayName: '',
        storedStartLocation: null,
      );

      expect(base?['name'], 'Base');
    });

    test('an unchosen base never leaks the seeded Edinburgh placeholder', () {
      // The exact state a quick-built trip is in: the wizard was never
      // opened, so the stay fields still hold their seed values.
      final base = rebuildStartLocation(
        stayIsSet: false,
        stayLat: 55.95,
        stayLon: -3.20,
        stayName: 'Edinburgh Base',
        storedStartLocation: null,
      );

      // Null, not the placeholder: leaving the key out lets the planner fall
      // back to the area centre, exactly as it did on the first build.
      expect(base, isNull);
    });

    test("an unchosen base falls back to the trip's own stored one", () {
      final base = rebuildStartLocation(
        stayIsSet: false,
        stayLat: 55.95,
        stayLon: -3.20,
        stayName: 'Edinburgh Base',
        storedStartLocation: const {
          'lat': 55.8612,
          'lon': -4.2502,
          'name': 'Glasgow, Glasgow City',
        },
      );

      expect(base, {
        'lat': 55.8612,
        'lon': -4.2502,
        'name': 'Glasgow, Glasgow City',
      });
    });

    test('a malformed stored base is ignored rather than passed on', () {
      expect(
        rebuildStartLocation(
          stayIsSet: false,
          stayLat: 55.95,
          stayLon: -3.20,
          stayName: 'Edinburgh Base',
          storedStartLocation: 'Edinburgh',
        ),
        isNull,
      );
    });
  });
}
