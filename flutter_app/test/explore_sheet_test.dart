import 'package:flutter_app/explore_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// Where Explore's places sheet rests (QA A-12).
///
/// It rested at a flat 0.4 of the screen. On a 411 × 914 dp phone that leaves
/// the first card clear of the floating nav bar by 16 dp; on a 360 × 640 one
/// the same fraction is 110 dp less room, and the card's name sat behind the
/// bar with only its category chip showing.
void main() {
  // The floating bar's own room, measured on both phones: 66 dp of bar, its
  // 12 dp margin and the gesture inset. kFloatingNavBarRoom is the first two;
  // the sheet adds whatever the system reserves for gestures on top.
  const barClearance = 89.0;

  double rest(double height, {double textScaleFactor = 1.0}) =>
      placesSheetRestSize(
        screenHeight: height,
        barClearance: barClearance,
        textScaleFactor: textScaleFactor,
      );

  /// Where the first card's bottom lands, in dp from the top of the screen.
  double firstCardBottom(double height) =>
      height - height * rest(height) + kSheetHeaderHeight + kSpotCardPhotoHeight;

  test('a tall phone rests exactly where it always did', () {
    expect(rest(914.3), closeTo(0.4, 0.005));
  });

  test('a short phone rests lower so the card clears the bar', () {
    expect(rest(640), greaterThan(0.52));
    expect(firstCardBottom(640), lessThanOrEqualTo(640 - barClearance),
        reason: 'the card used to end 60 dp behind the nav bar');
  });

  test('the first card clears the bar on both phones', () {
    for (final height in [640.0, 914.3]) {
      expect(firstCardBottom(height), lessThanOrEqualTo(height - barClearance),
          reason: '$height dp tall');
    }
  });

  test('the flat 0.4 it replaces did not clear the bar at 640 dp', () {
    const old = 0.4;
    final cardBottom =
        640 - 640 * old + kSheetHeaderHeight + kSpotCardPhotoHeight;
    expect(cardBottom, greaterThan(640 - barClearance),
        reason: 'this is the bug: 60 dp of the card behind the nav bar');
  });

  test('larger text asks for more room', () {
    expect(rest(914.3, textScaleFactor: 1.5), greaterThan(rest(914.3)));
  });

  test('it never takes over the screen, or hides the map', () {
    expect(rest(400, textScaleFactor: 2.0), lessThanOrEqualTo(0.62));
    expect(rest(2000), greaterThanOrEqualTo(0.4));
  });

  test('the bar keeps its room even when the keyboard hides the padding', () {
    // Scaffold zeroes the body's bottom padding while the keyboard is up. The
    // sheet must not drop to 0.43 the moment the traveller taps search.
    const gestureInset = 11.0;
    final keyboardUp = placesSheetRestSize(
      screenHeight: 640,
      barClearance: gestureInset + kFloatingNavBarRoom,
    );
    expect(keyboardUp, closeTo(rest(640), 0.005));
  });

  test('an unmeasured screen keeps the old resting place', () {
    expect(rest(0), 0.4);
  });
}
