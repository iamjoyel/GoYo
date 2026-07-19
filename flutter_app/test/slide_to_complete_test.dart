import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/widgets/slide_to_complete.dart';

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
