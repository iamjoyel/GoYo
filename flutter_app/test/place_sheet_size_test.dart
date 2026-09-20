import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

/// How tall the spot sheet opens (QA A-13).
///
/// It opened at 0.72 of the screen. On a 411 × 914 dp phone that is 658 dp,
/// which holds the photo, the facts, four folded lines of description and the
/// slide-to-complete bar with Navigate beside it. The same fraction of a
/// 640 dp screen is 461 dp, and those actions fell off the bottom.
void main() {
  /// What the content needs, measured at 360 × 640 on 1.0.0+36: the sheet's
  /// top at 179 dp through the description's end at 634, plus the task row.
  const contentHeight = 454.0 + 120.0;

  double taskRowBottom(double height, double size) =>
      height - height * size + contentHeight;

  test('a tall phone opens exactly where it always did', () {
    expect(spotSheetInitialSize(914.3), closeTo(0.72, 0.005));
  });

  test('a short phone opens further up, so the task row fits', () {
    expect(spotSheetInitialSize(640), 0.94);
    // Clear of the gesture inset too, not just of the screen's edge.
    expect(taskRowBottom(640, spotSheetInitialSize(640)), lessThan(640 - 24));
  });

  test('the 0.72 it replaces left the task row off the screen', () {
    expect(taskRowBottom(640, 0.72), greaterThan(640),
        reason: 'this is the bug: the actions below the fold');
  });

  test('a tablet keeps the sheet a sheet', () {
    expect(spotSheetInitialSize(1067), 0.72);
    expect(spotSheetInitialSize(1707), 0.72);
  });

  test('it never opens past the sheet maximum', () {
    for (final height in [320.0, 400.0, 500.0]) {
      expect(spotSheetInitialSize(height), lessThanOrEqualTo(0.94),
          reason: '$height dp tall');
    }
  });

  test('an unmeasured screen keeps the old size', () {
    expect(spotSheetInitialSize(0), 0.72);
  });
}
