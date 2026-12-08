import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_app/services/earth_projection.dart';
import 'package:flutter_app/services/earth_tiles.dart';
import 'package:flutter_app/services/globe_assets.dart';
import 'package:flutter_app/widgets/earth_pins.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tiles that load when the test says, solid or failing, counted.
class _Source implements EarthTileSource {
  final calls = <String>[];
  final _pending = <String, Completer<ui.Image>>{};
  final made = <ui.Image>[];
  int worldInFlight = 0, mostWorldInFlight = 0;

  @override
  Future<ui.Image> tile(int z, int x, int y) {
    final k = '$z/$x/$y';
    calls.add(k);
    if (z == 2) {
      worldInFlight++;
      if (worldInFlight > mostWorldInFlight) mostWorldInFlight = worldInFlight;
    }
    final c = Completer<ui.Image>();
    _pending[k] = c;
    return c.future.whenComplete(() {
      if (z == 2) worldInFlight--;
    });
  }

  List<String> get pending => _pending.keys.toList();

  /// Lands every tile asked for so far, solid or failing.
  void landAll({bool fail = false, bool Function(String key)? only}) {
    for (final k in pending) {
      if (only != null && !only(k)) continue;
      final c = _pending.remove(k)!;
      if (fail) {
        c.completeError(Exception('offline'));
        continue;
      }
      final rec = ui.PictureRecorder();
      ui.Canvas(rec).drawRect(
        const ui.Rect.fromLTWH(0, 0, 256, 256),
        ui.Paint()..color = const Color(0xFF336699),
      );
      final image = rec.endRecording().toImageSync(256, 256);
      made.add(image);
      c.complete(image);
    }
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Lands tiles as they are asked for, until none are waiting.
Future<void> _land(
  _Source source, {
  bool fail = false,
  bool Function(String key)? only,
}) async {
  for (var i = 0; i < 200; i++) {
    await _settle();
    if (!source.pending.any((k) => only == null || only(k))) return;
    source.landAll(fail: fail, only: only);
  }
}

EarthCamera _floor({double lat = 50, double lon = 0}) => EarthCamera(
  lat: lat,
  lon: lon,
  zoom: kEarthBandTop,
  size: const Size(400, 800),
);

GlobeAssets _assets(
  _Source source, {
  List<String>? reports,
  Duration timeout = const Duration(seconds: 30),
}) => GlobeAssets(
  source: source,
  tiles: EarthTiles(
    source: source,
    retries: 1,
    retryDelay: const Duration(seconds: 30),
    composeInterval: const Duration(seconds: 30),
  ),
  onFailure: reports?.add ?? (_) {},
  timeout: timeout,
);

EarthPinArt _art() {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = const Color(0xFFFFFFFF),
  );
  return EarthPinArt(
    pins: {
      (saved: false, pending: false, dimmed: false): rec
          .endRecording()
          .toImageSync(4, 4),
    },
  );
}

void main() {
  testWidgets('warm asks for the floor\'s window and is ready with a picture', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      var notified = 0;
      assets.addListener(() => notified++);

      final a = assets.warm(_floor());
      final b = assets.warm(_floor());
      expect(assets.state, GlobeAssetState.loading);
      expect(assets.ready, isFalse);
      expect(assets.tiles.wanted, cameraWindow(_floor()));
      await _land(source);

      expect(await a, isTrue);
      expect(await b, isTrue);
      expect(assets.state, GlobeAssetState.ready);
      expect(assets.ready, isTrue);
      expect(assets.tiles.readyFor(cameraWindow(_floor())!), isTrue);
      expect(notified, greaterThan(0));
      assets.dispose();
    });
  });

  testWidgets('as the map moves, its new window is asked for', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      unawaited(assets.warm(_floor()));
      await _land(source);
      final moved = _floor(lat: -33, lon: 151);
      expect(await assets.warm(moved), isTrue, reason: 'still has a picture');
      expect(assets.tiles.wanted, cameraWindow(moved));
      assets.dispose();
    });
  });

  testWidgets('offline, it is ready with a sea picture once every tile has '
      'been tried', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final reports = <String>[];
      final assets = _assets(source, reports: reports);
      final warming = assets.warm(_floor());
      await _land(source, fail: true);
      expect(await warming, isTrue);
      expect(assets.ready, isTrue);
      expect(assets.failed, isFalse, reason: 'no connection is not a fault');
      expect(reports, isEmpty);
      assets.dispose();
    });
  });

  testWidgets('tiles slower than the timeout: it draws what it has', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = _Source();
      final reports = <String>[];
      final assets = _assets(
        source,
        reports: reports,
        timeout: const Duration(milliseconds: 40),
      );
      final warming = assets.warm(_floor());
      expect(await warming, isTrue);
      expect(assets.ready, isTrue);
      expect(assets.tiles.atlas, isNotNull);
      expect(assets.failed, isFalse);
      expect(reports, isEmpty);
      assets.dispose();
    });
  });

  testWidgets('once ready, the whole world at zoom 2 is fetched once, one '
      'tile at a time', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      unawaited(assets.warm(_floor()));
      await _settle();
      expect(source.calls.where((k) => k.startsWith('2/')), isEmpty,
          reason: 'the floor\'s own tiles come first');
      await _land(source);
      final world = source.calls.where((k) => k.startsWith('2/')).toSet();
      expect(world, {
        for (var x = 0; x < 4; x++)
          for (var y = 0; y < 4; y++) '2/$x/$y',
      });
      expect(source.mostWorldInFlight, 1);
      // Into the cache, not held: every picture handed out was let go.
      final worldImages = source.made.skip(source.made.length - 16);
      expect(worldImages.every((i) => i.debugDisposed), isTrue);

      assets.release();
      unawaited(assets.warm(_floor()));
      await _land(source);
      expect(
        source.calls.where((k) => k.startsWith('2/')).length,
        16,
        reason: 'fetched once',
      );
      assets.dispose();
    });
  });

  testWidgets('release lets the picture and the pin art go, and can warm '
      'again', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      unawaited(assets.warm(_floor()));
      await _land(source);
      final picture = assets.tiles.atlas!.image;
      final art = _art();
      assets.art = art;
      expect(assets.art, same(art));

      assets.release();

      expect(picture.debugDisposed, isTrue);
      expect(art.pins.values.single.debugDisposed, isTrue);
      expect(assets.art, isNull);
      expect(assets.tiles.atlas, isNull);
      expect(assets.state, GlobeAssetState.idle);
      expect(assets.ready, isFalse);

      final again = assets.warm(_floor());
      await _land(source);
      expect(await again, isTrue);
      assets.dispose();
    });
  });

  testWidgets('a release during a load answers false', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      final warming = assets.warm(_floor());
      await _settle();
      assets.release();
      source.landAll();
      await _settle();
      expect(await warming, isFalse);
      expect(assets.state, GlobeAssetState.idle);
      expect(assets.tiles.atlas, isNull);
      expect(source.made.every((i) => i.debugDisposed), isTrue);
      assets.dispose();
    });
  });

  testWidgets('fail() is final, reported once, and lets everything go', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = _Source();
      final reports = <String>[];
      final assets = _assets(source, reports: reports);
      unawaited(assets.warm(_floor()));
      await _land(source);
      final picture = assets.tiles.atlas!.image;
      final art = _art();
      assets.art = art;

      assets.fail('paint threw');
      assets.fail('paint threw again');

      expect(assets.failed, isTrue);
      expect(reports, ['paint threw']);
      expect(picture.debugDisposed, isTrue);
      expect(art.pins.values.single.debugDisposed, isTrue);
      expect(await assets.warm(_floor()), isFalse);
      expect(assets.tiles.wanted, isNull, reason: 'nothing more is fetched');
      assets.release();
      expect(assets.state, GlobeAssetState.failed);
      // Art drawn after the failure is not kept either.
      final late = _art();
      assets.art = late;
      expect(assets.art, isNull);
      expect(late.pins.values.single.debugDisposed, isTrue);
      assets.dispose();
    });
  });

  testWidgets('dispose lets everything go', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      final warming = assets.warm(_floor());
      await _land(source);
      await warming;
      final picture = assets.tiles.atlas!.image;
      final art = _art();
      assets.art = art;
      assets.dispose();
      expect(picture.debugDisposed, isTrue);
      expect(art.pins.values.single.debugDisposed, isTrue);
    });
  });

  testWidgets('ready for a view only once its picture holds all of it, '
      'every tile tried', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      final warming = assets.warm(_floor());
      expect(assets.readyFor(_floor()), isFalse);
      await _land(source);
      await warming;
      expect(assets.readyFor(_floor()), isTrue);
      // 2° east is 23 px at zoom 4: inside the tile kept spare round it.
      expect(assets.readyFor(_floor(lon: 2)), isTrue);
      final far = _floor(lat: -33, lon: 151);
      expect(assets.readyFor(far), isFalse, reason: 'a picture of elsewhere');
      unawaited(assets.warm(far));
      expect(assets.readyFor(far), isFalse, reason: 'tiles not tried yet');
      await _land(source);
      expect(assets.readyFor(far), isTrue);
      expect(assets.readyFor(_floor()), isFalse);
      assets.dispose();
    });
  });

  testWidgets('across the antimeridian the picture wraps', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      final warming = assets.warm(_floor(lat: -17, lon: 179));
      await _land(source);
      await warming;
      expect(assets.readyFor(_floor(lat: -17, lon: 179)), isTrue);
      expect(assets.readyFor(_floor(lat: -17, lon: -179.5)), isTrue);
      expect(assets.readyFor(_floor(lat: -17, lon: 150)), isFalse);
      assets.dispose();
    });
  });

  testWidgets('readyToDraw waits for the view\'s own picture', (tester) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source);
      unawaited(assets.warm(_floor()));
      await _land(source);
      final far = _floor(lat: -33, lon: 151);
      var answer = <bool>[];
      unawaited(assets.readyToDraw(far).then(answer.add));
      await _settle();
      expect(answer, isEmpty, reason: 'the picture on hand is of elsewhere');
      await _land(source);
      await _settle();
      expect(answer, [true]);

      answer = [];
      unawaited(assets.readyToDraw(_floor()).then(answer.add));
      await _settle();
      assets.release();
      await _settle();
      expect(answer, [false], reason: 'let go before it came');
      assets.dispose();
    });
  });

  testWidgets('readyToDraw draws what it has once the timeout passes', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = _Source();
      final assets = _assets(source, timeout: const Duration(milliseconds: 40));
      expect(await assets.readyToDraw(_floor()), isTrue);
      expect(assets.readyFor(_floor()), isFalse,
          reason: 'not every tile tried: the pinch still waits');
      assets.dispose();
    });
  });

  test('no globe texture or shader ships any more', () {
    // The surface is drawn from the map's own tiles (decision 1); the
    // satellite texture and the shader that sampled it are gone for good.
    expect(Directory('assets/globe').existsSync(), isFalse);
    expect(File('shaders/globe.frag').existsSync(), isFalse);
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('assets/globe/')));
    expect(pubspec, isNot(contains('globe.frag')));
  });
}
