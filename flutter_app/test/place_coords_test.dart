import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/models/place_model.dart';

/// A coordinate nobody could read used to become 0.0, which is a real place --
/// Null Island, in the Gulf of Guinea. `isFinite` waved it through, so one bad
/// row pinned a spot in the Atlantic and dragged the fit-all-spots bounds a
/// thousand miles off the trip.
void main() {
  PlaceModel parse(Object? lat, Object? lon) => PlaceModel.fromJson({
        'id': 1,
        'place_name': 'Somewhere',
        'latitude': lat,
        'longitude': lon,
      });

  group('hasValidLocation', () {
    test('a real coordinate is mappable', () {
      final p = parse(55.9486, -3.1999);
      expect(p.hasValidLocation, isTrue);
      expect(p.latitude, closeTo(55.9486, 0.0001));
    });

    test('a missing coordinate is not mappable', () {
      expect(parse(null, null).hasValidLocation, isFalse);
      expect(parse(55.9, null).hasValidLocation, isFalse);
      expect(parse(null, -3.1).hasValidLocation, isFalse);
    });

    test('a non-numeric coordinate is not mappable', () {
      expect(parse('not a number', 'nor this').hasValidLocation, isFalse);
    });

    test('exactly (0, 0) is treated as absent, not as the Gulf of Guinea', () {
      final p = parse(0, 0);
      expect(p.hasValidLocation, isFalse,
          reason: 'this is the value an unreadable payload leaves behind, and '
              'it is indistinguishable from someone genuinely at Null Island '
              '-- of which GoYo has none');
    });

    test('a coordinate outside the world is not mappable', () {
      expect(parse(91.0, 0.0).hasValidLocation, isFalse);
      expect(parse(0.0, 181.0).hasValidLocation, isFalse);
      expect(parse(-90.1, 10.0).hasValidLocation, isFalse);
    });

    test('zero in one axis alone is still a real place', () {
      // The prime meridian and the equator are not errors.
      expect(parse(51.4779, 0.0).hasValidLocation, isTrue);
      expect(parse(0.0, 32.5825).hasValidLocation, isTrue);
    });

    test('the unmappable case still yields finite numbers to read', () {
      // 46 call sites read these as non-null doubles; the flag is what map
      // code checks, so the values must stay safe to touch.
      final p = parse(double.nan, double.infinity);
      expect(p.hasValidLocation, isFalse);
      expect(p.latitude.isFinite, isTrue);
      expect(p.longitude.isFinite, isTrue);
    });
  });
}
