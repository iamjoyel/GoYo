import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';

/// Three gestures share one bubble, and gesture conflicts fail silently — the
/// widget builds, the app runs, and a swipe simply does nothing. These pin the
/// behaviour that has no other way of being noticed until someone complains.
void main() {
  Map<String, dynamic> msg({
    bool mine = false,
    String text = 'see you at six',
    Map<String, dynamic>? replyTo,
    int likes = 0,
    bool likedByMe = false,
    String? audioUrl,
  }) =>
      {
        'id': 7,
        'mine': mine,
        'text': text,
        'created_at': '2026-08-14 14:32:10',
        'reply_to': replyTo,
        'likes': likes,
        'liked_by_me': likedByMe,
        'audio_url': ?audioUrl,
      };

  Future<void> pump(
    WidgetTester tester,
    Map<String, dynamic> m, {
    bool selecting = false,
    VoidCallback? onReply,
    VoidCallback? onLike,
    VoidCallback? onMenu,
    VoidCallback? onExit,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: m,
          peerKey: null,
          selecting: selecting,
          onReply: onReply ?? () {},
          onLike: onLike ?? () {},
          onMenu: onMenu ?? () {},
          onExitSelection: onExit ?? () {},
        ),
      ),
    ));
  }

  group('swipe to reply', () {
    testWidgets('a full swipe fires reply once', (tester) async {
      var replies = 0;
      await pump(tester, msg(), onReply: () => replies++);
      await tester.drag(find.byType(MessageBubble), const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(replies, 1);
    });

    testWidgets('a short swipe does not', (tester) async {
      var replies = 0;
      await pump(tester, msg(), onReply: () => replies++);
      // Under the 56px threshold: an accidental brush while scrolling must
      // not silently attach a quote to the composer.
      await tester.drag(find.byType(MessageBubble), const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(replies, 0);
    });

    testWidgets('swiping the other way still replies', (tester) async {
      var replies = 0;
      await pump(tester, msg(mine: true), onReply: () => replies++);
      await tester.drag(find.byType(MessageBubble), const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(replies, 1);
    });

    testWidgets('the bubble returns to rest after the swipe', (tester) async {
      await pump(tester, msg());
      final before = tester.getTopLeft(find.text('see you at six'));
      await tester.drag(find.byType(MessageBubble), const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('see you at six')), before);
    });
  });

  group('the other two gestures', () {
    testWidgets('double-tap likes', (tester) async {
      var likes = 0;
      await pump(tester, msg(), onLike: () => likes++);
      await tester.tap(find.byType(MessageBubble));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(likes, 1);
    });

    testWidgets('long-press opens the menu, and does not also like',
        (tester) async {
      var menus = 0, likes = 0;
      await pump(tester, msg(), onMenu: () => menus++, onLike: () => likes++);
      await tester.longPress(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(menus, 1);
      expect(likes, 0);
    });
  });

  group('selection mode', () {
    testWidgets('renders selectable text and gives up its gestures',
        (tester) async {
      var replies = 0, menus = 0;
      await pump(tester, msg(),
          selecting: true, onReply: () => replies++, onMenu: () => menus++);
      expect(find.byType(SelectableText), findsOneWidget);

      // A drag here has to move selection handles, so the bubble must not
      // steal it to swipe — and a long-press must extend the selection
      // rather than reopen the menu underneath it.
      //
      // warnIfMissed is off because missing is the expected outcome: there is
      // no GestureDetector to hit in this mode. The assertions still
      // discriminate — were one present, the drag would land and reply.
      await tester.drag(find.byType(MessageBubble), const Offset(80, 0),
          warnIfMissed: false);
      await tester.longPress(find.byType(MessageBubble), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(replies, 0);
      expect(menus, 0);
    });

    testWidgets('offers a way back out', (tester) async {
      var exits = 0;
      await pump(tester, msg(), selecting: true, onExit: () => exits++);
      await tester.tap(find.text('Done selecting'));
      await tester.pumpAndSettle();
      expect(exits, 1);
    });

    testWidgets('normal bubbles are not selectable', (tester) async {
      await pump(tester, msg());
      expect(find.byType(SelectableText), findsNothing);
    });
  });

  group('what the bubble shows', () {
    testWidgets('a quoted reply appears above the message', (tester) async {
      await pump(
          tester,
          msg(replyTo: {
            'id': 3,
            'mine': true,
            'text': 'are you around Friday?',
            'voice': false,
          }));
      expect(find.text('are you around Friday?'), findsOneWidget);
      expect(find.text('You'), findsOneWidget);
    });

    testWidgets('a quoted voice note is labelled, not blank', (tester) async {
      await pump(
          tester,
          msg(replyTo: {
            'id': 3,
            'mine': false,
            'text': 'Voice note',
            'voice': true,
          }));
      expect(find.text('Voice note'), findsOneWidget);
      expect(find.byIcon(Icons.mic_rounded), findsOneWidget);
    });

    testWidgets('a like shows a heart; a count only when it is shared',
        (tester) async {
      await pump(tester, msg(likes: 1, likedByMe: true));
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.text('1'), findsNothing);

      await pump(tester, msg(likes: 2, likedByMe: true));
      expect(find.text('2'), findsOneWidget);
    });

    testWidgets('no heart at all when nobody liked it', (tester) async {
      await pump(tester, msg());
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);
    });

    testWidgets('the clock survives a timestamp the server never sent',
        (tester) async {
      // A locally-appended message can carry a different shape, and substring
      // on a short string throws — inside a builder that paints the whole
      // conversation red.
      for (final stamp in ['', 'nonsense', '2026-08-14', '2026-08-14 9:1']) {
        await pump(tester, {...msg(), 'created_at': stamp});
        expect(tester.takeException(), isNull, reason: stamp);
      }
    });
  });
}
