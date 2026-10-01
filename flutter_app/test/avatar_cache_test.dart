import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/avatar_cache.dart';

/// The signed-in avatar is painted by three widgets that each build their own
/// bare `NetworkImage(thumbUrl)`, and one of them sits inside the hash-locked
/// nav bar. AvatarCache gives all three a disk cache without touching them by
/// seeding the shared ImageCache under that same key — so these tests pump a
/// plain `Image.network(thumb)` and check that it paints from what `warm()`
/// put there, never from the network.
void main() {
  final cache = AvatarCache.instance;
  final realReadDisk = cache.readDisk;
  final realDownload = cache.download;

  late List<String> diskReads;
  late List<String> downloads;

  final thumb =
      ApiConfig.mediaUrl('/uploads/abc.jpg', variant: ImageVariant.thumb)!;
  final full = ApiConfig.mediaUrl('/uploads/abc.jpg')!;

  /// A real PNG, so the decode path is the one the app runs.
  Future<Uint8List> png(int width, int height) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xFF3AA7A0),
    );
    final image = await recorder.endRecording().toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  /// Serves [disk] from the disk seam and [net] from the download seam,
  /// recording every call; a URL missing from [net] fails like a 404.
  void serve({
    Map<String, Uint8List> disk = const {},
    Map<String, Uint8List> net = const {},
  }) {
    cache.readDisk = (url) async {
      diskReads.add(url);
      return disk[url];
    };
    cache.download = (url) async {
      downloads.add(url);
      final bytes = net[url];
      if (bytes == null) throw Exception('404 $url');
      return bytes;
    };
  }

  /// Waits for whatever is cached under `NetworkImage(url)` to load or fail.
  Future<ImageInfo> settle(String url) {
    final done = Completer<ImageInfo>();
    final stream = NetworkImage(url).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (!done.isCompleted) done.complete(info);
      stream.removeListener(listener);
    }, onError: (error, stack) {
      if (!done.isCompleted) done.completeError(error, stack);
      stream.removeListener(listener);
    });
    stream.addListener(listener);
    return done.future;
  }

  ui.Image? painted(WidgetTester tester) =>
      tester.widget<RawImage>(find.byType(RawImage)).image;

  setUp(() {
    diskReads = [];
    downloads = [];
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  tearDown(() {
    cache.readDisk = realReadDisk;
    cache.download = realDownload;
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  testWidgets('a disk thumb paints Image.network with no download',
      (tester) async {
    await tester.runAsync(() async {
      serve(disk: {thumb: await png(1, 1)});

      cache.warm('/uploads/abc.jpg');
      // Seeded synchronously, so a widget built in the same frame finds it.
      expect(imageCache.containsKey(NetworkImage(thumb)), isTrue);

      await tester.pumpWidget(Image.network(thumb));
      (await settle(thumb)).dispose();
      await tester.pump();
    });

    expect(painted(tester), isNotNull);
    // A small image is not blown up to the 320 px cap.
    expect(painted(tester)!.width, 1);
    expect(diskReads, [thumb]);
    expect(downloads, isEmpty);
  });

  testWidgets('no thumb anywhere: the full image is downloaded instead',
      (tester) async {
    // A GIF, or an upload from before variants existed: `_th.webp` 404s, and
    // the locked nav bar has no fallback of its own.
    await tester.runAsync(() async {
      serve(net: {full: await png(1, 1)});

      cache.warm('/uploads/abc.jpg');
      await tester.pumpWidget(Image.network(thumb));
      (await settle(thumb)).dispose();
      await tester.pump();
    });

    expect(painted(tester), isNotNull);
    expect(diskReads, [thumb, full]);
    expect(downloads, [thumb, full]);
  });

  testWidgets('a full copy on disk beats any network call', (tester) async {
    await tester.runAsync(() async {
      serve(disk: {full: await png(1, 1)});

      cache.warm('/uploads/abc.jpg');
      await tester.pumpWidget(Image.network(thumb));
      (await settle(thumb)).dispose();
      await tester.pump();
    });

    expect(painted(tester), isNotNull);
    expect(diskReads, [thumb, full]);
    expect(downloads, isEmpty);
  });

  testWidgets('the decode is capped at 320 px wide, aspect kept',
      (tester) async {
    late ImageInfo info;
    await tester.runAsync(() async {
      serve(disk: {thumb: await png(640, 480)});

      cache.warm('/uploads/abc.jpg');
      info = await settle(thumb);
    });

    expect(info.image.width, 320);
    expect(info.image.height, 240);
    info.dispose();
  });

  testWidgets('everything fails: listeners get the error, the key is evicted',
      (tester) async {
    Object? error;
    await tester.runAsync(() async {
      serve();

      cache.warm('/uploads/abc.jpg');
      try {
        await settle(thumb);
      } catch (e) {
        error = e;
      }
      // Eviction is scheduled, as NetworkImage does it, so the cache has
      // had the chance to track the key first.
      await Future<void>.delayed(Duration.zero);
    });

    expect(error, isNotNull);
    expect(downloads, [thumb, full]);
    // Gone, so the next warm() or build tries again instead of replaying the
    // failure for the rest of the session.
    expect(imageCache.containsKey(NetworkImage(thumb)), isFalse);
  });

  testWidgets('a failure with no widget listening yet is not an app error',
      (tester) async {
    // warm() runs before the first build. An unhandled image error goes to
    // FlutterError.onError, which main.dart files in telemetry — so every
    // offline cold start would report one for the grey head the nav bar
    // already shows. The test binding fails the test on such a report.
    await tester.runAsync(() async {
      serve();

      cache.warm('/uploads/abc.jpg');
      for (var i = 0;
          i < 50 && imageCache.containsKey(NetworkImage(thumb));
          i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });

    expect(downloads, [thumb, full]);
    expect(imageCache.containsKey(NetworkImage(thumb)), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing, blank or keyless path seeds nothing',
      (tester) async {
    serve();

    cache.warm(null);
    cache.warm('');
    cache.warm('   ');
    // Canonicalises to "/uploads/", which names no file: mediaUrl has no URL
    // for it. warm() runs on every tab switch, so this must not throw.
    cache.warm('/uploads/');
    cache.warm('${ApiConfig.baseUrl}/uploads/');

    expect(imageCache.pendingImageCount, 0);
    expect(imageCache.liveImageCount, 0);
    expect(imageCache.currentSize, 0);
    expect(diskReads, isEmpty);
    expect(downloads, isEmpty);
  });

  testWidgets('a Google avatar is keyed by its own URL, tried once per source',
      (tester) async {
    const google = 'https://lh3.googleusercontent.com/a/x=s96-c';
    await tester.runAsync(() async {
      serve(net: {google: await png(1, 1)});

      cache.warm(google);
      expect(imageCache.containsKey(const NetworkImage(google)), isTrue);
      (await settle(google)).dispose();
    });

    // A provider URL has no variants: thumb and full are the same request.
    expect(diskReads, [google]);
    expect(downloads, [google]);
  });

  testWidgets('an API-host absolute path warms the relative path key',
      (tester) async {
    await tester.runAsync(() async {
      serve(disk: {thumb: await png(1, 1)});

      cache.warm('${ApiConfig.baseUrl}/uploads/abc.jpg');
      expect(imageCache.containsKey(NetworkImage(thumb)), isTrue);
      (await settle(thumb)).dispose();
    });

    expect(downloads, isEmpty);
  });
}
