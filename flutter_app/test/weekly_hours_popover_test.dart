import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/models/place_hours.dart';
import 'package:flutter_app/widgets/weekly_hours_popover.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tapping the time on a spot card opens its week, in the house info popover
/// (the TripNotesPopover pattern): seven days, today marked, and a load that
/// fails says so -- it is never passed off as the hours.
WeekHours _week(Map<int, Map<String, dynamic>> overrides, {int? lastEntry}) => WeekHours.tryParse(jsonEncode({
      'days': List.generate(
          7, (d) => overrides[d] ?? {'weekday': d, 'kind': 'open', 'opens': '09:00', 'closes': '17:00'}),
      'last_admission_minutes': lastEntry,
    }))!;

// 2026-11-10 is a Tuesday.
DateTime _tuesday() => DateTime(2026, 11, 10, 12);

Widget _host({
  required Future<WeekHours?> Function() load,
  WeekHours? initial,
  String? usualHours,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () => WeeklyHoursPopover.show(
              context: context,
              load: load,
              initial: initial,
              usualHours: usualHours,
              now: _tuesday,
            ),
            child: const Text('Hours'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('shows all seven days, Monday first, as the server resolved them', (tester) async {
    final week = _week({
      0: {'weekday': 0, 'kind': 'closed'},
      2: {'weekday': 2, 'kind': 'open', 'opens': '10:00', 'closes': '14:00'},
      6: {'weekday': 6, 'kind': 'unlisted'},
    }, lastEntry: 45);
    await tester.pumpWidget(_host(load: () async => week, initial: week));
    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();

    expect(find.text('Opening hours'), findsOneWidget);
    for (final name in WeekHours.dayNames) {
      expect(find.text(name), findsOneWidget);
    }
    // Days run top to bottom from Monday.
    final ys = WeekHours.dayNames.map((n) => tester.getTopLeft(find.text(n)).dy).toList();
    expect(ys, [...ys]..sort());
    expect(find.text('Closed'), findsOneWidget);
    expect(find.text('10:00 – 14:00'), findsOneWidget);
    expect(find.text('Hours not listed'), findsOneWidget);
    expect(find.text('09:00 – 17:00'), findsNWidgets(4)); // Tue, Thu, Fri, Sat
    expect(find.text('Last entry 45 min before closing'), findsOneWidget);
  });

  testWidgets('today is marked, for sight and for screen readers', (tester) async {
    final week = _week({});
    await tester.pumpWidget(_host(load: () async => week, initial: week));
    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();

    final tuesday = tester.widget<Text>(find.text('Tuesday'));
    final monday = tester.widget<Text>(find.text('Monday'));
    expect(tuesday.style!.fontWeight, FontWeight.w800);
    expect(monday.style!.fontWeight, isNot(FontWeight.w800));
    expect(find.bySemanticsLabel(RegExp(r'^Tuesday, today, 09:00 to 17:00$')), findsOneWidget);
  });

  testWidgets('loads the week when it was not ready yet', (tester) async {
    final done = Completer<WeekHours?>();
    await tester.pumpWidget(_host(load: () => done.future));
    await tester.tap(find.text('Hours'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('09:00 – 17:00'), findsNothing);
    expect(find.text('Monday'), findsOneWidget); // the frame is already there

    done.complete(_week({}));
    await tester.pumpAndSettle();
    expect(find.text('09:00 – 17:00'), findsNWidgets(7));
  });

  testWidgets('a failed load says so, keeps the usual hours, and can try again', (tester) async {
    var calls = 0;
    await tester.pumpWidget(_host(
      usualHours: '09:00 – 17:00',
      load: () async => ++calls == 1 ? null : _week({0: {'weekday': 0, 'kind': 'closed'}}),
    ));
    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();

    expect(find.text("Couldn't load this week's hours"), findsOneWidget);
    expect(find.text('Usual hours 09:00 – 17:00'), findsOneWidget);
    expect(find.text('Closed'), findsNothing); // nothing invented

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Closed'), findsOneWidget);
    expect(find.text("Couldn't load this week's hours"), findsNothing);
  });

  testWidgets('large text and a short screen fit: no overflow, the days scroll', (tester) async {
    // A phone held sideways (about 360 dp tall) with the text at 1.6x.
    tester.view.physicalSize = const Size(2340, 1080);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final week = _week({2: {'weekday': 2, 'kind': 'open', 'opens': '10:00', 'closes': '14:00'}}, lastEntry: 45);
    await tester.pumpWidget(_host(load: () async => week, initial: week));
    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Monday'), findsOneWidget);
    // The card stays on the screen; the rest of the week is a scroll away.
    final card = tester.getRect(find.text('Opening hours'));
    expect(card.top, greaterThanOrEqualTo(0));
    await tester.scrollUntilVisible(find.text('Last entry 45 min before closing'), 80,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('Last entry 45 min before closing'), findsOneWidget);
  });

  testWidgets('closes from the button, the scrim and Back', (tester) async {
    final week = _week({});
    await tester.pumpWidget(_host(load: () async => week, initial: week));

    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Opening hours'), findsNothing);

    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('Opening hours'), findsNothing);

    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Opening hours'), findsNothing);
  });
}
