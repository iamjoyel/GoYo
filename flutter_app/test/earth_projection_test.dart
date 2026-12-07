import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/globe_geometry.dart' as globe;
import 'package:flutter_app/widgets/globe_config.dart';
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
  group('morph (Task 3)', () {
    test('t runs 0 at the floor to 1 a zoom below, smoothly', () {
      expect(kEarthBandTop, GlobeConfig.floorZoom);
      expect(kEarthBandBottom, kEarthBandTop - 1);
      expect(morphT(4), 0);
      expect(morphT(9), 0);
      expect(morphT(3), 1);
      expect(morphT(-2), 1);
      expect(morphT(3.5), closeTo(0.5, 1e-12));
      expect(morphT(double.nan), 0);
      var last = 0.0;
      for (var z = 4.0; z >= 3; z -= 0.01) {
        final t = morphT(z);
        expect(t, greaterThanOrEqualTo(last));
        last = t;
      }
    });

    EarthCamera at(double lat, double zoom, {double bearing = 0}) =>
        EarthCamera(
          lat: lat,
          lon: 10,
          zoom: zoom,
          bearing: bearing,
          size: const Size(412, 915),
        );

    test('the centre stays put at every t', () {
      for (final lat in [-60.0, 0.0, 54.5, 78.0]) {
        for (var z = 2.5; z <= 4.5; z += 0.125) {
          final cam = at(lat, z, bearing: 25);
          final p = earthScreen(lat, 10, cam)!;
          expect((p - cam.centre).distance, lessThan(1e-9));
        }
      }
    });

    test('the centre keeps the map\'s scale and bearing at every t', () {
      for (final lat in [-60.0, 0.0, 54.5, 78.0]) {
        for (var z = 3.0; z <= 4.0; z += 0.125) {
          final cam = at(lat, z, bearing: 140);
          for (final (dLat, dLon) in [(0.0, 1e-4), (1e-4, 0.0)]) {
            final m = mercatorScreen(lat + dLat, 10 + dLon, cam)! - cam.centre;
            final p = earthScreen(lat + dLat, 10 + dLon, cam)! - cam.centre;
            expect((m - p).distance / m.distance, lessThan(1e-4));
          }
        }
      }
    });

    test('t = 0 is the flat map exactly, t = 1 the globe exactly', () {
      final rnd = math.Random(3);
      for (var i = 0; i < 300; i++) {
        final lat0 = -78 + rnd.nextDouble() * 156;
        final bearing = rnd.nextDouble() * 360;
        final lat = lat0 - 30 + rnd.nextDouble() * 60;
        final lon = 10 - 40 + rnd.nextDouble() * 80;
        final flat = at(lat0, 4 + rnd.nextDouble(), bearing: bearing);
        final m = mercatorScreen(lat, lon, flat)!;
        final p = earthScreen(lat, lon, flat);
        if (p != null) expect((p - m).distance, lessThan(1e-9));
        final round = at(lat0, 1 + 2 * rnd.nextDouble(), bearing: bearing);
        final o = orthoScreen(lat, lon, round);
        final q = earthScreen(lat, lon, round);
        expect(q == null, o == null);
        if (q != null) expect((q - o!).distance, lessThan(1e-9));
      }
    });

    test('positions move continuously with the zoom', () {
      // Smooth motion moves a tenth as far in a tenth of the zoom; a jump
      // anywhere would move as far in both.
      final rnd = math.Random(5);
      for (final lat0 in [0.0, 40.0, 54.5, 70.0, 78.0]) {
        for (var i = 0; i < 25; i++) {
          final lat = lat0 - 20 + rnd.nextDouble() * 40;
          final lon = 10 - 30 + rnd.nextDouble() * 60;
          double worstStep(double h) {
            var worst = 0.0;
            Offset? last;
            for (var z = 4.05; z >= 2.95; z -= h) {
              final p = earthScreen(lat, lon, at(lat0, z, bearing: 30));
              if (p != null && last != null) {
                worst = math.max(worst, (p - last).distance);
              }
              last = p;
            }
            return worst;
          }

          final coarse = worstStep(1e-3), fine = worstStep(1e-4);
          expect(fine, lessThanOrEqualTo(0.2 * coarse + 1e-9));
        }
      }
    });

    test('short of the pole and within 55° of the centre, no fold', () {
      // Orientation of a small cell round each point keeps the map's sign, at
      // every t, so the body of the surface, where the spots are, can't land
      // face-down over itself. Past the pole and near the limb the pole and
      // seam weights can tuck it under; the painter draws outer rings first
      // so the nearer surface covers those.
      for (final lat0 in [0.0, 10.0, 30.0, 54.5, 70.0, 78.0, -40.0, -78.0]) {
        final reach = math.min(55.0, 90 - lat0.abs() - 0.5);
        for (var z = 3.0; z <= 4.0; z += 0.05) {
          final cam = at(lat0, z);
          for (var rho = 1.0; rho <= reach; rho += 1.5) {
            for (var a = 0.0; a < 360; a += 5) {
              final c = _corner(cam, lat0, rho, a);
              if (c == null) continue;
              expect(c, greaterThan(-0.02), reason: '$lat0° z$z ρ$rho α$a');
            }
          }
        }
      }
    });

    test('rings round a pole close up once the curl is under way', () {
      // Behind the pole the flat map's longitude wraps; the surface there has
      // to be the globe's alone, or a wedge of space opens at the seam.
      for (final lat0 in [54.5, 70.0, 78.0, -70.0]) {
        for (final z in [3.7, 3.5, 3.2]) {
          final cam = at(lat0, z);
          final beyond = lat0 > 0 ? 88.0 : -88.0;
          final east = earthScreen(beyond, 10 + 179.9, cam);
          final west = earthScreen(beyond, 10 - 179.9, cam);
          if (east == null || west == null) continue;
          expect((east - west).distance, lessThan(1.0));
        }
      }
    });

    test('NaN answers null', () {
      expect(earthScreen(double.nan, 0, at(0, 3.5)), isNull);
      expect(earthScreen(0, 0, at(double.nan, 3.5)), isNull);
    });
  });
}

