import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/photo_report_reason.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/widgets/photo_viewer.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The full-screen viewer for travellers' spot photos (owner request,
/// 2026-11-27): it opens on the photo tapped, swipes between the spot's
/// photos, zooms on a pinch or a double-tap, closes from the button, Back,
/// Escape or a swipe down, and offers Replace / Delete only on your own.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => PhotoViewer.showLoadingSpinner = false);
  tearDown(() => PhotoViewer.showLoadingSpinner = true);

  /// The reasons the report popover offers come from the admins\' list
  /// (report_categories.dart), asked for as the menu opens. Refusing it is
  /// the default here, which is what leaves the shipped six on screen for
  /// every test that is about something else; a test that wants the admins\'
  /// wording installs its own client below.
  ///
  /// Installed in both hooks so nothing has to be put back: reading the
  /// shipped field even once would build the real pinned client that the
  /// seam exists to avoid, and a test added later that reaches the network
  /// has to fail here rather than at api.goyonders.com.
  http.Client refuse() =>
      MockClient((_) async => http.Response('no categories in this test', 503));
  setUp(() => SupportService.client = refuse());
  tearDown(() => SupportService.client = refuse());

  /// Answer the categories call with [rows] of key and label.
  void serveCategories(List<List<String>> rows) {
    SupportService.client = MockClient((_) async => http.Response(
        jsonEncode({
          'categories': [
            for (final row in rows) {'key': row[0], 'label': row[1]},
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'}));
  }

  ViewerPhoto p(int id, {bool mine = false}) => ViewerPhoto(
        path: '/uploads/p$id.jpg',
        id: id,
        mine: mine,
        tag: 'visit-photo-$id',
      );

  late BuildContext host;

  Future<void> open(
    WidgetTester tester,
    List<ViewerPhoto> photos, {
    int at = 0,
    Future<String?> Function(ViewerPhoto)? onReplace,
    Future<bool> Function(ViewerPhoto)? onDelete,
    Future<bool> Function(ViewerPhoto, PhotoReportReason)? onReport,
    bool calm = false,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: calm),
        child: child!,
      ),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    PhotoViewer.show(host,
        photos: photos,
        initialIndex: at,
        onReplace: onReplace,
        onDelete: onDelete,
        onReport: onReport);
    await tester.pumpAndSettle();
  }

  Finder viewer() => find.byType(PhotoViewer);

  testWidgets("others' photos can be reported, for a reason from the list",
      (tester) async {
    final reported = <(int?, String)>[];
    await open(tester, [p(1), p(2, mine: true)], onReport: (ph, reason) async {
      reported.add((ph.id, reason.key));
      return true;
    }, onReplace: (_) async => null, onDelete: (_) async => false);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    expect(find.text('Delete photo'), findsNothing);
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();
    for (final reason in kPhotoReportReasons) {
      expect(find.text(reason.label), findsOneWidget);
    }
    expect(reported, isEmpty, reason: 'nothing is sent before a reason');
    // The backdrop is the cancel.
    await tester.tapAt(const Offset(8, 800));
    await tester.pumpAndSettle();
    expect(reported, isEmpty);

    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copyright or legal issue'));
    await tester.pumpAndSettle();
    expect(reported, [(1, 'legal')]);
    // Your own photo offers Replace and Delete, never Report.
    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    expect(find.text('Report photo'), findsNothing);
    expect(find.text('Delete photo'), findsOneWidget);
  });

  test('the reasons are the ones the server accepts', () {
    // PHOTO_REPORT_REASONS in backend/main.py has the same keys in the same
    // order; its own test pins them there. Change both or neither.
    expect([for (final r in kPhotoReportReasons) r.key], [
      'wrong_place',
      'poor_quality',
      'explicit',
      'hate_violence',
      'spam',
      'legal',
    ]);
  });

  testWidgets('every reason can be reached on a phone held sideways',
      (tester) async {
    final reported = <String>[];
    await open(tester, [p(1)], onReport: (_, reason) async {
      reported.add(reason.key);
      return true;
    });
    tester.view.physicalSize = const Size(2340, 1080);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();
    final last = find.text('Copyright or legal issue');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(reported, ['legal']);
  });

  testWidgets("the popover offers the admins' list once it arrives",
      (tester) async {
    // 'dangerous' is the case the key alone cannot carry: this build has no
    // entry for it in kPhotoReportReasons, so a reason handed on as a key and
    // looked up again would arrive at the report page as nothing chosen --
    // and the page drops a key its own list does not hold
    // (photo_report_page.dart:164). The whole reason travels instead.
    serveCategories([
      ['spam', 'Junk or advertising'],
      ['dangerous', 'Dangerous activity'],
    ]);
    final reported = <(String, String)>[];
    await open(tester, [p(1)], onReport: (_, reason) async {
      reported.add((reason.key, reason.label));
      return true;
    });
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();

    expect(find.text('Junk or advertising'), findsOneWidget);
    expect(find.text('Spam'), findsNothing,
        reason: 'the shipped wording is stale once admins have renamed it');
    expect(find.text('Wrong place'), findsNothing,
        reason: 'a category the admins switched off is not offered');

    await tester.tap(find.text('Dangerous activity'));
    await tester.pumpAndSettle();
    expect(reported, [('dangerous', 'Dangerous activity')]);
  });

  testWidgets('before the admins\' list lands, the shipped reasons are offered',
      (tester) async {
    // The window the fallback in fetchReportReasons cannot cover: the call
    // is still out. An empty popover here would be a dead end on the one tap
    // that matters, so the shipped six stand in until the answer arrives.
    final hold = Completer<http.Response>();
    SupportService.client = MockClient((_) => hold.future);
    await open(tester, [p(1)], onReport: (_, _) async => true);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();

    for (final reason in kPhotoReportReasons) {
      expect(find.text(reason.label), findsOneWidget);
    }
    // Let the call finish before the test ends: its own deadline is a timer,
    // and flutter_test refuses to end a test with one still pending.
    hold.complete(http.Response('too late', 503));
    await tester.pumpAndSettle();
  });

  testWidgets('a dead zone leaves the shipped reasons in place', (tester) async {
    SupportService.client =
        MockClient((_) async => throw const SocketException('no route'));
    await open(tester, [p(1)], onReport: (_, _) async => true);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report photo'));
    await tester.pumpAndSettle();

    for (final reason in kPhotoReportReasons) {
      expect(find.text(reason.label), findsOneWidget);
    }
  });

  testWidgets('without a way to report, others\' photos have no menu',
      (tester) async {
    await open(tester, [p(1)]);
    expect(find.bySemanticsLabel('Photo options'), findsNothing);
  });

  testWidgets('a photo waiting for review says so, to its owner',
      (tester) async {
    await open(tester, [
      const ViewerPhoto(
          path: '/uploads/p1.jpg', id: 1, mine: true, pending: true, tag: 't1'),
      p(2),
    ]);
    expect(find.byKey(const ValueKey('viewer-pending')), findsOneWidget);
    expect(find.textContaining('Waiting for review'), findsOneWidget);
    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('viewer-pending')), findsNothing);
  });

  double scaleOf(WidgetTester tester) {
    final iv = tester.widgetList<InteractiveViewer>(find.byType(InteractiveViewer));
    // The page on screen is the one whose controller is not at rest, or the
    // only one built when nothing is zoomed.
    return iv
        .map((v) => v.transformationController!.value.getMaxScaleOnAxis())
        .reduce((a, b) => a > b ? a : b);
  }

  testWidgets('opens on the photo tapped and counts from there', (tester) async {
    await open(tester, [p(1), p(2), p(3)], at: 1);
    expect(viewer(), findsOneWidget);
    expect(find.text('2 of 3'), findsOneWidget);
  });

  testWidgets('a swipe moves to the next photo', (tester) async {
    await open(tester, [p(1), p(2), p(3)], at: 1);
    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);
    await tester.fling(viewer(), const Offset(400, 0), 1500);
    await tester.pumpAndSettle();
    await tester.fling(viewer(), const Offset(400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
  });

  testWidgets('a double-tap zooms in, and a second one fits it back',
      (tester) async {
    await open(tester, [p(1), p(2)]);
    final centre = tester.getCenter(viewer());
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(centre);
    await tester.pumpAndSettle();
    expect(scaleOf(tester), greaterThan(2));

    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(centre);
    await tester.pumpAndSettle();
    expect(scaleOf(tester), closeTo(1, 0.01));
  });

  testWidgets('a zoomed photo pans instead of turning the page', (tester) async {
    await open(tester, [p(1), p(2)]);
    final centre = tester.getCenter(viewer());
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(centre);
    await tester.pumpAndSettle();

    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);
  });

  testWidgets('a long swipe down closes; a short one springs back',
      (tester) async {
    await open(tester, [p(1), p(2)]);
    await tester.drag(viewer(), const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(viewer(), findsOneWidget);
    expect(find.text('1 of 2'), findsOneWidget);

    await tester.drag(viewer(), const Offset(0, 320));
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);
  });

  testWidgets('the close button, Back and Escape each close it',
      (tester) async {
    await open(tester, [p(1)]);
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);

    PhotoViewer.show(host, photos: [p(1)]);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);

    PhotoViewer.show(host, photos: [p(1)]);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);
  });

  testWidgets('a tap hides the controls and a second shows them',
      (tester) async {
    await open(tester, [p(1)]);
    // A single tap waits out the double-tap window before it counts.
    await tester.tapAt(tester.getCenter(viewer()));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<IgnorePointer>(find.byKey(const ValueKey('viewer-chrome')))
            .ignoring,
        isTrue);
    await tester.tapAt(tester.getCenter(viewer()));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<IgnorePointer>(find.byKey(const ValueKey('viewer-chrome')))
            .ignoring,
        isFalse);
  });

  testWidgets('only your own photo has the menu', (tester) async {
    await open(tester, [p(1, mine: true), p(2)],
        onReplace: (_) async => null, onDelete: (_) async => false);
    expect(find.bySemanticsLabel('Photo options'), findsOneWidget);
    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('2 of 2'), findsOneWidget);
    expect(find.bySemanticsLabel('Photo options'), findsNothing);
  });

  testWidgets('Replace swaps the photo on the same page', (tester) async {
    final asked = <int?>[];
    await open(tester, [p(1, mine: true), p(2)], onReplace: (ph) async {
      asked.add(ph.id);
      return '/uploads/new.jpg';
    }, onDelete: (_) async => false);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace photo'));
    await tester.pumpAndSettle();
    expect(asked, [1]);
    expect(find.text('1 of 2'), findsOneWidget);
    final shown = tester
        .widgetList<PlaceImage>(find.descendant(
            of: viewer(), matching: find.byType(PlaceImage)))
        .map((i) => i.path);
    expect(shown, contains('/uploads/new.jpg'));
    expect(shown, isNot(contains('/uploads/p1.jpg')));
  });

  testWidgets('Delete asks first, then takes the page away', (tester) async {
    final deleted = <int?>[];
    await open(tester, [p(1, mine: true), p(2)],
        onReplace: (_) async => null, onDelete: (ph) async {
      deleted.add(ph.id);
      return true;
    });
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this photo?'), findsOneWidget);
    expect(deleted, isEmpty, reason: 'nothing is deleted before the yes');
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(deleted, [1]);
    expect(viewer(), findsOneWidget);
    // One photo left: no "1 of 1" to read.
    expect(find.textContaining(' of '), findsNothing);
    expect(
        tester
            .widget<PlaceImage>(
                find.descendant(of: viewer(), matching: find.byType(PlaceImage)))
            .path,
        '/uploads/p2.jpg');
  });

  testWidgets('deleting the only photo closes the viewer', (tester) async {
    await open(tester, [p(1, mine: true)],
        onReplace: (_) async => null, onDelete: (_) async => true);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(viewer(), findsNothing);
  });

  testWidgets('a delete that fails keeps the photo', (tester) async {
    await open(tester, [p(1, mine: true), p(2)],
        onReplace: (_) async => null, onDelete: (_) async => false);
    await tester.tap(find.bySemanticsLabel('Photo options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete photo'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);
  });

  testWidgets('the full-size copy is asked for, decoded to the screen',
      (tester) async {
    await open(tester, [p(1)]);
    final image = tester.widget<PlaceImage>(
        find.descendant(of: viewer(), matching: find.byType(PlaceImage)));
    expect(image.size, ImageVariant.full);
    expect(image.fit, BoxFit.contain, reason: 'never cropped or stretched');
    // 411 dp at 2.625 is 1080 px: the decode is the screen, not unbounded.
    expect(image.decodeWidth, 1080);
  });

  testWidgets('a photo still on its way shows a spinner over its preview',
      (tester) async {
    PhotoViewer.showLoadingSpinner = true;
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
        builder: (c) {
      host = c;
      return const SizedBox.expand();
    }))));
    PhotoViewer.show(host, photos: [p(1)]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final image = tester.widget<PlaceImage>(
        find.descendant(of: viewer(), matching: find.byType(PlaceImage)));
    expect(image.placeholderOverlay?.key, const ValueKey('viewer-loading'));
  });

  testWidgets('a photo that fails to load says so and can be tried again',
      (tester) async {
    await open(tester, [p(1)]);
    final image = tester.widget<PlaceImage>(
        find.descendant(of: viewer(), matching: find.byType(PlaceImage)));
    expect(image.errorBuilder, isNotNull,
        reason: 'a failure is not the small grey fallback tile');

    // Built on its own: the test has no network to fail for real.
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: image.errorBuilder!))));
    expect(find.text("Couldn't load this photo"), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  // A Hero cannot do this: the spot card is a bottom sheet, not a page
  // route, and Flutter only flies heroes between page routes.
  Future<void> openFrom(WidgetTester tester,
      {bool calm = false, int photos = 1}) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    // A strip of tiles along the bottom, left to right.
    final keys = [for (var i = 0; i < photos; i++) GlobalKey()];
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: calm),
        child: child!,
      ),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return Align(
          alignment: Alignment.bottomCenter,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final k in keys) SizedBox(key: k, width: 86, height: 86),
            ],
          ),
        );
      })),
    ));
    PhotoViewer.show(host, photos: [
      for (var i = 0; i < photos; i++)
        ViewerPhoto(
            path: '/uploads/p${i + 1}.jpg',
            id: i + 1,
            tag: 'h${i + 1}',
            originKey: keys[i]),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
  }

  Finder fly() => find.byKey(const ValueKey('viewer-fly'));
  const screen = Size(1080 / 2.625, 2340 / 2.625);

  testWidgets('the photo grows out of its tile and goes back into it',
      (tester) async {
    await openFrom(tester);
    final mid = tester.getRect(fly());
    expect(mid.width, greaterThan(86), reason: 'mid-way, the photo is in flight');
    expect(mid.width, lessThan(screen.width));
    await tester.pumpAndSettle();
    expect(tester.getRect(fly()).size, screen,
        reason: 'settled: the photo is the screen');

    Navigator.of(tester.element(viewer())).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getRect(fly()).width, lessThan(screen.width),
        reason: 'it shrinks back to where it came from');
    await tester.pumpAndSettle();
  });

  testWidgets('closing after a swipe keeps the photo swiped to', (tester) async {
    await openFrom(tester, photos: 3);
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.fling(viewer(), const Offset(-400, 0), 1500);
      await tester.pumpAndSettle();
    }
    expect(find.text('3 of 3'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // Before, the pages were rebuilt as the flight began and the viewer
    // jumped back to the first photo on its way out.
    final page = tester.widget<PageView>(find.byType(PageView));
    expect(page.controller!.page, closeTo(2, 0.01));
    await tester.pumpAndSettle();
  });

  testWidgets("the system Back returns the photo to its own tile, not the "
      "one first tapped", (tester) async {
    await openFrom(tester, photos: 2);
    await tester.pumpAndSettle();
    await tester.fling(viewer(), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('2 of 2'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    // Tile 1 is at the left edge, tile 2 at the right.
    expect(tester.getRect(fly()).center.dx, greaterThan(screen.width / 2));
    await tester.pumpAndSettle();
  });

  testWidgets('with reduced motion it fades instead of flying', (tester) async {
    await openFrom(tester, calm: true);
    expect(tester.getRect(fly()).size, screen, reason: 'never smaller');
    await tester.pumpAndSettle();
    expect(viewer(), findsOneWidget);
  });

  testWidgets('the viewer is black, and the status bar light over it',
      (tester) async {
    await open(tester, [p(1)]);
    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.descendant(
            of: viewer(),
            matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>)).first);
    expect(region.value.statusBarIconBrightness, Brightness.light);
    expect(find.byType(CachedNetworkImage), findsWidgets);
  });
}
