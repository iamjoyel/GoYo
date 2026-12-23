// The map's pins are pictures: a shared frame, and the place's photo on it.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/widgets/earth_pins.dart' show kPinBox;
import 'package:flutter_app/widgets/pin_picture.dart';
import 'package:flutter_test/flutter_test.dart';

const PinLook plain = (saved: false, pending: false);
const photoPath = '/uploads/castle.jpg';

/// A navy disc where the map's pin has its head, and nothing else.
Widget navyDisc(PinLook look) => const Align(
  alignment: Alignment.topCenter,
  child: SizedBox.square(
    dimension: 38,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Color(0xFF000080),
        shape: BoxShape.circle,
      ),
    ),
  ),
);

void main() {
  late PinFrames frames;
  setUp(() => frames = PinFrames(navyDisc));

  final shot = GlobalKey();

  Future<void> show(
    WidgetTester tester, {
    String? photo,
    bool dimmed = false,
    Animation<double>? fade,
    VoidCallback? onTap,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: shot,
            child: SizedBox.fromSize(
              size: kPinBox,
              child: Builder(
                builder: (context) {
                  frames.ensure(context);
                  return GestureDetector(
                    onTap: onTap,
                    child: PinPicture(
                      frames: frames,
                      look: plain,
                      photo: photo,
                      dimmed: dimmed,
                      fade: fade,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The pixel at [at] in the pin's box: red, green, blue, alpha.
  Future<List<int>> pixel(WidgetTester tester, Offset at) async {
    final boundary =
        shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData();
      image.dispose();
      return data!;
    });
    final i = (at.dy.toInt() * kPinBox.width.toInt() + at.dx.toInt()) * 4;
    return [for (var k = 0; k < 4; k++) bytes!.getUint8(i + k)];
  }

  /// What the pin asks the image cache for.
  Future<Object> keyOf(ImageVariant size) => ResizeImage(
    CachedNetworkImageProvider(
      ApiConfig.mediaUrl(photoPath, variant: size)!,
      maxWidth: 320,
    ),
    width: 200,
  ).obtainKey(ImageConfiguration.empty);

  /// Puts a red photo, [width] by [height], where the pin looks for it.
  Future<void> haveRedPhoto(
    WidgetTester tester,
    int width,
    int height, {
    ImageVariant size = ImageVariant.thumb,
  }) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(const Color(0xFFFF0000), BlendMode.src);
    final image = (await tester.runAsync(
      () => recorder.endRecording().toImage(width, height),
    ))!;
    imageCache.putIfAbsent(
      await keyOf(size),
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image)),
      ),
    );
    addTearDown(imageCache.clear);
  }

  testWidgets('with no photo it is the frame', (tester) async {
    await show(tester);
    expect(await pixel(tester, kPinHead), [0, 0, 128, 255]);
    // Outside the disc the map shows.
    expect((await pixel(tester, const Offset(2, 50)))[3], 0);
  });

  for (final (w, h) in [(200, 133), (200, 300), (200, 200)]) {
    testWidgets('a $w by $h photo fills the head, with the frame round it', (
      tester,
    ) async {
      await haveRedPhoto(tester, w, h);
      await show(tester, photo: photoPath);
      for (final d in [
        Offset.zero,
        const Offset(0, -15),
        const Offset(0, 14),
        const Offset(-15, 0),
        const Offset(14, 0),
      ]) {
        expect(await pixel(tester, kPinHead + d), [255, 0, 0, 255]);
      }
      expect(await pixel(tester, const Offset(5, 19)), [0, 0, 128, 255]);
    });
  }

  testWidgets('dimmed or part-way in, the disc never shows through the '
      'photo', (tester) async {
    await haveRedPhoto(tester, 200, 133);
    await show(tester, photo: photoPath, dimmed: true);
    final dim = await pixel(tester, kPinHead);
    expect(dim[2], 0, reason: 'no navy under the red');
    expect(dim[3], closeTo(255 * 0.3, 2));

    final half = AlwaysStoppedAnimation(0.5);
    await show(tester, photo: photoPath, fade: half);
    final part = await pixel(tester, kPinHead);
    expect(part[2], 0);
    expect(part[3], closeTo(128, 2));

    await show(tester, fade: const AlwaysStoppedAnimation(0));
    expect((await pixel(tester, kPinHead))[3], 0);
  });

  testWidgets('a finger lands on the head and the tail, not beside them', (
    tester,
  ) async {
    var taps = 0;
    await show(tester, onTap: () => taps++);
    final box = tester.getTopLeft(find.byType(PinPicture));
    await tester.tapAt(box + const Offset(23, 2));
    await tester.tapAt(box + const Offset(23, 43));
    expect(taps, 2);
    await tester.tapAt(box + const Offset(3, 44));
    await tester.tapAt(box + const Offset(23, 52));
    expect(taps, 2);
  });

  testWidgets('a photo with no small size, as a GIF has none, shows its '
      'original', (tester) async {
    await haveRedPhoto(tester, 200, 133, size: ImageVariant.full);
    final missing = Completer<ImageInfo>();
    imageCache.putIfAbsent(
      await keyOf(ImageVariant.thumb),
      () => OneFrameImageStreamCompleter(missing.future),
    );
    await show(tester, photo: photoPath);
    expect(await pixel(tester, kPinHead), [0, 0, 128, 255]);

    missing.completeError('404');
    await tester.pumpAndSettle();
    expect(await pixel(tester, kPinHead), [255, 0, 0, 255]);
    expect(tester.takeException(), isNull);
  });
}
