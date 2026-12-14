import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/photo_report_reason.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/photo_report_page.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/services/visit_photos.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/widgets/photo_viewer.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A traveller's own visit photos on the spot card (owner request,
/// 2026-11-22): each can be replaced or deleted from a popover, only theirs
/// offer it, the add button goes once they hold three, and a replace that
/// fails leaves the old photo where it was.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PhotoViewer.showLoadingSpinner = false;
  });
  tearDown(() => PhotoViewer.showLoadingSpinner = true);

  /// Every request the report page put on the wire, in order.
  late List<http.Request> sent;

  /// The two seams the report page reaches through: the categories (and the
  /// conversation the receipt opens) on [SupportService.client], the report
  /// itself on [reportClient]. Both refuse unless a test serves them, in
  /// both hooks: reading either shipped field even once would build the real
  /// pinned client, and a test added later that reaches the network must
  /// fail here rather than at api.goyonders.com.
  void refuseCalls() {
    SupportService.client =
        MockClient((_) async => http.Response('no support client here', 503));
    reportClient =
        MockClient((_) async => http.Response('no report client here', 503));
  }

  setUp(() {
    sent = [];
    refuseCalls();
  });
  tearDown(refuseCalls);

  /// The admins' categories, and the thread an opened case carries.
  void serveSupport(List<List<String>> rows) {
    SupportService.client = MockClient((req) async {
      sent.add(req);
      return req.url.path.endsWith('/messages')
          ? _json({
              'conversation': {
                'ref': 'c-9',
                'kind': 'case',
                'title': 'Case GY-7K2M4Q',
                'unread': 0,
              },
              'messages': <Object>[],
            })
          : _json({
              'categories': [
                for (final row in rows) {'key': row[0], 'label': row[1]},
              ],
            });
    });
  }

  /// Answer the report with [body] and [status], recording the request.
  void serveReport(String body, {int status = 200}) {
    reportClient = MockClient((req) async {
      sent.add(req);
      return http.Response(body, status,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  }

  const placeId = 7;
  final spot = PlaceModel(
      id: placeId, latitude: 55.95, longitude: -3.19, placeName: 'Calton Hill');
  final pictured = PlaceModel(
      id: placeId,
      latitude: 55.95,
      longitude: -3.19,
      placeName: 'Calton Hill',
      imageUrl: '/uploads/header.jpg');

  Map<String, dynamic> photo(int id,
          {required bool mine, String? url, bool pending = false}) =>
      {
        'id': id,
        'image_url': url ?? '/uploads/p$id.jpg',
        'user_email': mine ? 'ada@example.com' : null,
        'mine': mine,
        if (mine) 'status': pending ? 'pending' : 'approved',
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
    Future<bool> Function(BuildContext context, PlaceModel place,
            ViewerPhoto photo, PhotoReportReason reason)?
        reportPhoto,
    bool realReportPhoto = false,
    Future<bool> Function(BuildContext c, int placeId, int slotsLeft)?
        uploadPhotos,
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
      // The real one takes the traveller to the report page, so the tests
      // about that pass none and get the default built in place_sheet.dart.
      reportPhoto:
          realReportPhoto ? null : reportPhoto ?? (_, _, _, _) async => false,
      uploadPhotos: uploadPhotos,
      ratePlace: (_, _) async => null,
      claimVisit: (_) async => null,
      toggleSave: (_, _) async {},
      showSnack: showSnack ?? (m) => snacks?.add(m),
      fetchHours: (_) async => null,
    );
  }

  Future<void> openHost(WidgetTester tester,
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
  }

  Future<void> open(WidgetTester tester, PlaceSheetDeps d,
      {Size physical = const Size(1080, 2340),
      double ratio = 2.625,
      PlaceModel? place}) async {
    await openHost(tester, physical: physical, ratio: ratio);
    showPlaceSheet(host, place ?? spot, d);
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
    // Held and let go, someone else's photo just opens; its menu (if the
    // viewer is up) offers a report, never Replace or Delete.
    if (find.byType(PhotoViewer).evaluate().isNotEmpty) {
      await tester.tap(find.bySemanticsLabel('Photo options'));
      await tester.pumpAndSettle();
      expect(find.text('Report photo'), findsOneWidget);
      expect(find.text('Replace photo'), findsNothing);
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
    }

    await pressAndHold(tester, 1);
    expect(find.text('Replace photo'), findsOneWidget);
    expect(find.text('Delete photo'), findsOneWidget);
  });

  Finder viewer() => find.byType(PhotoViewer);

  Future<void> tapTile(WidgetTester tester, int id) async {
    await tester.ensureVisible(tile(id));
    await tester.tap(tile(id));
    await tester.pumpAndSettle();
  }

  testWidgets("a tap on someone else's photo opens it full screen",
      (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true), photo(2, mine: false), photo(3, mine: false)],
    ]));
    await tapTile(tester, 2);
    expect(viewer(), findsOneWidget);
    expect(find.text('2 of 3'), findsOneWidget, reason: 'on the photo tapped');
    // Not yours: its menu reports it, and offers nothing to replace or delete.
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    expect(find.text('Report photo'), findsOneWidget);
    expect(find.text('Replace photo'), findsNothing);
    expect(find.text('Delete photo'), findsNothing);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    final shown = tester.widget<PlaceImage>(
        find.descendant(of: viewer(), matching: find.byType(PlaceImage)));
    expect(shown.path, '/uploads/p2.jpg');
    expect(shown.size, ImageVariant.full, reason: 'the sharp copy, not the thumb');
  });

  testWidgets('a tap on your own photo opens it too, with its menu',
      (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true)],
    ]));
    await tapTile(tester, 1);
    expect(viewer(), findsOneWidget);
    expect(find.text('Replace photo'), findsNothing);
    expect(find.bySemanticsLabel('Photo options'), findsOneWidget);
  });

  testWidgets('press and hold on your own photo still opens Replace / Delete',
      (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true)],
    ]));
    await pressAndHold(tester, 1);
    expect(viewer(), findsNothing);
    expect(find.text('Replace photo'), findsOneWidget);
  });

  testWidgets('a delete from the viewer takes the photo off the card',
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
    await tapTile(tester, 1);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(deleted, [(placeId, 1)]);
    expect(viewer(), findsOneWidget, reason: "another traveller's is left");
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(tile(1), findsNothing);
    expect(tile(2), findsOneWidget);
  });

  testWidgets('a replace from the viewer shows on the card as well',
      (tester) async {
    await open(tester, deps(
      fetches: [
        [photo(1, mine: true, url: '/uploads/old.jpg')],
        null,
      ],
      replacePhoto: (_, _) async => '/uploads/new.jpg',
    ));
    await tapTile(tester, 1);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace photo'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<PlaceImage>(
                find.descendant(of: viewer(), matching: find.byType(PlaceImage)))
            .path,
        '/uploads/new.jpg');
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(shownPath(tester, 1), '/uploads/new.jpg');
  });

  Finder header() => find.byKey(const ValueKey('place-header-photo'));

  testWidgets("press and hold on the spot's own picture opens it; a tap does "
      'nothing', (tester) async {
    await open(tester, deps(fetches: [<Map<String, dynamic>>[]]),
        place: pictured);
    await tester.tap(header());
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);

    await tester.longPress(header());
    await tester.pumpAndSettle();
    expect(viewer(), findsOneWidget);
    expect(
        tester
            .widget<PlaceImage>(
                find.descendant(of: viewer(), matching: find.byType(PlaceImage)))
            .path,
        '/uploads/header.jpg');
    expect(find.bySemanticsLabel('Photo options'), findsNothing);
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

  // ── The photo safety check (owner request, 2026-11-27) ────────────────────

  testWidgets('the Photo button picks up to the slots left, and waits',
      (tester) async {
    final asked = <int>[];
    final release = Completer<bool>();
    await open(tester, deps(
      fetches: [
        [photo(1, mine: true), photo(9, mine: false)],
      ],
      uploadPhotos: (_, placeId, slotsLeft) {
        asked.add(slotsLeft);
        return release.future;
      },
    ));
    final button = find.widgetWithText(SoftButton, 'Photo');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    expect(asked, [2], reason: 'one of three held: two slots left');
    // While it runs, the button is busy: a second tap opens no second picker.
    expect(tester.widget<SoftButton>(button).loading, isTrue);
    await tester.tap(button, warnIfMissed: false);
    await tester.pump();
    expect(asked, [2]);
    release.complete(false);
    await tester.pumpAndSettle();
    expect(tester.widget<SoftButton>(button).loading, isFalse);
  });

  testWidgets('your own photo waiting for review is marked on the card',
      (tester) async {
    await open(tester, deps(fetches: [
      [photo(1, mine: true, pending: true), photo(2, mine: true)],
    ]));
    expect(
        find.descendant(
            of: tile(1), matching: find.byKey(const ValueKey('visit-photo-pending'))),
        findsOneWidget);
    expect(
        find.descendant(
            of: tile(2), matching: find.byKey(const ValueKey('visit-photo-pending'))),
        findsNothing);
    await tapTile(tester, 1);
    expect(find.byKey(const ValueKey('viewer-pending')), findsOneWidget);
  });

  testWidgets("someone else's photo can be reported from the viewer",
      (tester) async {
    final reported = <(int, int, String)>[];
    await open(tester, deps(
      fetches: [
        [photo(1, mine: true), photo(2, mine: false)],
      ],
      reportPhoto: (_, place, photo, reason) async {
        reported.add((place.id, photo.id!, reason.key));
        return true;
      },
    ));
    await tapTile(tester, 2);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    expect(find.text('Replace photo'), findsNothing);
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();
    expect(reported, isEmpty, reason: 'nothing is sent before a reason');
    await tester.tap(find.text('Wrong place'));
    await tester.pumpAndSettle();
    expect(reported, [(placeId, 2, 'wrong_place')]);
  });

  // ── The page the reason opens ─────────────────────────────────────────────

  /// The shipped reason the tests below pick, and the receipt an opened case
  /// comes back as.
  final wrongPlace =
      kPhotoReportReasons.firstWhere((r) => r.key == 'wrong_place');
  const received = '{"status":"reported","case_ref":"GY-7K2M4Q",'
      '"conversation_ref":"c-9","status_label":"Received"}';

  /// The photo the viewer would hand the deps, as the card builds it.
  const shot =
      ViewerPhoto(path: '/uploads/p2.jpg', tag: 'visit-photo-2', id: 2);

  Finder reportPage() => find.byType(PhotoReportPage, skipOffstage: false);

  /// Press Send, scrolling it into view first: on a short screen the button
  /// sits below the fold.
  Future<void> tapSend(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Send report'));
    await tester.pump();
    await tester.tap(find.text('Send report'), warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  testWidgets('picking a reason opens the report page with it already chosen',
      (tester) async {
    // Renamed, and second: a page that opened on the first reason of the
    // shipped list would pass for one that took the reason it was given.
    serveSupport([
      ['wrong_place', 'Wrong place'],
      ['spam', 'Junk or advertising'],
    ]);
    await open(
        tester,
        deps(fetches: [
          [photo(1, mine: true), photo(2, mine: false)],
        ], realReportPhoto: true));
    await tapTile(tester, 2);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();
    expect(sent.where((r) => r.url.path.endsWith('/report')), isEmpty,
        reason: 'nothing is reported by reading the reasons');

    await tester.tap(find.text('Junk or advertising'));
    await tester.pumpAndSettle();

    final page = tester.widget<PhotoReportPage>(reportPage());
    // The reason that reached the page, not merely that a page was pushed:
    // one that opened with nothing chosen would leave the traveller to pick
    // the reason they just picked, with no word of why.
    expect(page.reason?.key, 'spam');
    expect(page.reason?.label, 'Junk or advertising',
        reason: "the admins' wording travels with it, not the shipped word");
    expect(page.placeId, placeId);
    expect(page.photoId, 2);
    expect(page.placeName, 'Calton Hill',
        reason: 'the spot is named so they can see it is the right photo');
    expect(page.photoPath, '/uploads/p2.jpg');
  });

  testWidgets('the host is told a case was opened once the page has sent one',
      (tester) async {
    serveSupport([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReport(received);
    final d = deps(fetches: [
      [photo(2, mine: false)],
    ], realReportPhoto: true);
    await openHost(tester);

    final answer = d.reportPhoto(host, spot, shot, wrongPlace);
    await tester.pumpAndSettle();
    await tapSend(tester);
    expect(find.text('Case GY-7K2M4Q'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  testWidgets('a traveller who backs out without sending opened no case',
      (tester) async {
    serveSupport([
      ['wrong_place', 'Wrong place'],
    ]);
    final d = deps(fetches: [
      [photo(2, mine: false)],
    ], realReportPhoto: true);
    await openHost(tester);

    final answer = d.reportPhoto(host, spot, shot, wrongPlace);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(await answer, isFalse);
    expect(reportPage(), findsNothing);
    expect(sent.where((r) => r.url.path.endsWith('/report')), isEmpty);
  });

  testWidgets('Open conversation still answers that a case was opened',
      (tester) async {
    // The lie this is here to stop: Open conversation replaces the report
    // page, so without a result the route it replaced completed with null and
    // the answer was "no case was opened" for a case the traveller was being
    // shown at that moment.
    serveSupport([
      ['wrong_place', 'Wrong place'],
    ]);
    serveReport(received);
    final d = deps(fetches: [
      [photo(2, mine: false)],
    ], realReportPhoto: true);
    await openHost(tester);

    final answer = d.reportPhoto(host, spot, shot, wrongPlace);
    await tester.pumpAndSettle();
    await tapSend(tester);
    await tester.tap(find.text('Open conversation'));
    await tester.pumpAndSettle();

    expect(await answer, isTrue);
    expect(tester.widget<SupportChatPage>(find.byType(SupportChatPage)).ref,
        'c-9');
    // skipOffstage: false is load-bearing: a route under an opaque one is
    // offstage, so the ordinary finder cannot tell push from pushReplacement.
    expect(reportPage(), findsNothing);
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
    await pressAndHold(tester, 1);
    expect(find.text('Replace photo'), findsOneWidget);
  });
}

http.Response _json(Map<String, Object?> body) => http.Response(
    jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});
