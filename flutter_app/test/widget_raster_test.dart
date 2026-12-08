import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_app/widgets/widget_raster.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> _rgba(WidgetTester tester, ui.Image image) async {
  final bytes = await tester.runAsync(() async {
    final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return d!.buffer.asUint8List();
  });
  return bytes!;
}

List<int> _px(List<int> rgba, ui.Image image, int x, int y) {
  final i = (y * image.width + x) * 4;
  return rgba.sublist(i, i + 4);
}

/// An app whose one page hands back its context.
Future<BuildContext> _app(WidgetTester tester, {ThemeData? theme}) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    ),
  );
  return context;
}

void main() {
  testWidgets('draws a widget at the screen\'s pixel ratio, in its theme', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(400, 400);
    addTearDown(tester.view.reset);
    final context = await _app(
      tester,
      theme: ThemeData(
        colorScheme: const ColorScheme.light(primary: Color(0xFF00FF00)),
      ),
    );
    final image = rasterizeWidget(
      context,
      Builder(
        builder: (c) => Row(
          children: [
            Container(width: 10, height: 10, color: const Color(0xFFFF0000)),
            Container(
              width: 10,
              height: 10,
              color: Theme.of(c).colorScheme.primary,
            ),
          ],
        ),
      ),
      const Size(20, 10),
    );
    expect((image.width, image.height), (40, 20));
    final px = await _rgba(tester, image);
    expect(_px(px, image, 5, 10), [255, 0, 0, 255]);
    expect(_px(px, image, 35, 10), [0, 255, 0, 255]);
    image.dispose();
  });

  testWidgets('a widget smaller than the size is centred, the rest clear', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final context = await _app(tester);
    final image = rasterizeWidget(
      context,
      Center(
        child: Container(width: 4, height: 4, color: const Color(0xFF0000FF)),
      ),
      const Size(20, 20),
    );
    final px = await _rgba(tester, image);
    expect(_px(px, image, 10, 10), [0, 0, 255, 255]);
    expect(_px(px, image, 1, 1)[3], 0);
    image.dispose();
  });

  testWidgets('an image already in the cache is drawn', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final context = await _app(tester);
    final png = await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 4, 4),
        Paint()..color = const Color(0xFFFF00FF),
      );
      final img = rec.endRecording().toImageSync(4, 4);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data!.buffer.asUint8List();
    });
    final provider = MemoryImage(png!);
    await tester.runAsync(() => precacheImage(provider, context));
    final image = rasterizeWidget(
      context,
      Image(image: provider, width: 10, height: 10, fit: BoxFit.fill),
      const Size(10, 10),
    );
    final px = await _rgba(tester, image);
    expect(_px(px, image, 5, 5), [255, 0, 255, 255]);
    image.dispose();
  });

  testWidgets('drawing after a frame leaves the page as it was', (
    tester,
  ) async {
    final context = await _app(tester);
    ui.Image? image;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      image = rasterizeWidget(
        context,
        const ColoredBox(color: Color(0xFF123456)),
        const Size(8, 8),
      );
    });
    await tester.pump();
    expect(image, isNotNull);
    expect(tester.takeException(), isNull);
    // The app's own tree still builds and lays out.
    await tester.pumpWidget(const MaterialApp(home: Text('still here')));
    expect(find.text('still here'), findsOneWidget);
    image!.dispose();
  });
}
