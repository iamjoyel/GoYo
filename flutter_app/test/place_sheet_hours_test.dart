import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/models/place_hours.dart';
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_app/widgets/place_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The time on a spot card. It used to be one fixed window for every day and
/// could not be tapped; it now says today's hours once the week is in, falls
/// back to the usual hours when the week cannot be had, and opens all seven
/// days when tapped.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  WeekHours everyDay(String opens, String closes) => WeekHours.tryParse(jsonEncode({
        'days': List.generate(7, (d) => {'weekday': d, 'kind': 'open', 'opens': opens, 'closes': closes}),
      }))!;

  PlaceModel spot({String? opens, String? closes}) => PlaceModel(
        id: 7, latitude: 55.95, longitude: -3.19, placeName: 'Calton Hill',
        openingTime: opens, closingTime: closes);

  PlaceSheetDeps deps(Future<WeekHours?> Function(int) fetchHours, {List<int>? calls}) => PlaceSheetDeps(
        userEmail: 'ada@example.com',
        savedPlaceIds: <int>{},
        completedPlaceIds: <int>{},
        userRatings: <int, double>{},
        userLevel: () => 1,
        fetchPhotos: (_) async => [],
        uploadPhoto: (_) async => false,
        ratePlace: (_, _) async => null,
        claimVisit: (_) async => null,
        toggleSave: (_, _) async {},
        showSnack: (_) {},
        fetchHours: (id) {
          calls?.add(id);
          return fetchHours(id);
        },
      );

  Future<void> open(WidgetTester tester, PlaceModel place, PlaceSheetDeps d) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    showPlaceSheet(host, place, d);
    await tester.pumpAndSettle();
  }

  testWidgets("shows today's hours from the week, and a tap opens all seven days", (tester) async {
    final calls = <int>[];
    await open(tester, spot(opens: '09:00', closes: '17:00'),
        deps((_) async => everyDay('10:00', '16:00'), calls: calls));

    expect(calls, [7]); // asked once, as the sheet opened
    expect(find.text('Today 10:00 – 16:00'), findsOneWidget);
    expect(find.text('09:00 – 17:00'), findsNothing);

    await tester.tap(find.text('Today 10:00 – 16:00'));
    await tester.pumpAndSettle();
    expect(find.text('Opening hours'), findsOneWidget);
    for (final name in WeekHours.dayNames) {
      expect(find.text(name), findsOneWidget);
    }
    expect(calls, [7]); // the popover reused the week it already had
  });

  testWidgets('keeps the usual hours when the week cannot be loaded', (tester) async {
    await open(tester, spot(opens: '09:00', closes: '17:00'), deps((_) async => null));
    expect(find.text('09:00 – 17:00'), findsOneWidget);
  });

  testWidgets('a spot with only per-day hours now gets a line at all', (tester) async {
    await open(tester, spot(), deps((_) async => everyDay('11:00', '15:00')));
    expect(find.text('Today 11:00 – 15:00'), findsOneWidget);
  });

  testWidgets('an opening time alone keeps its line but offers no empty week', (tester) async {
    // The server cannot make a window from half of one, so all seven days come
    // back unlisted; a tap must not open a week that contradicts the line.
    final unlisted = WeekHours.tryParse(jsonEncode({
      'days': List.generate(7, (d) => {'weekday': d, 'kind': 'unlisted'}),
    }))!;
    await open(tester, spot(opens: '09:00'), deps((_) async => unlisted));
    expect(find.text('Opens 09:00'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    await tester.tap(find.text('Opens 09:00'));
    await tester.pumpAndSettle();
    expect(find.text('Opening hours'), findsNothing);
  });

  testWidgets('a spot with no hours anywhere shows no line', (tester) async {
    await open(tester, spot(), deps((_) async => null));
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    expect(find.textContaining('Today'), findsNothing);
  });
}
