import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// Home's hero at the largest text sizes (QA A-10). Its height was the photo's
/// fixed height, so at 200 % the title grew up past the top of the card and
/// was clipped to its last word.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  const title = 'Discover Your Next Adventure';
  const width = 320.0; // a 360 dp phone inside Home's gutters

  Future<void> pumpHero(WidgetTester tester, double textScale) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 640),
          textScaler: TextScaler.linear(textScale),
        ),
        child: const Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: HomeHeroBanner(
                title: title,
                subtitle: 'Hand-picked places near you',
                imageUrl: '',
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('at normal text the hero is exactly as tall as before',
      (tester) async {
    await pumpHero(tester, 1.0);

    final card = tester.getRect(find.byType(HomeHeroBanner));
    expect(card.height, heroBannerHeight(width));
    expect(card.width, width);
    // The words where they always were: 18 dp in, 16 dp up from the bottom.
    expect(tester.getRect(find.text(title)).left, card.left + 18);
    expect(tester.getRect(find.text('Explore now')).bottom,
        lessThanOrEqualTo(card.bottom - 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 200 % text the title is inside the card, which grows',
      (tester) async {
    await pumpHero(tester, 2.0);

    final card = tester.getRect(find.byType(HomeHeroBanner));
    final heading = tester.getRect(find.text(title));
    expect(heading.top, greaterThanOrEqualTo(card.top),
        reason: 'the first line of the title was clipped off the top');
    expect(card.height, greaterThan(heroBannerHeight(width)));
    expect(tester.takeException(), isNull);
  });
}
