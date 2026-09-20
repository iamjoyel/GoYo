import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// Home's hero at the largest text sizes (QA A-10). Its height was the photo's
/// fixed height, so at 200 % the title grew up past the top of the card and
/// was clipped to its last word.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  const title = 'Discover Your Next Adventure';
  const width = 320.0; // a 360 dp phone inside Home's gutters

  Future<void> pumpHero(
    WidgetTester tester,
    double textScale, {
    String heroTitle = title,
    String subtitle = 'Hand-picked places near you',
    double cardWidth = width,
  }) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: MediaQuery(
        data: MediaQueryData(
          // The hero sizes itself from the screen's width, so the screen is
          // the card plus Home's gutters.
          size: Size(cardWidth + GoYoSpace.xl * 2, 640),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: cardWidth,
              child: HomeHeroBanner(
                title: heroTitle,
                subtitle: subtitle,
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
    final pill = tester.getRect(find
        .ancestor(of: find.text('Explore now'), matching: find.byType(Container))
        .first);
    expect(pill.bottom, card.bottom - 16,
        reason: 'the block stays bottom-aligned');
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

  testWidgets('scaled-up text gets the lines it needs', (tester) async {
    await pumpHero(tester, 1.0);
    expect(tester.widget<Text>(find.text(title)).maxLines, 2);

    await pumpHero(tester, 2.0);

    expect(tester.widget<Text>(find.text(title)).maxLines, 4,
        reason: 'two lines at twice the size is the same half-title again');
  });

  testWidgets('a long title grows the card instead of being cut',
      (tester) async {
    const long = 'Discover Your Next Adventure Across the Highlands and Isles';
    await pumpHero(tester, 1.0, heroTitle: long);

    final card = tester.getRect(find.byType(HomeHeroBanner));
    expect(tester.getRect(find.text(long)).top, greaterThanOrEqualTo(card.top));
    expect(tester.takeException(), isNull);
  });

  testWidgets('no subtitle still leaves a card of the usual height',
      (tester) async {
    await pumpHero(tester, 1.0, subtitle: '');

    expect(find.text('Hand-picked places near you'), findsNothing);
    expect(tester.getSize(find.byType(HomeHeroBanner)).height,
        heroBannerHeight(width));
    expect(tester.takeException(), isNull);
  });

  testWidgets('on a tablet column the photo is taller and still covered',
      (tester) async {
    const tablet = 800.0; // Home's 840 dp column inside its gutters
    await pumpHero(tester, 1.0, cardWidth: tablet);

    final card = tester.getRect(find.byType(HomeHeroBanner));
    expect(card.height, heroBannerHeight(tablet));
    expect(card.height, 320);
    // The photo layer fills the card, whatever the text does.
    expect(tester.getSize(find.byType(PlaceImage)).height, card.height);
  });
}
