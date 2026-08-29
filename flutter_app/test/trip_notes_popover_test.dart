// The trip's notes moved out of four stacked cards and into a popover the
// traveller opens. These tests stand in for the device check that could not be
// run: the installed build is Play-signed, so a locally-signed APK cannot be
// installed over it without uninstalling first and taking the user's saved
// spots with it.
import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/trip_notes_popover.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(List<TripNote> notes, GlobalKey anchorKey) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => ElevatedButton(
            key: anchorKey,
            onPressed: () => TripNotesPopover.show(
              context: context, notes: notes, anchorKey: anchorKey),
            child: const Text('Notes'),
          ),
        ),
      ),
    ),
  );
}

const _notes = [
  TripNote(
    icon: Icons.auto_fix_high_rounded,
    tint: Colors.teal,
    title: 'Your plan was adjusted',
    lines: ['shortened the visit to the museum'],
  ),
  TripNote(
    icon: Icons.event_busy_rounded,
    tint: Colors.amber,
    title: "Couldn't fit your must-sees",
    lines: ['Scott Monument — no room', 'Victoria Street — no room'],
  ),
];

void main() {
  testWidgets('every note reaches the traveller who opens it', (tester) async {
    final anchorKey = GlobalKey();
    await tester.pumpWidget(_host(_notes, anchorKey));

    // Nothing on screen until asked for -- that is the whole point.
    expect(find.text('Your plan was adjusted'), findsNothing);

    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    expect(find.text('About this trip'), findsOneWidget);
    expect(find.text('Your plan was adjusted'), findsOneWidget);
    expect(find.text("Couldn't fit your must-sees"), findsOneWidget);
    expect(find.text('shortened the visit to the museum'), findsOneWidget);
    expect(find.text('Scott Monument — no room'), findsOneWidget);
    expect(find.text('Victoria Street — no room'), findsOneWidget);
  });

  testWidgets('the close button dismisses it', (tester) async {
    final anchorKey = GlobalKey();
    await tester.pumpWidget(_host(_notes, anchorKey));
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    expect(find.text('About this trip'), findsNothing);
  });

  testWidgets('tapping outside dismisses it too', (tester) async {
    final anchorKey = GlobalKey();
    await tester.pumpWidget(_host(_notes, anchorKey));
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    // The scrim covers the whole screen; a corner is safely outside the card.
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(find.text('About this trip'), findsNothing);
  });

  testWidgets('a trip with nothing to say opens nothing', (tester) async {
    final anchorKey = GlobalKey();
    await tester.pumpWidget(_host(const [], anchorKey));

    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    expect(find.text('About this trip'), findsNothing);
  });
}
