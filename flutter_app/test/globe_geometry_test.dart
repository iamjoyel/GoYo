import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_app/services/globe_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

/// The globe's pure maths: where a place lands on the disc, and back.
void main() {
  const disc = Offset(200, 400);
  const cam = GlobeCamera(lat: 20, lon: 30, radius: 150, disc: disc);

  group('projection', () {
    test('the camera centre lands on the disc centre', () {
      final p = project(cam, 20, 30)!;
      expect(p.dx, closeTo(disc.dx, 1e-9));
      expect(p.dy, closeTo(disc.dy, 1e-9));
    });

    test('north is up: a point 10° north lands straight above', () {
      final p = project(cam, 30, 30)!;
      expect(p.dx, closeTo(disc.dx, 1e-9));
      expect(p.dy, lessThan(disc.dy));
      // 10° of arc is 10° of the radius, measured along the sphere.
      expect(disc.dy - p.dy, closeTo(150 * math.sin(10 * math.pi / 180), 1e-9));
    });

    test('east is right: a point 10° east lands to the right', () {
      final p = project(cam, 20, 40)!;
      expect(p.dx, greaterThan(disc.dx));
    });

    test('the antipode is on the far side, so it is not drawn', () {
      expect(project(cam, -20, -150), isNull);
    });

    test('a point on the very limb is cut, one just inside it is not', () {
      // 89° away the surface faces the viewer at z = cos 89° ≈ 0.017, under
      // the 0.02 cut; 88° away it is 0.035, over it.
      const eq = GlobeCamera(lat: 0, lon: 0, radius: 100, disc: disc);
      expect(project(eq, 0, 89), isNull);
      expect(project(eq, 0, 88), isNotNull);
      expect(math.cos(89 * math.pi / 180), lessThan(kFarSideZ));
    });

    test('a non-finite place is never drawn', () {
      expect(project(cam, double.nan, 30), isNull);
      expect(project(cam, 20, double.infinity), isNull);
    });

    test('roll π/2 turns north clockwise, to the right of the centre', () {
      final rolled = cam.copyWith(roll: math.pi / 2);
      final centre = project(rolled, 20, 30)!;
      expect(centre.dx, closeTo(disc.dx, 1e-9));
      expect(centre.dy, closeTo(disc.dy, 1e-9));

      final north = project(rolled, 30, 30)!;
      expect(north.dx, greaterThan(disc.dx));
      expect(north.dy, closeTo(disc.dy, 1e-9));
    });

    test('unproject undoes project for 50 places on the near side', () {
      final tilted = cam.copyWith(lat: -35, lon: 170, roll: 0.4);
      final rnd = math.Random(7);
      var checked = 0;
      var tries = 0;
      while (checked < 50) {
        expect(tries++, lessThan(1000), reason: 'sampling stalled');
        final lat = rnd.nextDouble() * 160 - 80;
        final lon = rnd.nextDouble() * 360 - 180;
        final p = project(tilted, lat, lon);
        if (p == null) continue;
        final back = unproject(tilted, p)!;
        expect(back.lat, closeTo(lat, 1e-6));
        expect(wrapLon(back.lon - lon).abs(), lessThan(1e-6));
        checked++;
      }
    });

    test('unproject of a point off the disc is null', () {
      expect(unproject(cam, disc + const Offset(151, 0)), isNull);
      expect(unproject(cam, disc + const Offset(110, 110)), isNull);
      expect(unproject(cam, disc + const Offset(0, 149)), isNotNull);
    });

    test('viewToWorld is a rotation whose view axis is the centre', () {
      final m = viewToWorld(20, 30, 0.7);
      // Columns are orthonormal: MᵀM = I.
      for (var i = 0; i < 3; i++) {
        for (var j = 0; j < 3; j++) {
          var dot = 0.0;
          for (var k = 0; k < 3; k++) {
            dot += m[k * 3 + i] * m[k * 3 + j];
          }
          expect(dot, closeTo(i == j ? 1 : 0, 1e-12));
        }
      }
      // The third column (view z, towards the viewer) is world(lat, lon).
      final phi = 20 * math.pi / 180, lam = 30 * math.pi / 180;
      expect(m[2], closeTo(math.cos(phi) * math.sin(lam), 1e-12));
      expect(m[5], closeTo(math.sin(phi), 1e-12));
      expect(m[8], closeTo(math.cos(phi) * math.cos(lam), 1e-12));
    });
  });

  group('wrapLon and clampLat', () {
    test('longitude wraps into [-180, 180)', () {
      expect(wrapLon(190), closeTo(-170, 1e-9));
      expect(wrapLon(-190), closeTo(170, 1e-9));
      expect(wrapLon(180), -180);
      expect(wrapLon(-180), -180);
      expect(wrapLon(540), -180);
      expect(wrapLon(12.5), 12.5);
    });

    test('latitude stops at the limit', () {
      expect(clampLat(85), 80);
      expect(clampLat(-95), -80);
      expect(clampLat(45), 45);
      expect(clampLat(70, limit: 60), 60);
    });

    test('a NaN latitude stays NaN instead of becoming a pole', () {
      // num.clamp orders NaN above everything, so it would quietly come back
      // as 80: a made-up value that an isFinite check downstream can't see.
      expect(clampLat(double.nan).isNaN, isTrue);
    });
  });
}
