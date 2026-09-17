import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/home_page.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/widgets/home_map_backdrop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The pure pieces behind the reworked Home: what the trip card says, which
/// photo it shows, and how wide a destination card is on this screen.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => GoYo.dark = false);

  group('ExploreFocus.locateMe', () {
    test('asks Explore to show the traveller once, then is spent', () {
      final focus = ExploreFocus.instance;
      focus.locateMe();
      expect(focus.pendingLocate, isTrue);
      expect(focus.takeLocate(), isTrue);
      expect(focus.pendingLocate, isFalse);
      expect(focus.takeLocate(), isFalse);
    });
  });

  for (final dark in [false, true]) {
    testWidgets('${dark ? 'dark' : 'light'}: the map backdrop paints',
        (tester) async {
      GoYo.dark = dark;
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(
          dark: dark,
          systemBars:
              dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        ),
        home: const Scaffold(
          body: SizedBox(
            width: 412,
            height: 320,
            child: HomeMapBackdrop(),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.byType(CustomPaint), findsWidgets);
    });
  }

  group('tripCountdownLabel', () {
    final now = DateTime(2026, 9, 15, 20, 30);

    test('counts whole days, not hours', () {
      expect(tripCountdownLabel(DateTime(2026, 9, 15), null, now), 'Today');
      expect(tripCountdownLabel(DateTime(2026, 9, 16), null, now), 'Tomorrow');
      expect(tripCountdownLabel(DateTime(2026, 9, 20), null, now), 'In 5 days');
    });

    test('a trip already under way says so until its last day', () {
      expect(
          tripCountdownLabel(
              DateTime(2026, 9, 12), DateTime(2026, 9, 18), now),
          'Ongoing');
      expect(
          tripCountdownLabel(
              DateTime(2026, 9, 10), DateTime(2026, 9, 15), now),
          'Ongoing');
    });
  });

  group('tripRouteLabel', () {
    Map<String, dynamic> payload(String? start, String? end) => {
          if (start != null) 'start_location': {'name': start},
          if (end != null) 'end_location': {'name': end},
        };

    test('names both ends when the trip goes somewhere', () {
      expect(tripRouteLabel(payload('Edinburgh', 'Isle of Skye'), 'Scotland'),
          'Edinburgh → Isle of Skye');
    });

    test('a round trip names its place once', () {
      expect(tripRouteLabel(payload('Edinburgh', 'edinburgh '), 'Scotland'),
          'Edinburgh');
    });

    test('a long map name is cut to the place itself', () {
      expect(
          tripRouteLabel(const {}, 'City of Edinburgh, Alba / Scotland'),
          'City of Edinburgh');
      expect(
          tripRouteLabel(
              payload('Edinburgh Waverley, Princes Street', 'Portree, Skye'),
              'Scotland'),
          'Edinburgh Waverley → Portree');
    });

    test('the planner placeholder "Base" is not a place', () {
      expect(tripRouteLabel(payload('Base', 'Isle of Skye'), 'Edinburgh'),
          'Edinburgh → Isle of Skye');
      expect(tripRouteLabel(payload('Base', 'Base'), 'Edinburgh'), 'Edinburgh');
      expect(tripRouteLabel(const {}, 'Edinburgh'), 'Edinburgh');
    });
  });

  group('topSpotImage', () {
    PlaceModel place(int id, double rating, String? image) =>
        PlaceModel.fromJson({
          'id': id,
          'latitude': 55.0,
          'longitude': -3.0,
          'place_name': 'Spot $id',
          'image_url': image,
          'rating': rating,
        });

    Map<String, dynamic> spot(int id, {String? image}) => {
          'kind': 'spot',
          'place_id': id,
          'image_url': ?image,
        };

    test('the best-rated stop with a photo wins', () {
      final days = [
        {
          'legs': [
            {'kind': 'stay'},
            spot(1),
            {'kind': 'travel'},
            spot(2),
          ],
        },
        {
          'legs': [spot(3)],
        },
      ];
      final places = {
        1: place(1, 4.2, '/uploads/one.jpg'),
        2: place(2, 4.9, null), // best rated, but no photo
        3: place(3, 4.6, '/uploads/three.jpg'),
      };
      expect(topSpotImage(days, places), '/uploads/three.jpg');
    });

    test('ties go to the earlier stop', () {
      final days = [
        {
          'legs': [spot(1), spot(2)],
        },
      ];
      final places = {
        1: place(1, 4.5, '/uploads/first.jpg'),
        2: place(2, 4.5, '/uploads/second.jpg'),
      };
      expect(topSpotImage(days, places), '/uploads/first.jpg');
    });

    test("a v1 leg's own photo counts when the spot list lacks it", () {
      final days = [
        {
          'legs': [
            {'type': 'spot', 'place_id': 9, 'image_url': '/uploads/leg.jpg'},
          ],
        },
      ];
      expect(topSpotImage(days, const {}), '/uploads/leg.jpg');
    });

    test('nothing to show is null, not a guess', () {
      expect(topSpotImage(const [], const {}), isNull);
      expect(
          topSpotImage([
            {
              'legs': [spot(1)],
            },
          ], {1: place(1, 4.0, '')}),
          isNull);
    });
  });

  group('destinationCardWidth', () {
    test('a phone shows about two and a half cards', () {
      expect(destinationCardWidth(412), closeTo(139, 1));
    });

    test('a narrow phone never shrinks a card below 120', () {
      expect(destinationCardWidth(360), 120);
    });

    test('wider screens show more cards, capped at 200 wide', () {
      expect(destinationCardWidth(700), closeTo(178, 1));
      expect(destinationCardWidth(1024), 200);
    });
  });

  group('heroBannerHeight', () {
    test('every phone keeps the 180 dp hero', () {
      expect(heroBannerHeight(320), 180); // 360 dp phone
      expect(heroBannerHeight(371), 180); // 411 dp phone
      expect(heroBannerHeight(440), 180); // 480 dp, the widest phone
    });

    test('a wider column grows the photo instead of a strip of sky', () {
      expect(heroBannerHeight(560), 224); // 600 dp
      expect(heroBannerHeight(760), 304); // 800 dp
    });

    test('Home\'s capped column tops out at 320', () {
      expect(heroBannerHeight(800), 320);
      expect(heroBannerHeight(1667), 320);
    });
  });

  group('topDestinationsTitle', () {
    const spot = {'id': 1, 'title': 'Edinburgh Castle'};

    test('no destinations means no section at all', () {
      // QA B-03: production sends destinations: [], and every tester's Home
      // ended on a "Top Destinations" heading, a "See all" and the words "No
      // destinations available yet." -- a section with nothing in it.
      expect(topDestinationsTitle(const [], const {}), isNull);
      expect(
          topDestinationsTitle(
              const [], const {'source': 'auto', 'country': 'Scotland'}),
          isNull);
    });

    test('automatic destinations are named for their country', () {
      expect(
          topDestinationsTitle(
              const [spot], const {'source': 'auto', 'country': 'Scotland'}),
          'Top Places in Scotland');
    });

    test('a manual list, or no known country, is Top Destinations', () {
      expect(topDestinationsTitle(const [spot], const {'source': 'manual'}),
          'Top Destinations');
      expect(
          topDestinationsTitle(
              const [spot], const {'source': 'auto', 'country': ''}),
          'Top Destinations');
      expect(topDestinationsTitle(const [spot], const {}), 'Top Destinations');
    });
  });
}
