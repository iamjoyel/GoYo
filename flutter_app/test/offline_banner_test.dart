// Covers OfflineBannerLayer: the offline banner must sit ABOVE a page's top
// chrome, never on top of it.
//
// QA A-08: the banner floated over every page. On Explore it sliced the search
// bar in half, and the search field sat underneath it. A fixed height would not
// do: the pill grows with the text size -- these tests run at text scale 2.0 on
// a 360 dp phone for exactly that reason.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/offline_banner.dart';
import 'package:flutter_test/flutter_test.dart';

const _statusBar = 24.0;
const _bannerText = "You're offline — showing what GoYo saved";

Widget _host(ValueListenable<bool> offline,
    {double textScale = 1.0, bool reduceMotion = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: const EdgeInsets.only(top: _statusBar),
          viewPadding: const EdgeInsets.only(top: _statusBar),
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: Scaffold(
          body: OfflineBannerLayer(
            offline: offline,
            // A page shaped like Explore's chrome: a search field placed from
            // the top safe-area inset.
            child: const SafeArea(
              bottom: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: TextField(decoration: InputDecoration(hintText: 'Search')),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Rect _pill(WidgetTester tester) => tester.getRect(
    find.ancestor(of: find.text(_bannerText), matching: find.byType(Container)).first);

Rect _field(WidgetTester tester) => tester.getRect(find.byType(TextField));

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360 * 3, 640 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

void main() {
  group('OfflineBannerLayer', () {
    testWidgets('online, there is no banner and the page keeps its own top', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_host(ValueNotifier(false)));
      await tester.pumpAndSettle();

      expect(find.text(_bannerText), findsNothing);
      expect(_field(tester).top, _statusBar);
    });

    testWidgets('offline, the page\'s top chrome sits below the banner', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_host(ValueNotifier(true)));
      await tester.pumpAndSettle();

      expect(find.text(_bannerText), findsOneWidget);
      expect(_field(tester).top, greaterThanOrEqualTo(_pill(tester).bottom));
    });

    testWidgets('offline at large text, a taller banner still clears the page', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_host(ValueNotifier(true), textScale: 2.0));
      await tester.pumpAndSettle();

      expect(_field(tester).top, greaterThanOrEqualTo(_pill(tester).bottom));
    });

    testWidgets('the page moves back up when the connection returns', (tester) async {
      _phone(tester);
      final offline = ValueNotifier(true);
      await tester.pumpWidget(_host(offline));
      await tester.pumpAndSettle();
      expect(_field(tester).top, greaterThan(_statusBar));

      offline.value = false;
      await tester.pumpAndSettle();

      expect(find.text(_bannerText), findsNothing);
      expect(_field(tester).top, _statusBar);
    });

    testWidgets('with reduced motion the page moves at once, not eased', (tester) async {
      _phone(tester);
      final offline = ValueNotifier(false);
      await tester.pumpWidget(_host(offline, reduceMotion: true));
      await tester.pumpAndSettle();

      offline.value = true;
      await tester.pump(); // the banner is built and measured
      await tester.pump(); // the measured height is applied

      expect(_field(tester).top, greaterThanOrEqualTo(_pill(tester).bottom));
    });

    testWidgets('a full-bleed page still gets taps inside the banner strip', (tester) async {
      // Explore's map runs under the status bar and the banner. The banner's
      // transparent Material used to absorb every hit in its box, so the map
      // could not be touched there.
      _phone(tester);
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: OfflineBannerLayer(
            offline: ValueNotifier(true),
            child: Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const ColoredBox(color: Colors.blue),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tapAt(_pill(tester).center);
      expect(taps, 1);
    });

    testWidgets('the page under the banner still takes taps', (tester) async {
      // QA reported the search field could not be focused while offline.
      _phone(tester);
      await tester.pumpWidget(_host(ValueNotifier(true)));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(TextField));
      await tester.pump();

      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.hasFocus, isTrue);
    });
  });
}
