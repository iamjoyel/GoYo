import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/action_popover.dart';
import 'package:flutter_test/flutter_test.dart';

/// The chat's context menu. What matters is not that it looks like iOS but
/// that the safety properties hold: destructive actions are marked and last,
/// the backdrop can dismiss it, and reduced motion is honoured.
void main() {
  // The card scrolls when a long list does not fit. A short one opened low on
  // a phone with a navigation bar must keep its full height all the same.
  testWidgets('a short menu near the bottom of the screen is not squeezed',
      (tester) async {
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      host = c;
      return const SizedBox.expand();
    })));
    for (final y in [700.0, 760.0, 790.0, 796.0, 860.0]) {
      ActionPopover.show(
        context: host,
        anchorPoint: Offset(200, y),
        actions: [
          PopoverAction(
              icon: Icons.flag_outlined, label: 'Only one', onSelected: () {}),
        ],
      );
      await tester.pumpAndSettle();
      final list = tester.state<ScrollableState>(find.ancestor(
          of: find.text('Only one'), matching: find.byType(Scrollable)).first);
      expect(list.position.maxScrollExtent, 0, reason: 'anchored at $y');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
    }
  });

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

  group('the two defects reported from the device', () {
    testWidgets('labels carry no underline', (tester) async {
      // Reported as "remove the underline from the context menu options".
      // It was not styling: without a Material ancestor Flutter paints its
      // debug double underline under every Text. The popover is wrapped in a
      // transparent Material now, and each label states decoration.none.
      await open(tester, [act('Reply'), act('Delete', destructive: true)]);
      for (final label in ['Reply', 'Delete']) {
        final style = tester.widget<Text>(find.text(label)).style!;
        expect(style.decoration, TextDecoration.none, reason: label);
      }
      expect(find.byType(Material), findsWidgets,
          reason: 'the missing ancestor was the actual cause');
    });

    testWidgets('an action that opens a dialog does not leave the card behind',
        (tester) async {
      // Reported as the menu staying open after Delete. Delete opens a confirm
      // dialog, and that dialog used to be pushed while the popover was still
      // animating out — leaving the card sitting underneath it. Reproduced
      // here by having the action push a dialog, exactly as Delete does.
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: SizedBox());
        }),
      ));

      final done = ActionPopover.show(context: ctx, actions: [
        PopoverAction(
          icon: Icons.delete,
          label: 'Delete',
          destructive: true,
          onSelected: () => showDialog<void>(
            context: ctx,
            builder: (_) => const AlertDialog(
                title: Text('Delete this message?')),
          ),
        ),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await done;
      await tester.pumpAndSettle();

      expect(find.text('Delete this message?'), findsOneWidget,
          reason: 'the action still has to run');
      expect(find.text('Delete'), findsNothing,
          reason: 'and the card must not still be underneath it');
    });
  });

  group('lifting the pressed item', () {
    testWidgets('the lifted copy is drawn at its original rect',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: SizedBox());
        }),
      ));

      const rect = Rect.fromLTWH(40, 300, 200, 60);
      final shown = ActionPopover.show(
        context: ctx,
        liftedRect: rect,
        liftedChild: const SizedBox(
            width: 200, height: 60, child: Text('the pressed message')),
        actions: [act('Reply')],
      );
      await tester.pumpAndSettle();

      // Staying where it sits is the whole point — redrawing it elsewhere
      // would leave the person hunting for what they pressed.
      expect(find.text('the pressed message'), findsOneWidget);
      // VERTICAL position is what has to match: that is what keeps the
      // message where the finger left it. Horizontal placement is delegated
      // to the child's own alignment, exactly as in the conversation —
      // pinning it to the measured rect re-laid the bubble under tighter
      // constraints and wrapped a one-line message onto two.
      //
      // A few pixels of tolerance because the lift scales the copy very
      // slightly about its centre. That nudge IS the lift.
      final at = tester.getTopLeft(find.text('the pressed message'));
      expect(at.dy, closeTo(rect.top, 4));

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await shown;
    });

    testWidgets('the card avoids covering the lifted item', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: SizedBox());
        }),
      ));

      const rect = Rect.fromLTWH(40, 120, 200, 60);
      final shown = ActionPopover.show(
        context: ctx,
        liftedRect: rect,
        liftedChild: const SizedBox(width: 200, height: 60),
        actions: [act('Reply'), act('Copy')],
      );
      await tester.pumpAndSettle();

      // Near the top of the screen there is room below, so the card goes
      // below rather than over the message it belongs to.
      expect(tester.getTopLeft(find.text('Reply')).dy,
          greaterThanOrEqualTo(rect.bottom));

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await shown;
    });
  });

  testWidgets('a row given a leading widget shows it in place of the glyph',
      (tester) async {
    // The maps chooser shows each app's own icon; a glyph would make every
    // row look the same.
    await open(tester, [
      PopoverAction(
        icon: Icons.map,
        leading: const SizedBox(key: ValueKey('app-icon')),
        label: 'Waze',
        onSelected: () {},
      ),
      act('Reply'),
    ]);
    expect(find.byKey(const ValueKey('app-icon')), findsOneWidget);
    expect(find.byIcon(Icons.map), findsNothing);
    // A row without one is exactly as before.
    expect(find.byIcon(Icons.circle), findsOneWidget);
    expect(
        tester.widget<Icon>(find.byIcon(Icons.circle)).size, GoYoIconSize.regular);
  });
}