/// The orientation of a small cell of the surface at angular distance [rho]
/// and azimuth [azimuth] (degrees, clockwise from north) from the centre.
/// Positive keeps the map's orientation.
double? _corner(EarthCamera cam, double lat0, double rho, double azimuth) {
  ({double lat, double lon}) dest(double r, double a) {
    final p0 = lat0 * math.pi / 180, rr = r * math.pi / 180;
    final aa = a * math.pi / 180;
    final s = math.sin(p0) * math.cos(rr) +
        math.cos(p0) * math.sin(rr) * math.cos(aa);
    final lat = math.asin(s);
    final dLon = math.atan2(
      math.sin(aa) * math.sin(rr) * math.cos(p0),
      math.cos(rr) - math.sin(p0) * s,
    );
    return (lat: lat * 180 / math.pi, lon: cam.lon + dLon * 180 / math.pi);
  }

  const d = 0.05;
  final a = dest(rho, azimuth), b = dest(rho + d, azimuth);
  final c = dest(rho, azimuth + d / math.max(0.01, math.sin(rho * math.pi / 180)));
  final pa = earthScreen(a.lat, a.lon, cam);
  final pb = earthScreen(b.lat, b.lon, cam);
  final pc = earthScreen(c.lat, c.lon, cam);
  if (pa == null || pb == null || pc == null) return null;
  // Outward then clockwise: with y down that is a positive cross product.
  // Divided by both lengths, it is the sine of the cell's corner angle, so a
  // cell squashed flat against Mercator's edge reads 0, not a fold.
  final u = pb - pa, v = pc - pa;
  return (u.dx * v.dy - u.dy * v.dx) / (u.distance * v.distance + 1e-12);
}
