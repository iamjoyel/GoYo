import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/globe_geometry.dart' as globe;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// The Earth's one forward map, from a place to a screen position, and its
/// inverse. The flat end of it has to be flutter_map's own projection to the
/// hundredth of a pixel, or the swap at the floor shows.
void main() {
  group('flat map (Task 1)', () {
    test('the Mercator latitude limit is flutter_map\'s', () {
      expect(kMercatorMaxLat, SphericalMercator.maxLatitude);
    });

    test('matches flutter_map for 500 places, zooms 0-4, any bearing', () {
      final rnd = math.Random(7);
      var worst = 0.0;
      for (var i = 0; i < 500; i++) {
        final size = Size(
          300 + rnd.nextDouble() * 900,
          500 + rnd.nextDouble() * 900,
        );
        final zoom = rnd.nextDouble() * 4;
        final bearing = rnd.nextDouble() * 360;
        final centre = LatLng(
          -80 + rnd.nextDouble() * 160,
          -180 + rnd.nextDouble() * 360,
        );
        // Places past the latitude limit too: both sides clamp them.
        final place = LatLng(
          -89 + rnd.nextDouble() * 178,
          -180 + rnd.nextDouble() * 360,
        );
        final map = MapCamera(
          crs: const Epsg3857(),
          center: centre,
          zoom: zoom,
          rotation: bearing,
          nonRotatedSize: size,
        );
        final cam = EarthCamera(
          lat: centre.latitude,
          lon: centre.longitude,
          zoom: zoom,
          bearing: bearing,
          size: size,
        );
        final want = map.latLngToScreenOffset(place);
        final got = mercatorScreen(place.latitude, place.longitude, cam)!;
        worst = math.max(worst, (got - want).distance);
      }
      expect(worst, lessThan(0.01));
    });

    test('the camera centre lands on the viewport centre', () {
      final cam = EarthCamera(
        lat: 51.5,
        lon: -0.1,
        zoom: 4,
        bearing: 30,
        size: const Size(400, 800),
      );
      final p = mercatorScreen(51.5, -0.1, cam)!;
      expect(p.dx, closeTo(200, 1e-9));
      expect(p.dy, closeTo(400, 1e-9));
    });

    test('NaN or infinite input answers null', () {
      final cam = EarthCamera(
        lat: 0,
        lon: 0,
        zoom: 4,
        size: const Size(400, 800),
      );
      expect(mercatorScreen(double.nan, 0, cam), isNull);
      expect(mercatorScreen(0, double.infinity, cam), isNull);
      for (final bad in [
        EarthCamera(lat: double.nan, lon: 0, zoom: 4, size: const Size(4, 8)),
        EarthCamera(lat: 0, lon: 0, zoom: double.nan, size: const Size(4, 8)),
        EarthCamera(
          lat: 0,
          lon: 0,
          zoom: 4,
          bearing: double.infinity,
          size: const Size(4, 8),
        ),
        EarthCamera(lat: 0, lon: 0, zoom: 4000, size: const Size(4, 8)),
      ]) {
        expect(mercatorScreen(10, 10, bad), isNull);
      }
    });
  });
  group('globe (Task 2)', () {
    test('agrees with the globe maths it replaces, at any bearing', () {
      final rnd = math.Random(11);
      var compared = 0;
      for (var i = 0; i < 300; i++) {
        final cam = EarthCamera(
          lat: -80 + rnd.nextDouble() * 160,
          lon: -180 + rnd.nextDouble() * 360,
          zoom: 1 + rnd.nextDouble() * 3,
          bearing: rnd.nextDouble() * 360,
          size: const Size(412, 915),
        );
        final lat = -89 + rnd.nextDouble() * 178;
        final lon = -180 + rnd.nextDouble() * 360;
        final want = globe.project(
          globe.GlobeCamera(
            lat: cam.lat,
            lon: cam.lon,
            radius: cam.radius,
            disc: cam.centre,
            roll: cam.bearing * math.pi / 180,
          ),
          lat,
          lon,
        );
        final got = orthoScreen(lat, lon, cam);
        expect(got == null, want == null);
        if (got == null || want == null) continue;
        expect((got - want).distance, lessThan(1e-9));
        compared++;
      }
      expect(compared, greaterThan(100));
    });

    test('shows the centre at the map\'s scale and bearing', () {
      // A step of a ten-thousandth of a degree east and north of the centre
      // has to move the same on the globe as on the map, at any latitude.
      for (final lat in [-78.0, -45.0, 0.0, 30.0, 54.5, 78.0]) {
        for (final bearing in [0.0, 37.0, 211.0]) {
          final cam = EarthCamera(
            lat: lat,
            lon: 20,
            zoom: 3.4,
            bearing: bearing,
            size: const Size(412, 915),
          );
          for (final (dLat, dLon) in [(0.0, 1e-4), (1e-4, 0.0)]) {
            final m = mercatorScreen(lat + dLat, 20 + dLon, cam)! - cam.centre;
            final o = orthoScreen(lat + dLat, 20 + dLon, cam)! - cam.centre;
            expect((m - o).distance / m.distance, lessThan(1e-4));
          }
        }
      }
    });

    test('the radius is the map\'s scale at the centre latitude', () {
      final cam = EarthCamera(
        lat: 60,
        lon: 0,
        zoom: 4,
        size: const Size(412, 915),
      );
      // 4096 px of world over 2π radians, stretched by 1/cos 60° = 2.
      expect(cam.radius, closeTo(4096 / (2 * math.pi) * 2, 1e-9));
    });

    test('the far side is not drawn, and NaN answers null', () {
      final cam = EarthCamera(
        lat: 0,
        lon: 0,
        zoom: 2,
        size: const Size(412, 915),
      );
      expect(orthoScreen(0, 180, cam), isNull);
      expect(orthoScreen(0, 89, cam), isNull); // inside the limb cut
      expect(orthoScreen(0, 88, cam), isNotNull);
      expect(orthoScreen(double.nan, 0, cam), isNull);
      expect(
        orthoScreen(
          0,
          0,
          EarthCamera(lat: 0, lon: 0, zoom: double.nan, size: cam.size),
        ),
        isNull,
      );
    });
  });
}
