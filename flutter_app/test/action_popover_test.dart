import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/action_popover.dart';
import 'package:flutter_test/flutter_test.dart';

/// The chat's context menu. What matters is not that it looks like iOS but
/// that the safety properties hold: destructive actions are marked and last,
/// the backdrop can dismiss it, and reduced motion is honoured.
void main() {
  Future<void> open(
    WidgetTester tester,
    List<PopoverAction> actions, {
    bool reduceMotion = false,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () =>
                    ActionPopover.show(context: context, actions: actions),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  PopoverAction act(String label,
          {bool destructive = false, VoidCallback? onSelected}) =>
      PopoverAction(
        icon: Icons.circle,
        label: label,
        destructive: destructive,
        onSelected: onSelected ?? () {},
      );

  testWidgets('every action is visible at once, not behind an overflow',
      (tester) async {
    // The bug this replaced: Android's selection toolbar buried the app's own
    // actions behind a chevron once the OEM added its PROCESS_TEXT handlers.
    await open(tester, [
      act('Like'), act('Reply'), act('Copy'), act('Edit'),
      act('Report'), act('Delete', destructive: true),
    ]);
    for (final label in ['Like', 'Reply', 'Copy', 'Edit', 'Report', 'Delete']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('a destructive action is red and the others are not',
      (tester) async {
    await open(tester, [act('Reply'), act('Delete', destructive: true)]);

    Color colourOf(String label) =>
        tester.widget<Text>(find.text(label)).style!.color!;

    expect(colourOf('Delete'), GoYo.danger,
        reason: 'red is what stops Delete being hit by reflex');
    expect(colourOf('Reply'), isNot(GoYo.danger));
  });

  testWidgets('the destructive action sits last', (tester) async {
    await open(tester, [act('Reply'), act('Copy'),
                        act('Delete', destructive: true)]);
    final delete = tester.getCenter(find.text('Delete'));
    for (final safe in ['Reply', 'Copy']) {
      expect(tester.getCenter(find.text(safe)).dy, lessThan(delete.dy),
          reason: 'the finger should pass everything safe to reach Delete');
    }
  });

  testWidgets('choosing an action runs it and closes the card',
      (tester) async {
    var ran = 0;
    await open(tester, [act('Reply', onSelected: () => ran++)]);
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    expect(ran, 1);
    expect(find.text('Reply'), findsNothing, reason: 'it should dismiss');
  });

  testWidgets('tapping the backdrop dismisses without running anything',
      (tester) async {
    var ran = 0;
    await open(tester, [act('Delete', destructive: true,
        onSelected: () => ran++)]);
    // Well away from the card — a mis-tap outside must never fire an action,
    // least of all the destructive one.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(ran, 0);
    expect(find.text('Delete'), findsNothing);
  });

  testWidgets('it opens under reduced motion too', (tester) async {
    // Reduced motion means a gentler arrival, not a missing menu.
    await open(tester, [act('Reply'), act('Delete', destructive: true)],
        reduceMotion: true);
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('each row carries a leading icon for scanning', (tester) async {
    await open(tester, [act('Reply'), act('Copy')]);
    // Two rows, two glyphs — the column of icons is what makes the list
    // scannable by shape rather than by reading each word.
    expect(find.byIcon(Icons.circle), findsNWidgets(2));
  });

  testWidgets('a value set in onSelected is readable after the await',
      (tester) async {
    // The report flows depend on exactly this: show(), await it, then read a
    // variable the chosen action assigned. If the callback ran after the
    // future completed, the caller would silently see null and the report
    // would never be filed.
    String? picked;
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold(body: SizedBox());
      }),
    ));

    final done = ActionPopover.show(context: ctx, actions: [
      PopoverAction(
          icon: Icons.flag,
          label: 'Harassment',
          onSelected: () => picked = 'Harassment'),
    ]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Harassment'));
    await tester.pumpAndSettle();
    await done;

    expect(picked, 'Harassment');
  });
}
