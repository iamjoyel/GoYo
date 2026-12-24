import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/trips/shared_trip.dart';
import 'package:flutter_app/trips/trip_card.dart';
import 'package:flutter_app/trips/trip_outside.dart';
import 'package:flutter_app/widgets/widget_raster.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'fake_trip.dart';

/// The picture of a trip that goes with a link to it.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<BuildContext> page(WidgetTester tester, {double text = 1}) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
            textScaler: TextScaler.linear(text), devicePixelRatio: 2),
        child: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }),
      ),
    ));
    return context;
  }

  SharedTripCard trip({String title = 'Skye in spring'}) =>
      SharedTripCard.fromJson({...tripCard(mine: true), 'title': title})!;

  testWidgets('it is a picture of the card, sized for a chat', (tester) async {
    final context = await page(tester);
    final (w, h, png) = (await tester.runAsync(() async {
      final bytes = (await tripPicture(context, trip()))!;
      final image =
          (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;
      return (image.width, image.height, bytes);
    }))!;
    expect((w, h), (720, 600));
    expect(png.length, lessThan(1500000));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the phone\'s text size and the longest title change nothing',
      (tester) async {
    Future<Uint8List> at(double text) async {
      final context = await page(tester, text: text);
      return (await tester.runAsync(
          () => tripPicture(context, trip(title: 'A ' * 40))))!;
    }

    final usual = await at(1);
    expect(await at(3), usual);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the photo fills the top of it', (tester) async {
    final context = await page(tester);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawPaint(Paint()..color = const Color(0xFF00FF00));
    final photo = recorder.endRecording().toImageSync(80, 20);
    addTearDown(photo.dispose);
    final image = rasterizeWidget(
        context,
        SizedBox(
          width: 360,
          height: 300,
          child: TripCard.picture(
              trip: trip(), cover: RawImage(image: photo, fit: BoxFit.cover)),
        ),
        const Size(360, 300));
    addTearDown(image.dispose);
    final rgba = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
    Color at(int x, int y) {
      final i = (y * image.width + x) * 4;
      return Color.fromARGB(rgba.getUint8(i + 3), rgba.getUint8(i),
          rgba.getUint8(i + 1), rgba.getUint8(i + 2));
    }

    expect(at(360, 40), const Color(0xFF00FF00));
    expect(at(40, 200), const Color(0xFF00FF00));
    expect(at(700, 580), GoYo.card);
  });
}
