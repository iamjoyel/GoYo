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
  group('inverse (Task 4)', () {
    double lonGap(double a, double b) => globe.wrapLon(a - b).abs();

    test('finds the place under a point, across the band', () {
      final rnd = math.Random(17);
      var checked = 0;
      for (var i = 0; i < 400; i++) {
        final lat0 = -78 + rnd.nextDouble() * 156;
        final cam = EarthCamera(
          lat: lat0,
          lon: -180 + rnd.nextDouble() * 360,
          // The two ends exactly, and the band between.
          zoom: switch (i % 4) {
            0 => 3.0,
            1 => 4.0,
            _ => 3 + rnd.nextDouble(),
          },
          bearing: rnd.nextDouble() * 360,
          size: const Size(412, 915),
        );
        // Inside the part of the surface that can't fold (Task 3's test).
        final reach = math.min(50.0, 90 - lat0.abs() - 1);
        final rho = rnd.nextDouble() * reach * math.pi / 180;
        final az = rnd.nextDouble() * 2 * math.pi;
        final p0 = lat0 * math.pi / 180;
        final sLat = math.sin(p0) * math.cos(rho) +
            math.cos(p0) * math.sin(rho) * math.cos(az);
        final lat = math.asin(sLat) * 180 / math.pi;
        // Past Mercator's edge the flat map folds every place onto one line,
        // so near the floor there is no one place under that point.
        if (lat.abs() > 85) continue;
        final lon = cam.lon +
            math.atan2(
                  math.sin(az) * math.sin(rho) * math.cos(p0),
                  math.cos(rho) - math.sin(p0) * sLat,
                ) *
                180 /
                math.pi;
        final at = earthScreen(lat, lon, cam);
        if (at == null) continue;
        final got = placeAt(at, cam);
        expect(got, isNotNull, reason: 'z${cam.zoom} lat0 $lat0');
        expect(got!.lat, closeTo(lat, 1e-6));
        expect(lonGap(got.lon, lon), lessThan(1e-6));
        checked++;
      }
      expect(checked, greaterThan(350));
    });

    test('on the flat map it is flutter_map\'s own inverse', () {
      final rnd = math.Random(19);
      for (var i = 0; i < 200; i++) {
        final size = const Size(412, 915);
        final centre = LatLng(-70 + rnd.nextDouble() * 140, rnd.nextDouble() * 300 - 150);
        final bearing = rnd.nextDouble() * 360;
        final map = MapCamera(
          crs: const Epsg3857(),
          center: centre,
          zoom: 4,
          rotation: bearing,
          nonRotatedSize: size,
        );
        final cam = EarthCamera(
          lat: centre.latitude,
          lon: centre.longitude,
          zoom: 4,
          bearing: bearing,
          size: size,
        );
        final point = Offset(
          rnd.nextDouble() * size.width,
          rnd.nextDouble() * size.height,
        );
        final want = map.screenOffsetToLatLng(point);
        final got = placeAt(point, cam);
        if (want.latitude.abs() > kMercatorMaxLat) {
          expect(got, isNull);
          continue;
        }
        expect(got!.lat, closeTo(want.latitude, 1e-9));
        expect(lonGap(got.lon, want.longitude), lessThan(1e-9));
      }
    });

    test('on the whole globe it is the globe\'s inverse, out to the limb', () {
      final cam = EarthCamera(
        lat: 40,
        lon: 20,
        zoom: 2.5,
        bearing: 15,
        size: const Size(412, 915),
      );
      final g = globe.GlobeCamera(
        lat: 40,
        lon: 20,
        radius: cam.radius,
        disc: cam.centre,
        roll: 15 * math.pi / 180,
      );
      for (final f in [0.0, 0.3, 0.7, 0.95, 0.999]) {
        for (var a = 0.0; a < 2 * math.pi; a += 0.5) {
          final point = cam.centre +
              Offset(math.cos(a), math.sin(a)) * (f * cam.radius);
          final want = globe.unproject(g, point)!;
          final got = placeAt(point, cam)!;
          expect(got.lat, closeTo(want.lat, 1e-9));
          expect(lonGap(got.lon, want.lon), lessThan(1e-9));
        }
      }
      // Off the disc there is only space.
      expect(placeAt(cam.centre + Offset(cam.radius * 1.01, 0), cam), isNull);
    });

    test('above the flat map\'s top edge there is nothing', () {
      final cam = EarthCamera(
        lat: 70,
        lon: 0,
        zoom: 4,
        size: const Size(412, 915),
      );
      expect(placeAt(const Offset(206, -2000), cam), isNull);
    });

    test('NaN can\'t pass: a NaN point or camera finds nothing', () {
      final cam = EarthCamera(
        lat: 10,
        lon: 0,
        zoom: 3.5,
        size: const Size(412, 915),
      );
      expect(placeAt(const Offset(double.nan, 10), cam), isNull);
      expect(placeAt(const Offset(10, double.infinity), cam), isNull);
      expect(
        placeAt(
          const Offset(100, 100),
          EarthCamera(lat: 10, lon: 0, zoom: double.nan, size: cam.size),
        ),
        isNull,
      );
    });
  });
  group('the centre the map accepts at the floor (Task 5)', () {
    // Explore's own constraint (explore_page.dart, MapOptions).
    final contain = CameraConstraint.contain(
      bounds: LatLngBounds(
        const LatLng(-kFloorBoundLat, -180),
        const LatLng(kFloorBoundLat, 180),
      ),
    );
    MapCamera mapAt(LatLng centre, Size size, double bearing) => MapCamera(
      crs: const Epsg3857(),
      center: centre,
      zoom: kEarthBandTop,
      rotation: bearing,
      nonRotatedSize: size,
    );

    test('flutter_map leaves a centre eased into range alone', () {
      final rnd = math.Random(23);
      for (final size in const [Size(412, 915), Size(768, 1024), Size(1366, 1024)]) {
        for (final bearing in [0.0, 30.0, 135.0, 271.0]) {
          for (var i = 0; i < 60; i++) {
            final lat = -89 + rnd.nextDouble() * 178;
            final lon = -180 + rnd.nextDouble() * 360;
            final eased = centreAtFloor(lat, lon, size, bearing: bearing)!;
            final cam = mapAt(LatLng(eased.lat, eased.lon), size, bearing);
            expect(identical(contain.constrain(cam), cam), isTrue,
                reason: '$size $bearing° ($lat, $lon)');
          }
        }
      }
    });

    test('a centre already in range is not moved', () {
      final eased = centreAtFloor(51.5, -0.1, const Size(412, 915))!;
      expect(eased.lat, 51.5);
      expect(eased.lon, -0.1);
    });

    test('the limits are the map\'s own: half a pixel further gets moved', () {
      for (final size in const [Size(412, 915), Size(1366, 1024)]) {
        for (final bearing in [0.0, 40.0]) {
          final limits = floorCentreLimits(size, bearing: bearing)!;
          final perDeg = 4096 / 360;
          // Half a pixel past the edge, in degrees, near each limit.
          final pastLon = limits.lon + 0.5 / perDeg;
          final cam = mapAt(LatLng(0, pastLon), size, bearing);
          expect(identical(contain.constrain(cam), cam), isFalse);
          final northEdge = mapAt(LatLng(limits.lat, 0), size, bearing);
          expect(identical(contain.constrain(northEdge), northEdge), isTrue);
          final past = northEdge.screenOffsetToLatLng(
            northEdge.size.center(Offset.zero) - const Offset(0, 0.5),
          );
          // A centre half a pixel north of the limit, straight up the screen
          // at a bearing of 0; at any bearing, a hair further north.
          final north = mapAt(
            LatLng(bearing == 0 ? past.latitude : limits.lat + 0.01, 0),
            size,
            bearing,
          );
          expect(identical(contain.constrain(north), north), isFalse);
        }
      }
    });

    test('NaN, or a viewport too big for the world, has no centre', () {
      expect(centreAtFloor(double.nan, 0, const Size(412, 915)), isNull);
      expect(centreAtFloor(0, 0, const Size(412, double.infinity)), isNull);
      expect(floorCentreLimits(const Size(5000, 5000)), isNull);
    });
  });

  group('the anchor (Task 11)', () {
    test('the centre lands on the anchor, and the whole picture moves with it',
        () {
      const size = Size(412, 915);
      const anchor = Offset(206, 380);
      for (final zoom in [4.0, 3.5, 2.4]) {
        final plain = EarthCamera(
          lat: 30,
          lon: 20,
          zoom: zoom,
          bearing: 25,
          size: size,
        );
        final moved = EarthCamera(
          lat: 30,
          lon: 20,
          zoom: zoom,
          bearing: 25,
          size: size,
          anchor: anchor,
        );
        expect(moved.centre, anchor);
        expect(earthScreen(30, 20, moved), anchor);
        final shift = anchor - plain.centre;
        for (final (lat, lon) in [(35.0, 28.0), (10.0, 0.0), (55.0, 40.0)]) {
          final a = earthScreen(lat, lon, plain), b = earthScreen(lat, lon, moved);
          expect(a == null, b == null);
          if (a == null) continue;
          expect((b! - (a + shift)).distance, lessThan(1e-9));
          final back = placeAt(b, moved)!;
          expect(back.lat, closeTo(lat, 1e-6));
          expect(back.lon, closeTo(lon, 1e-6));
        }
      }
    });

    test('with no anchor the centre is the viewport\'s middle', () {
      final cam = EarthCamera(lat: 0, lon: 0, zoom: 4, size: const Size(300, 500));
      expect(cam.centre, const Offset(150, 250));
    });
  });

  group('space under the status bar (Task 16)', () {
    const size = Size(400, 800);
    test('none on the flat map, at the floor', () {
      final cam = EarthCamera(lat: 54.5, lon: -2, zoom: 4, size: size);
      expect(showsSpaceAlong(cam, 12), isFalse);
    });

    test('some once the globe sits in its band', () {
      final cam = EarthCamera(
        lat: 54.5,
        lon: -2,
        zoom: 1.2,
        size: size,
        anchor: const Offset(200, 325),
      );
      expect(showsSpaceAlong(cam, 12), isTrue);
    });

    test('a NaN line shows nothing', () {
      final cam = EarthCamera(lat: 0, lon: 0, zoom: 1, size: size);
      expect(showsSpaceAlong(cam, double.nan), isFalse);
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
