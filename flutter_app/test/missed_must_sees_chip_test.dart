import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/saved_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The trip summary's last chip (QA A-04).
///
/// It read "17 left out" in `Icons.error_outline_rounded` and could not be
/// opened. The 17 was every place the planner considered and did not use —
/// what `_missedMustSeeLines`'s own comment calls "the planner working, not
/// something a traveller needs to read". The chip now counts what they asked
/// for by name, and opens the notes that list those by name.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pumpChip(
    WidgetTester tester, {
    required int count,
    VoidCallback? onTap,
  }) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(
        body: Center(
          child: MissedMustSeesChip(count: count, onTap: onTap ?? () {}),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('a trip that fitted everything says nothing', (tester) async {
    await pumpChip(tester, count: 0);

    expect(find.byType(SoftPill), findsNothing);
    expect(find.textContaining('fit'), findsNothing);
  });

  testWidgets('one missed must-see reads as one', (tester) async {
    await pumpChip(tester, count: 1);

    expect(find.text("1 must-see didn't fit"), findsOneWidget);
  });

  testWidgets('two read as two', (tester) async {
    await pumpChip(tester, count: 2);

    expect(find.text("2 must-sees didn't fit"), findsOneWidget);
  });

  testWidgets('it is a notice, not an error', (tester) async {
    await pumpChip(tester, count: 1);

    expect(find.byIcon(Icons.error_outline_rounded), findsNothing,
        reason: 'a spot that did not fit is not a failure to report in red');
    // The same icon as the "Couldn't fit your must-sees" note it opens.
    expect(find.byIcon(Icons.event_busy_rounded), findsOneWidget);
  });

  testWidgets('tapping it opens the notes', (tester) async {
    var opened = 0;
    await pumpChip(tester, count: 1, onTap: () => opened++);

    await tester.tap(find.text("1 must-see didn't fit"));
    await tester.pump();

    expect(opened, 1, reason: 'the old chip could not be opened at all');
  });
}
