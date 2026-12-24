import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/message_bubble.dart';
import 'package:flutter_app/widgets/user_avatar.dart';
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
    bool edited = false,
    bool deleted = false,
  }) =>
      {
        'id': 7,
        'mine': mine,
        'text': text,
        'created_at': '2026-08-14 14:32:10',
        'reply_to': replyTo,
        'likes': likes,
        'liked_by_me': likedByMe,
        'edited': edited,
        'deleted': deleted,
        'audio_url': ?audioUrl,
      };

  Future<void> pump(
    WidgetTester tester,
    Map<String, dynamic> m, {
    VoidCallback? onReply,
    VoidCallback? onLike,
    void Function(Rect, Widget)? onMenu,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: m,
          matchId: 1,
          onReply: onReply ?? () {},
          onLike: onLike ?? () {},
          onMenu: onMenu ?? (_, _) {},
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

    testWidgets('long-press raises the menu without also liking',
        (tester) async {
      var menus = 0, likes = 0;
      await pump(tester, msg(), onMenu: (_, _) => menus++, onLike: () => likes++);
      await tester.longPress(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(menus, 1);
      expect(likes, 0);
    });
  });

  group('the context menu', () {
    testWidgets('long-press raises it for a text message', (tester) async {
      var menus = 0;
      await pump(tester, msg(), onMenu: (_, _) => menus++);
      await tester.longPress(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(menus, 1);
    });

    testWidgets('long-press raises it for a voice note too', (tester) async {
      var menus = 0;
      await pump(tester, msg(audioUrl: '/uploads/voice/x.bin', text: ''),
          onMenu: (_, _) => menus++);
      await tester.longPress(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(menus, 1);
    });

    testWidgets('text is no longer independently selectable', (tester) async {
      // SelectableText would claim long-press for its handles, and the
      // context menu needs that gesture. Copy lives in the menu instead.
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

  group('in a group', () {
    Future<void> say(WidgetTester tester, MessageAuthor? author,
            {Map<String, dynamic>? replyTo}) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              message: msg(replyTo: replyTo),
              matchId: 0,
              author: author,
              onReply: () {},
              onLike: () {},
              onMenu: (_, _) {},
            ),
          ),
        ));

    testWidgets('the first of several says who, and the rest line up under it',
        (tester) async {
      await say(tester, const MessageAuthor(name: 'Ben', starts: true));
      expect(find.text('Ben'), findsOneWidget);
      expect(find.byType(UserAvatar), findsOneWidget);
      final left = tester.getTopLeft(find.text('see you at six')).dx;
      await say(tester, const MessageAuthor(name: 'Ben', starts: false));
      expect(find.text('Ben'), findsNothing);
      expect(find.byType(UserAvatar), findsNothing);
      expect(tester.getTopLeft(find.text('see you at six')).dx, left);
    });

    testWidgets('a chat of two says neither, and a quote keeps its "Them"',
        (tester) async {
      await say(tester, null, replyTo: {'mine': false, 'text': 'when?'});
      expect(find.byType(UserAvatar), findsNothing);
      expect(find.text('Them'), findsOneWidget);
      await say(tester, null,
          replyTo: {'mine': false, 'text': 'when?', 'name': 'Cy'});
      expect(find.text('Cy'), findsOneWidget);
    });
  });
}
