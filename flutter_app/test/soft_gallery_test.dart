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
}
