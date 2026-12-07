import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/globe_geometry.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// How Explore hands over to the globe and back. The globe's own pieces have
/// their own tests; this pins the lines in explore_page.dart that connect
/// them, none of which another test would miss, and the one piece of maths
/// that lives there.
void main() {
  String source(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  final s = source('lib/explore_page.dart');

  /// The body of one of the page state's methods, from its signature to the
  /// brace that closes it. Searched from the state class on, since other
  /// classes in the file have a dispose of their own.
  String body(String signature) {
    final open = s.indexOf(signature, s.indexOf('class _ExplorePageState'));
    expect(open, isNonNegative, reason: '$signature is gone');
    var depth = 0;
    for (var i = s.indexOf('{', open); i < s.length; i++) {
      if (s[i] == '{') depth++;
      if (s[i] == '}' && --depth == 0) return s.substring(open, i + 1);
    }
    fail('$signature is never closed');
  }

  group('the map stays the map', () {
    test('its floor is the globe config, and still zoom 4', () {
      expect(s, contains('minZoom: GlobeConfig.floorZoom,'));
      expect(s, isNot(contains('minZoom: 4.0,')));
    });

    test('a Listener watches the pinch without joining the gesture arena', () {
      final at = s.indexOf('onPointerMove: _onMapPointerMove');
      expect(at, isNonNegative);
      expect(s.indexOf('FlutterMap(', at), greaterThan(at),
          reason: 'the Listener wraps the map');
      expect(s.substring(at, s.indexOf('FlutterMap(', at)),
          isNot(contains('GestureDetector')),
          reason: 'a recognizer would compete with the map\'s own pinch');
    });

    test('the map is not painted while the globe covers it', () {
      final off = s.indexOf('Offstage(');
      expect(off, isNonNegative);
      expect(s.substring(off, off + 60), contains('offstage: _globeCovers'));
      expect(s.indexOf('FlutterMap(', off), greaterThan(off));
    });
  });

  group('the globe layer', () {
    test('sits inside the sheet\'s clip, after the map, under the controls',
        () {
      final under = s.indexOf('UnderSheet(');
      final map = s.indexOf('FlutterMap(');
      final globe = s.indexOf('GlobeView(');
      final search = s.indexOf('// 2. Search bar');
      expect(under, isNonNegative);
      expect(globe, greaterThan(map));
      expect(globe, greaterThan(under));
      expect(globe, lessThan(search),
          reason: 'search, chips and buttons stay above the globe');
    });

    test('a tap on a spot opens the same sheet the map pins open', () {
      final globe = s.substring(s.indexOf('GlobeView('));
      final args = globe.substring(0, globe.indexOf('restBottom:'));
      expect(args, contains('onMarkerTap:'));
      expect(args, contains('_showPlaceSheet('));
      expect(args, contains('onClusterTap: _flyToCluster'));
    });

    test('its pins and you are pictures of the map\'s own widgets', () {
      final globe = s.substring(s.indexOf('GlobeView('));
      final args = globe.substring(0, globe.indexOf('restBottom:'));
      expect(args, contains('pinPicture: (look) => _MapPin('));
      expect(args, contains('_MyLocationPuck(imageUrl: _profileImageUrl)'));
      expect(args, contains('puckImage:'));
      expect(args, contains('pins: _globeVisible ? _globePins()'));
    });

    test('it credits OpenStreetMap and opens the same page the map does', () {
      final globe = s.substring(s.indexOf('GlobeView('));
      final args = globe.substring(0, globe.indexOf('restBottom:'));
      expect(args, contains('onCreditTap:'));
      expect(args, contains("'https://www.openstreetmap.org/copyright'"));
    });

    test('the status bar turns light while the globe covers the map', () {
      final region = s.substring(s.indexOf('AnnotatedRegion<'));
      expect(region.substring(0, 200), contains('_globeCovers'));
    });
  });

  group('lifecycle', () {
    test('the globe stops when Explore leaves the screen', () {
      expect(body('void didUpdateWidget(ExplorePage'),
          contains('_globe.active = widget.active'));
    });

    test('dispose frees the controller and the tiles', () {
      final d = body('void dispose()');
      expect(d, contains('_globe.dispose()'));
      expect(d, contains('_globeAssets.dispose()'));
    });

    test('near the floor the map\'s own view is warmed, not while the '
        'globe is up', () {
      final e = body('void _onMapEvent(');
      expect(e, contains('if (!_globe.visible) unawaited(_globeAssets.warm('
          '_floorCamera()));'));
      final f = body('EarthCamera _floorCamera(');
      expect(f, contains('zoom: GlobeConfig.floorZoom'));
      expect(f, contains('bearing: c.rotation'));
      expect(f, contains('size: c.nonRotatedSize'));
    });

    test('the switch in GlobeConfig gates every way in', () {
      expect(body('void _onMapPointerMove('), contains('GlobeConfig.enabled'));
      expect(body('void _zoom('), contains('GlobeConfig.enabled'));
    });

    test('every programmatic move while the globe is up brings the map back',
        () {
      final e = body('void _onMapEvent(');
      expect(e, contains('MapEventWithMove'));
      expect(e, contains('MapEventSource.mapController'));
      expect(e, contains('beginLeave'));
      expect(s, contains('onMapEvent: _onMapEvent,'));
    });
  });

  group('globeRollForMap', () {
    // The map's own camera, turned; the globe at the same centre with the
    // roll Explore hands it. North (and east) must point the same way on
    // both, or the hand-over twists by twice the map's rotation.
    for (final degrees in [0.0, 30.0, -75.0, 160.0]) {
      test('matches a map turned $degrees°', () {
        const centre = LatLng(50, 10);
        final map = MapCamera(
          crs: const Epsg3857(),
          center: centre,
          zoom: 4,
          rotation: degrees,
          nonRotatedSize: const Size(400, 800),
        );
        final globe = GlobeCamera(
          lat: centre.latitude,
          lon: centre.longitude,
          radius: 300,
          disc: const Offset(200, 400),
          roll: globeRollForMap(degrees),
        );
        double angleOn(Offset Function(LatLng) at, LatLng to) {
          final d = at(to) - at(centre);
          return math.atan2(d.dy, d.dx);
        }

        for (final to in const [LatLng(50.5, 10), LatLng(50, 10.5)]) {
          final onMap = angleOn(map.latLngToScreenOffset, to);
          final onGlobe = angleOn((p) => project(globe, p.latitude, p.longitude)!, to);
          var diff = (onMap - onGlobe).abs() % (2 * math.pi);
          if (diff > math.pi) diff = 2 * math.pi - diff;
          expect(diff, lessThan(0.02), reason: 'towards $to');
        }
      });
    }
  });
}
