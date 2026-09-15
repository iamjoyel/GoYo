import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/dev/soft_gallery_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The gallery puts every component in every state on one page, so rendering
/// it whole at a phone's width is a cheap overflow check for all of them.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => GoYo.dark = false);

  for (final dark in [false, true]) {
    testWidgets('${dark ? 'dark' : 'light'}: the whole gallery lays out at '
        'phone width', (tester) async {
      // Tall enough that the ListView builds every section at once.
      tester.view.physicalSize = const Size(392, 9000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      GoYo.dark = dark;
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(
          dark: dark,
          systemBars: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        ),
        home: const SoftGalleryPage(),
      ));
      // Not pumpAndSettle: the gallery shows a busy spinner on purpose, and a
      // spinner never settles.
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(find.text('Over the map'), findsOneWidget);
    });
  }

  testWidgets('large text and reduced motion: nothing overflows, presses still '
      'show', (tester) async {
    // The accessibility settings a traveller actually turns on: bigger text
    // (1.3x) and animations off. Every component is on the gallery page, so
    // one render catches a chip or button that clips its own label.
    tester.view.physicalSize = const Size(392, 9000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.3),
            disableAnimations: true,
          ),
          child: const SoftGalleryPage(),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    // With animations off a press is still visible — as depth, not scale.
    final save = find.text('Save');
    final gesture = await tester.startGesture(tester.getCenter(save));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(AnimatedScale), findsNothing,
        reason: 'no scale under reduced motion');
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
