import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The itinerary's "Your trip" header (QA A-11). Its title used to be the only
/// flexible thing in a row of fixed-width buttons, so on a 360 dp phone it was
/// the part that gave: "Your…".
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pumpHeader(
    WidgetTester tester, {
    required double width,
    double textScale = 1.0,
    bool hasNotes = true,
  }) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: TripHeaderBar(
                hasNotes: hasNotes,
                saved: false,
                onNotes: () {},
                onSave: () {},
                onEdit: () {},
                onFullMap: () {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  /// How wide "Your trip" is with nothing squeezing it.
  double titleWidth(WidgetTester tester) =>
      tester.getSize(find.text('Your trip')).width;

  testWidgets('the title keeps its full width on a 360 dp phone',
      (tester) async {
    await pumpHeader(tester, width: 371); // 411 dp phone, inside the gutters
    final roomy = titleWidth(tester);

    await pumpHeader(tester, width: 320); // 360 dp phone

    expect(titleWidth(tester), roomy,
        reason: 'the heading used to ellipsise to "Your…" here');
    expect(tester.takeException(), isNull);
  });

  testWidgets('with room, the actions sit on the title line', (tester) async {
    await pumpHeader(tester, width: 371, hasNotes: false);

    final title = tester.getRect(find.text('Your trip'));
    final save = tester.getRect(find.text('Save'));
    expect(save.center.dy, closeTo(title.center.dy, 8));
  });

  testWidgets('without room, the actions move below the title',
      (tester) async {
    await pumpHeader(tester, width: 320);

    final title = tester.getRect(find.text('Your trip'));
    final save = tester.getRect(find.text('Save'));
    expect(save.top, greaterThanOrEqualTo(title.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 200 % text the title is still whole', (tester) async {
    await pumpHeader(tester, width: 371, textScale: 1.0);
    final unscaled = titleWidth(tester);

    await pumpHeader(tester, width: 320, textScale: 2.0);

    expect(titleWidth(tester), greaterThan(unscaled),
        reason: 'the heading scales up rather than being cut');
    expect(tester.takeException(), isNull);
  });

  testWidgets('every action says what it is, including the icon-only one',
      (tester) async {
    await pumpHeader(tester, width: 320);

    for (final label in ['Trip notes', 'Save', 'Edit', 'Full']) {
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
    }
  });
}
