import 'dart:io';

import 'package:flutter_app/services/place_clusters.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// How Explore hands over to the globe and back. The globe's own pieces have
/// their own tests; this pins the lines in explore_page.dart that connect
/// them, none of which another test would miss.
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
    // Past the parameters first: a `{required ...}` there is not the body.
    var params = s.indexOf('(', open);
    for (var depth = 0; params < s.length; params++) {
      if (s[params] == '(') depth++;
      if (s[params] == ')' && --depth == 0) break;
    }
    var depth = 0;
    for (var i = s.indexOf('{', params); i < s.length; i++) {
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

    test('its credit follows the list, as the clip on the map does', () {
      final globe = s.substring(s.indexOf('GlobeView('));
      final args = globe.substring(0, globe.indexOf('restBottom:'));
      expect(args, contains('listCover: _sheetCover'));
      expect(s, contains('SheetCover(_sheetController, _slideAnimation)'));
    });

    test('the status bar turns light only where space shows behind it', () {
      final region = s.substring(s.indexOf('AnnotatedRegion<'));
      expect(region.substring(0, 200), contains('_globeLightBar'));
      final changed = body('void _onGlobeChanged(');
      expect(changed, contains('showsSpaceAlong('));
      expect(changed, contains('_statusBarHeight / 2'));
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

    test('every programmatic move while the surface is up flies it there',
        () {
      final e = body('void _onMapEvent(');
      expect(e, contains('MapEventWithMove'));
      expect(e, contains('MapEventSource.mapController'));
      expect(e, contains('_movingMapForGlobe'), reason: 'not its own moves');
      expect(e, contains('_flyGlobeTo('));
      expect(body('void _flyGlobeTo('), contains('_globe.flyTo('));
      expect(s, contains('onMapEvent: _onMapEvent,'));
    });

    test('a move of the map while handing back ends the surface at once', () {
      final e = body('void _onMapEvent(');
      expect(e, contains('GlobePhase.leaving'));
      expect(e, contains('_dropHandBack()'));
      expect(body('void _dropHandBack('), contains('_globe.hide()'));
    });

    test('off screen mid hand-back, it finishes at once', () {
      expect(body('void didUpdateWidget(ExplorePage'),
          contains('_finishHandBack()'));
    });

    test('dispose frees the map\'s last stretch', () {
      expect(body('void dispose()'), contains('_mapTween.dispose()'));
    });
  });

  group('one Earth, handed over', () {
    test('the old hand-over is gone', () {
      for (final old in [
        'beginEnter',
        'setEnterProgress',
        'settleEnter',
        'cancelEnter',
        'beginLeave',
        'globeRollForMap',
        'exitZoom',
        '_leaveGlobe',
        'HandoverEnd',
        'onExitRequested',
      ]) {
        expect(s, isNot(contains(old)), reason: old);
      }
    });

    test('the controller tells Explore when the surface reaches the floor',
        () {
      expect(s,
          contains('GlobeController(vsync: this, onFloor: _onGlobeFloor)'));
    });

    test('the pinch takes over only where the surface can draw the map',
        () {
      final m = body('void _onMapPointerMove(');
      final ready = m.indexOf('_globeAssets.readyFor(_floorCamera())');
      final take = m.indexOf('_globe.takeOver(');
      expect(ready, isNonNegative);
      expect(take, greaterThan(ready));
      expect(m, contains('bearing: camera.rotation'),
          reason: 'turned as the map is turned');
      expect(m, contains('_globe.pinchTo('));
    });

    test('the pinch is read where the surface is drawn', () {
      expect(body('void _onMapPointerDown('), contains('e.localPosition'));
      final m = body('void _onMapPointerMove(');
      expect(m, contains('e.localPosition'));
      expect(m, contains('time: e.timeStamp'), reason: 'the speed at the lift');
      expect(m, contains('_pinch.zoom'));
      expect(m, contains('_pinch.focal'));
    });

    test('a surface gone from under the pinch no longer follows it', () {
      expect(body('void _onMapPointerMove('),
          contains('if (_pinchDrives && _globe.phase != GlobePhase.shown) '
              '_pinchDrives = false;'));
    });

    test('opening back past the floor is the map\'s own pinch again', () {
      final m = body('void _onMapPointerMove(');
      expect(m, contains('zoom > GlobeConfig.floorZoom'));
      expect(m, contains('_onGlobeFloor('));
    });

    test('letting go settles in the direction of motion', () {
      final e = body('void _endPinch(PinchEnd');
      expect(e, contains('_globe.settle(zoomVelocity:'));
      expect(e, contains('end.cancelled'));
    });

    test('at the floor the map is put exactly where the surface is', () {
      final f = body('void _onGlobeFloor(');
      final watch = f.indexOf('_mapTiles.start()');
      final move = f.indexOf('_moveMapForGlobe(');
      final back = f.indexOf('_globe.handBack()');
      expect(watch, isNonNegative);
      expect(move, greaterThan(watch),
          reason: 'the tiles the move asks for are the ones watched');
      expect(back, greaterThan(move),
          reason: 'the map is in place before it is uncovered');
      expect(f, contains('camera.bearing'));
      final m = body('void _moveMapForGlobe(');
      expect(m, contains('_movingMapForGlobe = true'));
      expect(m, contains('moveAndRotate('));
      expect(m, contains('finally'));
    });

    test('the surface leaves only once the map\'s tiles are on screen', () {
      final f = body('void _onGlobeFloor(');
      expect(f, contains('_mapTiles.readyFor(_mapController.camera)'));
      expect(f, contains('_handBackTimeout'));
      expect(f, contains('_finishHandBack()'));
      expect(body('void _finishHandBack('), contains('_globe.hide()'));
      expect(s, contains('tileBuilder: _mapTiles.build,'));
    });

    test('after a flight the map goes on to where code wanted it', () {
      expect(body('void _onGlobeFloor('),
          contains('flight ? _flightTarget : null'));
      expect(body('void _finishHandBack('), contains('_mapGoOn('));
    });

    test('− at the floor waits until the surface can draw, then curls', () {
      final b = body('Future<void> _enterGlobeByButton(');
      final wait = b.indexOf('_globeAssets.readyToDraw(');
      final enter = b.indexOf('_globe.enterAnimated(');
      expect(wait, isNonNegative);
      expect(enter, greaterThan(wait));
      expect(b, contains('bearing: camera.rotation'));
    });

    test('a cluster fit that moves nothing still flies the surface', () {
      final c = body('void _flyToCluster(');
      expect(c, contains('_flights'));
      expect(c, contains('_flyGlobeTo('));
    });

    test('a pinch held past the floor is not a long press on the map', () {
      // Fingers that close a little and hold still never win the map's
      // pinch, so its long press fired under the surface: a toast, and the
      // place under the fingers sent off to be named.
      final b = body('Future<void> _handleMapLongPress(');
      final guard = b.indexOf('_pinch.engaged');
      expect(guard, isNonNegative);
      expect(b, contains('_globe.phase != GlobePhase.hidden'));
      expect(b.indexOf('_showSnack('), greaterThan(guard));
    });

    test('at the floor the map and the surface draw one level of one index',
        () {
      // The map picks its level from the camera, which stops at the floor;
      // the surface takes the floor's level of the same pair.
      expect(kClusterFloor, GlobeConfig.floorZoom);
      expect(body('void _onCameraChanged('),
          contains('PlaceClusterIndex.levelFor('));
      final g = body('List<EarthPin> _globePins(');
      expect(g, contains('_clusters.current'));
      expect(g, contains('nodesAt(kClusterFloor)'));
      // The surface still leaves out a pin hidden under its like.
      expect(source('lib/widgets/earth_pins.dart'),
          contains('topmostPins(drawn,'));
    });

    test('clusters built on another isolate reach the surface too', () {
      // The surface's pins are read in the page's build, which the marker
      // layer's notifier never runs: a big list landing has to build the
      // page while the surface is up, or it keeps the old filters.
      final start = s.indexOf('ClusterBuilder(onReady:');
      expect(start, isNonNegative);
      final ready = s.substring(start, s.indexOf('});', start));
      expect(ready, contains('_clustersReady.value++'));
      expect(ready, contains('if (_globeVisible && mounted) setState('));
    });
  });
}
