import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';

/// A button's label must take the button's colour.
///
/// This exists because it didn't. Every `GoYoType` step carries a colour, and
/// `Text.style` merges OVER the `DefaultTextStyle` a button builds from its
/// `foregroundColor` — so a label styled with a bare token ignores the button
/// it is sitting in. On the device that produced a filled button rendering
/// `#0B1F2A` text on a `#0B1F2A` fill: 1.0:1, an entirely blank button, with
/// the icon beside it still correctly dark-on-teal because icons take the
/// foreground through `IconTheme` instead.
///
/// The source rule in design_tokens_test can only see spelling. This checks
/// the actual resolved colour, which is the thing that was wrong.
void main() {
  /// The colour `Text` actually renders with, after the button's
  /// DefaultTextStyle and the label's own style have been merged.
  Color renderedLabelColour(WidgetTester tester) {
    final text = tester.widget<Text>(find.text('Continue'));
    final defaultStyle = DefaultTextStyle.of(
      tester.element(find.text('Continue')),
    ).style;
    return defaultStyle.merge(text.style).color!;
  }

  Future<void> pumpButton(WidgetTester tester, TextStyle labelStyle) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: GoYo.ctaFill,
              foregroundColor: GoYo.onCta,
            ),
            onPressed: () {},
            child: Text('Continue', style: labelStyle),
          ),
        ),
      ),
    ));
  }

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';

    testWidgets('$theme: a label styled with inheritsColour takes the '
        'button\'s foreground', (tester) async {
      GoYo.dark = dark;
      await pumpButton(tester, GoYoType.strong.inheritsColour);

      expect(renderedLabelColour(tester), GoYo.onCta,
          reason: 'The button states its foreground once; the label must not '
              'quietly override it.');
    });

    testWidgets('$theme: the type step still applies', (tester) async {
      GoYo.dark = dark;
      await pumpButton(tester, GoYoType.strong.inheritsColour);

      final text = tester.widget<Text>(find.text('Continue'));
      expect(text.style!.fontSize, GoYoType.strong.fontSize,
          reason: 'Dropping the colour must not drop the scale with it.');
      expect(text.style!.fontWeight, GoYoType.strong.fontWeight);
      expect(text.style!.color, isNull,
          reason: 'No colour of its own is the whole point — that is what '
              'lets the button, including its DISABLED foreground, win.');
    });
  }

  testWidgets('a bare token really does override the button — the bug', (tester) async {
    // Pinned deliberately. If Flutter ever changes this merge order, the fix
    // above becomes unnecessary and this test is where that shows up, rather
    // than in a report about invisible buttons.
    GoYo.dark = false;
    await pumpButton(tester, GoYoType.strong);

    expect(renderedLabelColour(tester), GoYo.ink);
    expect(GoYo.ink, GoYo.ctaFill,
        reason: 'In light mode the ink and the CTA fill are the same colour, '
            'which is why the label vanished completely rather than merely '
            'looking wrong.');
  });

  tearDown(() => GoYo.dark = false);
}
