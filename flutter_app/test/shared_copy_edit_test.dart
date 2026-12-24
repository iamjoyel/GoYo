import 'package:flutter/material.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_app/services/local_itinerary_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_trip.dart';

/// Changing a saved copy of a trip somebody shared without its area.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  final g = ItineraryGlobalState.instance;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The trip page, with the copy opened from the Saved list.
  Future<void> openCopy(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    g.clear();
    addTearDown(g.clear);
    await LocalItineraryStore.save(
      name: 'Skye in spring',
      payload: {'start_date': '2027-03-12', 'end_date': '2027-03-13'},
      plan: tripPlan(stay: false, times: false),
      sharedRef: 't-1',
    );
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SavedPage())));
    await settle(tester);
    await tester.tap(find.text('Saved'));
    await settle(tester);
    await tester.tap(find.text('Skye in spring'));
    await settle(tester);
    expect(find.text('Fairy Pools'), findsOneWidget);
  }

  testWidgets('a spot swiped away stays when the trip cannot be planned again',
      (tester) async {
    await openCopy(tester);
    await tester.drag(find.text('Fairy Pools'), const Offset(-800, 0));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Fairy Pools'), findsOneWidget);
    expect(find.textContaining('in Edit first'), findsOneWidget);
  });

  testWidgets('saved again, it is still a copy of a shared trip',
      (tester) async {
    await openCopy(tester);
    // The other "Saved" opens the list. This one is the trip's own.
    await tester.tap(find.descendant(
        of: find.byType(TripHeaderBar), matching: find.text('Saved')));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Skye, shorter');
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('Save')));
    await settle(tester);
    final saved = (await LocalItineraryStore.list()).first;
    expect(saved['name'], 'Skye, shorter');
    expect(saved['shared_ref'], 't-1');
  });

  test("a trip of one's own is not one", () {
    g.beginTrip(localSaveId: -1, sharedRef: 't-1');
    expect(g.activeSharedRef, 't-1');
    g.beginTrip(historyId: 4);
    expect(g.activeSharedRef, isNull);
  });
}
