import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';

/// Screens wider than a phone. The widths are the list's available width: the
/// screen less its two 20 dp gutters.
void main() {
  group('spotColumns', () {
    test('a phone and a small tablet keep one column', () {
      expect(GoYoLayout.spotColumns(0), 1);
      expect(GoYoLayout.spotColumns(320), 1); // 360 dp phone
      expect(GoYoLayout.spotColumns(371), 1); // 411 dp phone
      expect(GoYoLayout.spotColumns(560), 1); // 600 dp
    });

    test('wider screens add columns no narrower than a phone card', () {
      expect(GoYoLayout.spotColumns(760), 2); // 800 dp portrait
      expect(GoYoLayout.spotColumns(1027), 3); // 1067 dp portrait
      expect(GoYoLayout.spotColumns(1240), 3); // 1280 dp landscape
      expect(GoYoLayout.spotColumns(1667), 4); // 1707 dp landscape
    });

    test('every phone up to 480 dp keeps one column', () {
      for (var available = 0.0; available <= 440; available += 0.5) {
        expect(GoYoLayout.spotColumns(available), 1, reason: '$available dp');
      }
    });

    test('a second column arrives exactly when two phone cards fit', () {
      expect(GoYoLayout.spotColumns(655.9), 1);
      expect(GoYoLayout.spotColumns(656), 2);
    });

    test('never more than four', () {
      expect(GoYoLayout.spotColumns(3000), GoYoLayout.maxSpotColumns);
    });

    test('each card is at least as wide as on a 360 dp phone', () {
      for (var available = 0.0; available <= 2000; available += 7) {
        final columns = GoYoLayout.spotColumns(available);
        if (columns == 1) continue;
        final card = (available - (columns - 1) * GoYoSpace.lg) / columns;
        expect(card, greaterThanOrEqualTo(GoYoLayout.spotCardMinWidth),
            reason: '$columns columns in $available dp');
      }
    });
  });

  test('portraitOnly locks phones and frees tablets', () {
    expect(GoYoLayout.portraitOnly(0), isTrue); // display not known yet
    expect(GoYoLayout.portraitOnly(360), isTrue);
    expect(GoYoLayout.portraitOnly(411), isTrue);
    expect(GoYoLayout.portraitOnly(599.9), isTrue);
    expect(GoYoLayout.portraitOnly(600), isFalse);
    expect(GoYoLayout.portraitOnly(800), isFalse);
    expect(GoYoLayout.portraitOnly(1067), isFalse);
    // A display reporting no pixel ratio gives 0 / 0: keep the lock.
    expect(GoYoLayout.portraitOnly(double.nan), isTrue);
  });

  test('contentWidth is the screen up to the column cap', () {
    expect(GoYoLayout.contentWidth(360), 360);
    expect(GoYoLayout.contentWidth(840), 840);
    expect(GoYoLayout.contentWidth(1707), GoYoLayout.contentMaxWidth);
  });

  test('sideGutter is 20 dp on a phone and centres the column beyond', () {
    expect(GoYoLayout.sideGutter(360), GoYoSpace.xl);
    expect(GoYoLayout.sideGutter(411), GoYoSpace.xl);
    expect(GoYoLayout.sideGutter(840), GoYoSpace.xl);
    expect(GoYoLayout.sideGutter(1067), GoYoSpace.xl + 113.5);
    expect(GoYoLayout.sideGutter(1707), GoYoSpace.xl + 433.5);
  });

  test('sideGutter takes any column width and edge', () {
    const form = GoYoLayout.formMaxWidth;
    expect(GoYoLayout.sideGutter(411, maxWidth: form), GoYoSpace.xl);
    expect(GoYoLayout.sideGutter(640, maxWidth: form), GoYoSpace.xl);
    expect(GoYoLayout.sideGutter(1067, maxWidth: form), GoYoSpace.xl + 213.5);
    expect(GoYoLayout.sideGutter(360, maxWidth: form, edge: 16), 16);
    expect(GoYoLayout.sideGutter(1707, maxWidth: form, edge: 16), 16 + 533.5);
  });

  test('every phone keeps exactly its edge, whichever column', () {
    for (var width = 0.0; width <= 480; width += 0.25) {
      expect(GoYoLayout.sideGutter(width), GoYoSpace.xl, reason: '$width');
      expect(
          GoYoLayout.sideGutter(width,
              maxWidth: GoYoLayout.formMaxWidth, edge: 16),
          16,
          reason: '$width');
    }
  });

  test("a form column is the width the app's sheets already have", () {
    // Material caps a bottom sheet at 640 dp; the wizard and the sign-in
    // panel line up with the Quick build sheet.
    expect(GoYoLayout.formMaxWidth, 640);
  });

  testWidgets('sideGutterOf reads the screen the widget is on',
      (tester) async {
    final gutters = <double>[];
    for (final width in [411.0, 1067.0]) {
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(size: Size(width, 800)),
        child: Builder(builder: (context) {
          gutters.add(GoYoLayout.sideGutterOf(context));
          return const SizedBox();
        }),
      ));
    }
    expect(gutters, [GoYoSpace.xl, GoYoSpace.xl + 113.5]);

    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(size: Size(1067, 800)),
      child: Builder(builder: (context) {
        gutters.add(GoYoLayout.sideGutterOf(context,
            maxWidth: GoYoLayout.formMaxWidth, edge: 16));
        return const SizedBox();
      }),
    ));
    expect(gutters.last, 16 + 213.5);
  });

  test('columnShare is the whole screen on a phone, the column beyond', () {
    expect(GoYoLayout.columnShare(0), 1.0); // before the first layout
    expect(GoYoLayout.columnShare(411), 1.0);
    expect(GoYoLayout.columnShare(840), 1.0);
    expect(GoYoLayout.columnShare(1680), 0.5);
  });

  test('every cap is wider than a phone, so no phone ever meets one', () {
    const widestPhone = 480.0;
    expect(GoYoLayout.navBarMaxWidth, greaterThanOrEqualTo(widestPhone));
    expect(GoYoLayout.searchMaxWidth, greaterThanOrEqualTo(widestPhone));
    expect(GoYoLayout.contentMaxWidth, greaterThanOrEqualTo(widestPhone));
    expect(GoYoLayout.formMaxWidth, greaterThanOrEqualTo(widestPhone));
  });
}
