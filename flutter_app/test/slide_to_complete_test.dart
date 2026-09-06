import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/slide_to_complete.dart';

import 'support/contrast.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 320, child: child),
        ),
      ),
    );

void main() {
  testWidgets('partial drag snaps back and does not complete', (tester) async {
    var fired = 0;
    await tester.pumpWidget(_wrap(SlideToComplete(
      label: 'SLIDE TO COMPLETE',
      onCompleted: () async {
        fired++;
        return true;
      },
    )));

    // Drag the thumb only half way.
    final thumb = find.byIcon(Icons.flag_rounded);
    await tester.drag(thumb, const Offset(120, 0));
    await tester.pumpAndSettle();

    expect(fired, 0, reason: 'half drag must not complete');
    // Thumb snapped back: label visible again (opacity animates back to 1).
    expect(find.text('SLIDE TO COMPLETE'), findsOneWidget);
  });

  testWidgets('full drag fires onCompleted once', (tester) async {
    var fired = 0;
    await tester.pumpWidget(_wrap(SlideToComplete(
      label: 'SLIDE TO COMPLETE',
      onCompleted: () async {
        fired++;
        return true;
      },
    )));

    final thumb = find.byIcon(Icons.flag_rounded);
    await tester.drag(thumb, const Offset(400, 0)); // past the end
    await tester.pumpAndSettle();

    expect(fired, 1, reason: 'full drag must complete exactly once');
  });

  testWidgets('rejected claim snaps the thumb back so user can retry',
      (tester) async {
    var attempts = 0;
    await tester.pumpWidget(_wrap(SlideToComplete(
      label: 'SLIDE TO COMPLETE',
      onCompleted: () async {
        attempts++;
        return false; // e.g. server said "too far away"
      },
    )));

    final thumb = find.byIcon(Icons.flag_rounded);
    await tester.drag(thumb, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    // Snapped back: full drag is possible again.
    await tester.drag(thumb, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(attempts, 2, reason: 'after a rejection the slider must be usable again');
  });

  /// The bug every test above walked straight past.
  ///
  /// They all check what the slider DOES -- drags, snaps back, fires once --
  /// and none of them looked at what it PAINTS. So when the track moved to
  /// GoYo.inverseSurface, which is a near-white panel in dark mode, and the
  /// label kept the widget's `Colors.white` default, the whole suite stayed
  /// green while the only instruction on the spot card was white on white.
  ///
  /// Behaviour and appearance are both the widget's job.
  testWidgets('what it paints can be read in both themes', (tester) async {
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final theme = dark ? 'dark' : 'light';

      await tester.pumpWidget(_wrap(SlideToComplete(
        label: 'SLIDE TO COMPLETE',
        onCompleted: () async => true,
      )));

      final fills = tester
          .widgetList<Container>(find.byType(Container))
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .where((d) => d.color != null)
          .toList();
      // The track is the opaque rounded rectangle; the progress bar behind
      // the thumb is the translucent one, and the thumb is the circle.
      final track = fills
          .firstWhere((d) => d.shape != BoxShape.circle && d.color!.a == 1.0)
          .color!;
      final thumb =
          fills.firstWhere((d) => d.shape == BoxShape.circle).color!;

      final label =
          tester.widget<Text>(find.text('SLIDE TO COMPLETE')).style!.color!;
      final flag = tester.widget<Icon>(find.byIcon(Icons.flag_rounded)).color!;

      expect(contrast(label, track), greaterThanOrEqualTo(4.5),
          reason: 'In $theme mode the label is '
              '${contrast(label, track).toStringAsFixed(2)}:1 on its own '
              'track. This is the instruction telling the traveller what to '
              'do with the control.');
      expect(contrast(flag, thumb), greaterThanOrEqualTo(4.5),
          reason: 'In $theme mode the thumb icon is '
              '${contrast(flag, thumb).toStringAsFixed(2)}:1 on the thumb.');
      expect(contrast(track, GoYo.card), greaterThanOrEqualTo(3.0),
          reason: 'In $theme mode the track is '
              '${contrast(track, GoYo.card).toStringAsFixed(2)}:1 against the '
              'sheet it sits on, so the control has no edge.');
    }
  });

  testWidgets('the busy spinner is visible on the thumb', (tester) async {
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      await tester.pumpWidget(_wrap(SlideToComplete(
        label: 'SLIDE TO COMPLETE',
        busy: true,
        onCompleted: () async => true,
      )));

      final thumb = tester
          .widgetList<Container>(find.byType(Container))
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.shape == BoxShape.circle)
          .color!;
      final spinner = tester
          .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator))
          .color!;

      expect(contrast(spinner, thumb), greaterThanOrEqualTo(4.5),
          reason: 'The claim is in flight and the spinner is the only sign '
              'of it; in ${dark ? 'dark' : 'light'} mode it is '
              '${contrast(spinner, thumb).toStringAsFixed(2)}:1.');
    }
  });

  tearDown(() => GoYo.dark = false);

  testWidgets('disabled slider ignores drags', (tester) async {
    var fired = 0;
    await tester.pumpWidget(_wrap(SlideToComplete(
      label: 'SIGN IN TO COMPLETE',
      enabled: false,
      onCompleted: () async {
        fired++;
        return true;
      },
    )));

    final thumb = find.byIcon(Icons.flag_rounded);
    await tester.drag(thumb, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(fired, 0, reason: 'disabled slider must not complete');
  });
}
