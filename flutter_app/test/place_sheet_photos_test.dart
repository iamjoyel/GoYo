import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A traveller's own visit photos on the spot card (owner request,
/// 2026-11-22): each can be replaced or deleted from a popover, only theirs
/// offer it, the add button goes once they hold three, and a replace that
/// fails leaves the old photo where it was.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const placeId = 7;
  final spot = PlaceModel(
      id: placeId, latitude: 55.95, longitude: -3.19, placeName: 'Calton Hill');

  Map<String, dynamic> photo(int id, {required bool mine, String? url}) => {
        'id': id,
        'image_url': url ?? '/uploads/p$id.jpg',
        'user_email': mine ? 'ada@example.com' : null,
        'mine': mine,
      };

  // The page the card opens over, as the real hosts hold it: their messages
  // go to its ScaffoldMessenger.
  late BuildContext host;
  void hostSnack(String m) =>
      ScaffoldMessenger.of(host).showSnackBar(SnackBar(content: Text(m)));

  PlaceSheetDeps deps({
    required List<List<Map<String, dynamic>>?> fetches,
    Future<String?> Function(int placeId, int photoId)? replacePhoto,
    Future<bool> Function(int placeId, int photoId)? deletePhoto,
    List<String>? snacks,
    void Function(String message)? showSnack,
  }) {
    var call = 0;
    return PlaceSheetDeps(
      userEmail: 'ada@example.com',
      savedPlaceIds: <int>{},
      completedPlaceIds: <int>{placeId},
      userRatings: <int, double>{},
      userLevel: () => 1,
      // Each fetch takes the next answer; the last one repeats.
      fetchPhotos: (_) async =>
          fetches[call < fetches.length ? call++ : fetches.length - 1],
      uploadPhoto: (_) async => false,
      replacePhoto: replacePhoto ?? (_, _) async => null,
      deletePhoto: deletePhoto ?? (_, _) async => false,
      ratePlace: (_, _) async => null,
      claimVisit: (_) async => null,
      toggleSave: (_, _) async {},
      showSnack: showSnack ?? (m) => snacks?.add(m),
      fetchHours: (_) async => null,
    );
  }

  Future<void> open(WidgetTester tester, PlaceSheetDeps d,
      {Size physical = const Size(1080, 2340), double ratio = 2.625}) async {
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = ratio;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    showPlaceSheet(host, spot, d);
    await tester.pumpAndSettle();
  }

  Finder tile(int id) => find.byKey(ValueKey('visit-photo-$id'));

  String? shownPath(WidgetTester tester, int id) => tester
      .widget<PlaceImage>(
          find.descendant(of: tile(id), matching: find.byType(PlaceImage)))
      .path;

  Future<void> pressAndHold(WidgetTester tester, int id) async {
    await tester.ensureVisible(tile(id));
    await tester.longPress(tile(id));
    await tester.pumpAndSettle();
  }

  testWidgets('only your own photos offer Replace and Delete', (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true), photo(2, mine: false)],
    ]));

    expect(find.descendant(of: tile(1), matching: find.byIcon(Icons.edit_rounded)),
        findsOneWidget);
    expect(find.descendant(of: tile(2), matching: find.byIcon(Icons.edit_rounded)),
        findsNothing);

    await pressAndHold(tester, 2);
    expect(find.text('Replace photo'), findsNothing);
    expect(find.text('Delete photo'), findsNothing);

    await pressAndHold(tester, 1);
    expect(find.text('Replace photo'), findsOneWidget);
    expect(find.text('Delete photo'), findsOneWidget);
  });

  testWidgets('a tap on your own photo opens the same popover', (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true)],
    ]));
    await tester.ensureVisible(tile(1));
    await tester.tap(tile(1));
    await tester.pumpAndSettle();
    expect(find.text('Replace photo'), findsOneWidget);
  });

  testWidgets('the add button goes at three of your own, and says why',
      (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true), photo(2, mine: true), photo(9, mine: false)],
    ]));
    expect(find.byIcon(Icons.add_a_photo_rounded), findsOneWidget);
    expect(find.textContaining('2 of 3'), findsOneWidget);
    Navigator.of(tester.element(tile(1))).pop();
    await tester.pumpAndSettle();

    await open(tester, deps(fetches: [
      [
        photo(1, mine: true),
        photo(2, mine: true),
        photo(3, mine: true),
        photo(9, mine: false),
      ],
    ]));
    expect(find.textContaining('Photo ('), findsNothing);
    expect(find.byIcon(Icons.add_a_photo_rounded), findsNothing);
    expect(find.textContaining('3 photos'), findsOneWidget);
    expect(find.textContaining('replace or delete'), findsOneWidget);
  });

  testWidgets('a replace that fails keeps the old photo', (tester) async {
    final asked = <(int, int)>[];
    final snacks = <String>[];
    await open(tester, deps(
      // The refresh after the failure fails too: still the old photo, not none.
      fetches: [
        [photo(1, mine: true, url: '/uploads/old.jpg')],
        null,
      ],
      replacePhoto: (p, id) async {
        asked.add((p, id));
        return null;
      },
      snacks: snacks,
    ));

    await pressAndHold(tester, 1);
    await tester.tap(find.text('Replace photo'));
    await tester.pumpAndSettle();

    expect(asked, [(placeId, 1)]);
    expect(tile(1), findsOneWidget);
    expect(shownPath(tester, 1), '/uploads/old.jpg');
  });

  testWidgets('a replace that succeeds shows the new photo in the same place',
      (tester) async {
    await open(tester, deps(
      // The reload after it fails: the new photo is shown from the answer
      // itself, never the old one the server is already deleting.
      fetches: [
        [photo(1, mine: true, url: '/uploads/old.jpg'), photo(2, mine: false)],
        null,
      ],
      replacePhoto: (_, _) async => '/uploads/new.jpg',
    ));

    await pressAndHold(tester, 1);
    await tester.tap(find.text('Replace photo'));
    await tester.pumpAndSettle();

    expect(shownPath(tester, 1), '/uploads/new.jpg');
    expect(tester.getTopLeft(tile(1)).dx,
        lessThan(tester.getTopLeft(tile(2)).dx));
  });

  testWidgets('delete asks first, the backdrop cancels, and yes deletes',
      (tester) async {
    final deleted = <(int, int)>[];
    await open(tester, deps(
      fetches: [
        [photo(1, mine: true), photo(2, mine: false)],
        [photo(2, mine: false)],
      ],
      deletePhoto: (p, id) async {
        deleted.add((p, id));
        return true;
      },
    ));

    await pressAndHold(tester, 1);
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this photo?'), findsOneWidget);
    expect(deleted, isEmpty, reason: 'nothing is deleted before the yes');

    // The backdrop is the cancel.
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('Delete this photo?'), findsNothing);
    expect(deleted, isEmpty);
    expect(tile(1), findsOneWidget);

    await pressAndHold(tester, 1);
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(deleted, [(placeId, 1)]);
    expect(tile(1), findsNothing);
    expect(tile(2), findsOneWidget);
  });

  testWidgets('a photo list that fails to load is not shown as none',
      (tester) async {
    // An unread count is not zero: the button offers a photo without
    // claiming "0/3", and the server still keeps the limit.
    await open(tester, deps(fetches: [null]));
    expect(find.text('Traveler photos'), findsNothing);
    expect(find.textContaining('0 of 3'), findsNothing);
    expect(find.text('Photo'), findsOneWidget);
  });

  // Seen on the OnePlus (411 dp wide): "Photo (2/3)" did not fit beside
  // Share and Navigate and read "Photo (…".
  for (final (name, physical, ratio) in [
    ('a 411 dp phone', const Size(1080, 2340), 2.625),
    ('a 360 dp phone', const Size(1080, 2280), 3.0),
  ]) {
    testWidgets('the photo button label is whole on $name', (tester) async {
      await open(
          tester,
          deps(fetches: [
            [photo(1, mine: true), photo(2, mine: true)],
          ]),
          physical: physical,
          ratio: ratio);
      final label = find.descendant(
          of: find.byType(SoftButton),
          matching: find.textContaining('Photo'));
      expect(label, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
          isFalse);
      // The count is still told, just not squeezed into the button.
      expect(find.textContaining('2 of 3'), findsOneWidget);
    });
  }

  testWidgets("the card's messages show on the card, not behind it",
      (tester) async {
    // Seen on the OnePlus: a refused replace said so to the page under the
    // card, where nobody could read it until the card was closed.
    const refusal = 'Too many requests — try again in a few minutes';
    await open(
        tester,
        deps(
          fetches: [
            [photo(1, mine: true)],
          ],
          showSnack: hostSnack,
          // The real service tells the host's messenger, then answers null.
          replacePhoto: (_, _) async {
            hostSnack(refusal);
            return null;
          },
        ));

    await pressAndHold(tester, 1);
    await tester.tap(find.text('Replace photo'));
    await tester.pumpAndSettle();

    final onCard = find.text(refusal).evaluate().where(
        (e) => ModalRoute.of(e) is ModalBottomSheetRoute);
    expect(onCard, isNotEmpty, reason: 'shown in the card, above it');

    // The layer the message rides on takes no touches: the card still does.
    await tester.tap(tile(1));
    await tester.pumpAndSettle();
    expect(find.text('Replace photo'), findsOneWidget);
  });
}
