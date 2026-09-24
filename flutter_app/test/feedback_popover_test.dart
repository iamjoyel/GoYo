// The closed-test feedback popover. The network is swapped for a fake `send`
// so each test decides whether the server took the report.
import 'package:flutter/material.dart';
import 'package:flutter_app/services/feedback_service.dart';
import 'package:flutter_app/widgets/feedback_popover.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Send = Future<FeedbackOutcome> Function(FeedbackKind kind, String text);

Widget _host(_Send send) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => FeedbackPopover.show(
              context: context, screen: 'profile', send: send),
            child: const Text('Feedback'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester, _Send send) async {
  await tester.pumpWidget(_host(send));
  await tester.tap(find.text('Feedback'));
  await tester.pumpAndSettle();
}

SoftButton _sendButton(WidgetTester tester) => tester.widget<SoftButton>(
      find.widgetWithText(SoftButton, 'Send'),
    );

void main() {
  testWidgets('Send stays off until there is something to send',
      (tester) async {
    await _open(tester, (_, _) async => FeedbackOutcome.sent);

    expect(find.text('Send feedback'), findsOneWidget);
    expect(_sendButton(tester).onPressed, isNull);

    // Spaces are not a report.
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(_sendButton(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'The map froze');
    await tester.pump();
    expect(_sendButton(tester).onPressed, isNotNull);
  });

  testWidgets('a sent report says thanks, and Done closes it',
      (tester) async {
    await _open(tester, (_, _) async => FeedbackOutcome.sent);

    await tester.enterText(find.byType(TextField), 'The map froze');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(find.text('Thanks — we read every one.'), findsOneWidget);
    expect(find.text("Fixes show up in the next update's notes."),
        findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('Send feedback'), findsNothing);
    expect(find.text('Thanks — we read every one.'), findsNothing);
  });

  testWidgets('a refused-for-volume send says to wait, not to check wifi',
      (tester) async {
    await _open(tester, (_, _) async => FeedbackOutcome.tooMany);

    await tester.enterText(find.byType(TextField), 'One more thing');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Try again in a few minutes'), findsOneWidget);
    expect(find.textContaining('Check your connection'), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'One more thing');
  });

  testWidgets('a failed send says so and keeps what was typed',
      (tester) async {
    await _open(tester, (_, _) async => FeedbackOutcome.failed);

    await tester.enterText(find.byType(TextField), 'The map froze');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(
      find.text("Couldn't send that. Check your connection and try again."),
      findsOneWidget,
    );
    expect(find.text('Thanks — we read every one.'), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'The map froze');
    // Still there to try again.
    expect(_sendButton(tester).onPressed, isNotNull);
  });

  testWidgets('the chosen kind and the text reach send', (tester) async {
    FeedbackKind? sentKind;
    String? sentText;
    await _open(tester, (kind, text) async {
      sentKind = kind;
      sentText = text;
      return FeedbackOutcome.sent;
    });

    await tester.tap(find.text('Idea'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Offline maps, please');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    expect(sentKind, FeedbackKind.idea);
    expect(sentText, 'Offline maps, please');
  });

  testWidgets('a tap beside the card keeps a draft, but closes an empty one',
      (tester) async {
    await _open(tester, (_, _) async => FeedbackOutcome.sent);

    await tester.enterText(find.byType(TextField), 'Half a paragraph');
    await tester.pump();
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('Send feedback'), findsOneWidget);
    expect(find.text('Half a paragraph'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('Send feedback'), findsNothing);
  });
}
