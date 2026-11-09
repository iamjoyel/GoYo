import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/itinerary_wizard.dart';
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// "Selecting public transit silently creates a driving itinerary."
///
/// The chip sent "bus", which the planner did not know, so it planned by car
/// and nothing said so. The planner's word is "transit" (it still reads "bus"
/// from builds up to 48), and GoYo has no timetables, so transit times are
/// estimates -- the traveller is told so where they pick it, and the trip's
/// travel badges stop calling every hop a drive.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<List<String>> pumpChoice(WidgetTester tester, String selected) async {
    final picked = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(
        body: SingleChildScrollView(
          child: TravelModeChoice(selected: selected, onChanged: picked.add),
        ),
      ),
    ));
    await tester.pump();
    return picked;
  }

  group('TravelModeChoice', () {
    testWidgets('Public transit sends the planner\'s own word, transit',
        (tester) async {
      final picked = await pumpChoice(tester, 'driving');
      await tester.tap(find.text('Public transit'));
      expect(picked, ['transit']);
    });

    testWidgets('every choice sends a mode the planner accepts',
        (tester) async {
      final picked = await pumpChoice(tester, 'driving');
      for (final label in [
        'Own / rental car',
        'Public transit',
        'On foot',
        'Cycling',
      ]) {
        await tester.tap(find.text(label));
      }
      // backend/itinerary/requirements.py TRAVEL_MODES
      expect(picked, ['driving', 'transit', 'walking', 'cycling']);
    });

    testWidgets('choosing transit says its times are estimates',
        (tester) async {
      await pumpChoice(tester, 'transit');
      expect(find.byType(SoftNotice), findsOneWidget);
      expect(find.text(transitEstimateNotice), findsOneWidget);
      expect(transitEstimateNotice.toLowerCase(), contains('estimate'));
      expect(transitEstimateNotice.toLowerCase(), contains('timetable'));
    });

    testWidgets('a routed mode carries no notice', (tester) async {
      await pumpChoice(tester, 'driving');
      expect(find.byType(SoftNotice), findsNothing);
    });

    testWidgets('a trip state left on "bus" still shows transit as chosen',
        (tester) async {
      await pumpChoice(tester, 'bus');
      expect(find.text(transitEstimateNotice), findsOneWidget);
    });
  });

  test('the wizard payload carries transit through untouched', () {
    final payload = buildItineraryPlanPayload(
      areaName: 'Edinburgh',
      areaOsmType: 'relation',
      areaOsmId: 20983,
      areaBbox: const [55.9, 55.98, -3.3, -3.1],
      startDate: DateTime(2026, 7, 1),
      endDate: DateTime(2026, 7, 1),
      dayStartTimes: const [TimeOfDay(hour: 9, minute: 0)],
      dayEndTimes: const [TimeOfDay(hour: 18, minute: 0)],
      dayStartLocs: const [null],
      dayEndLocs: const [null],
      startLocation: const {'lat': 55.95, 'lon': -3.2, 'name': 'Base'},
      endLocation: const {'lat': 55.95, 'lon': -3.2, 'name': 'Base'},
      pace: 'balanced',
      travelMode: 'transit',
      budgetLevel: 'medium',
      interests: const {},
      environments: const {},
      environmentInterests: const {},
      party: 'solo',
      travelNeeds: const {},
      mustSeeIds: const {},
      selectedIds: const {},
      avoidIds: const {},
      includeMeals: true,
      structured: false,
      extraBufferMinutes: 0,
    );
    expect(payload['travel_mode'], 'transit');
  });

  group('restoreTripAnswers', () {
    // Rebuilds (remove a spot, reorder) send the global travel mode. If
    // reopening a saved trip leaves it at its 'driving' default, a transit
    // trip edited after an app restart is quietly re-planned by car.
    setUp(() => ItineraryGlobalState.instance.travelMode = 'driving');

    test('a reopened transit trip keeps planning by transit', () {
      restoreTripAnswers({'travel_mode': 'transit'});
      expect(ItineraryGlobalState.instance.travelMode, 'transit');
    });

    test('a trip saved by a build that sent "bus" comes back as transit', () {
      restoreTripAnswers({'travel_mode': 'bus'});
      expect(ItineraryGlobalState.instance.travelMode, 'transit');
    });

    test('a payload with no mode leaves the current one alone', () {
      ItineraryGlobalState.instance.travelMode = 'walking';
      restoreTripAnswers({'pace': 'relaxed'});
      expect(ItineraryGlobalState.instance.travelMode, 'walking');
    });
  });

  group('legTravelMode', () {
    ItineraryLeg leg({String? mode}) =>
        ItineraryLeg(type: 'travel', distanceKm: 2.0, durationMinutes: 17, mode: mode);

    test('a v2 leg with no mode of its own takes the plan\'s', () {
      expect(legTravelMode(leg(), const {'travel_mode': 'transit'}), 'transit');
      expect(legTravelMode(leg(), const {'travel_mode': 'walking'}), 'walking');
    });

    test('a leg that names its mode keeps it', () {
      expect(legTravelMode(leg(mode: 'walking'), const {'travel_mode': 'transit'}),
          'walking');
    });

    test('with nothing to go on it stays unknown, not "driving"', () {
      expect(legTravelMode(leg(), null), isNull);
      expect(legTravelMode(leg(), const {}), isNull);
    });
  });
}
