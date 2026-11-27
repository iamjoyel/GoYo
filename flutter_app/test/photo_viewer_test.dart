import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/photo_viewer.dart';
import 'package:flutter_app/widgets/place_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The full-screen viewer for travellers' spot photos (owner request,
/// 2026-11-27): it opens on the photo tapped, swipes between the spot's
/// photos, zooms on a pinch or a double-tap, closes from the button, Back,
/// Escape or a swipe down, and offers Replace / Delete only on your own.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => PhotoViewer.showLoadingSpinner = false);
  tearDown(() => PhotoViewer.showLoadingSpinner = true);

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
        onDelete: onDelete);
    await tester.pumpAndSettle();
  }

  Finder viewer() => find.byType(PhotoViewer);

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
  Future<void> openFrom(WidgetTester tester, {bool calm = false}) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final tileKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: calm),
        child: child!,
      ),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return Align(
          alignment: Alignment.bottomLeft,
          child: SizedBox(key: tileKey, width: 86, height: 86),
        );
      })),
    ));
    PhotoViewer.show(host, photos: [
      ViewerPhoto(
          path: '/uploads/p1.jpg', id: 1, tag: 'h1', originKey: tileKey),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
  }

  testWidgets('the photo grows out of its tile and goes back into it',
      (tester) async {
    await openFrom(tester);
    final fly = find.byKey(const ValueKey('viewer-fly'));
    expect(fly, findsOneWidget, reason: 'mid-way, the photo is in flight');
    final mid = tester.getRect(fly);
    expect(mid.width, greaterThan(86));
    expect(mid.width, lessThan(411));
    await tester.pumpAndSettle();
    expect(fly, findsNothing, reason: 'settled: the photo is the screen');

    Navigator.of(tester.element(viewer())).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(fly, findsOneWidget, reason: 'it shrinks back to where it came from');
    await tester.pumpAndSettle();
  });

  testWidgets('with reduced motion it fades instead of flying', (tester) async {
    await openFrom(tester, calm: true);
    expect(find.byKey(const ValueKey('viewer-fly')), findsNothing);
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
