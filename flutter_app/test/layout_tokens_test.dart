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

    test('never more than four', () {
      expect(GoYoLayout.spotColumns(3000), GoYoLayout.maxSpotColumns);
    });

    test('each card is at least as wide as on a 360 dp phone', () {
      for (var available = 0.0; available <= 2000; available += 7) {
        final columns = GoYoLayout.spotColumns(available);
        if (columns == 1) continue;
        final card = (available - (columns - 1) * 16) / columns;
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
  });

  test('contentWidth is the screen up to the column cap', () {
    expect(GoYoLayout.contentWidth(360), 360);
    expect(GoYoLayout.contentWidth(840), 840);
    expect(GoYoLayout.contentWidth(1707), GoYoLayout.contentMaxWidth);
  });

  test('every cap is wider than a phone, so no phone ever meets one', () {
    const widestPhone = 480.0;
    expect(GoYoLayout.navBarMaxWidth, greaterThanOrEqualTo(widestPhone));
    expect(GoYoLayout.searchMaxWidth, greaterThanOrEqualTo(widestPhone));
    expect(GoYoLayout.contentMaxWidth, greaterThanOrEqualTo(widestPhone));
  });
}
