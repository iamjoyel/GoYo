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
    VoidCallback? onMenu,
    VoidCallback? onReport,
    VoidCallback? onEdit,
    VoidCallback? onDelete,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: m,
          peerKey: null,
          onReply: onReply ?? () {},
          onLike: onLike ?? () {},
          onMenu: onMenu ?? () {},
          onReport: onReport,
          onEdit: onEdit,
          onDelete: onDelete,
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

    testWidgets('long-press on text selects rather than raising a sheet',
        (tester) async {
      var menus = 0, likes = 0;
      await pump(tester, msg(), onMenu: () => menus++, onLike: () => likes++);
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      // The sheet belongs to voice notes now. On text the SelectableText owns
      // the gesture, so selection and the toolbar arrive together.
      expect(menus, 0);
      expect(likes, 0);
      expect(find.text('Reply'), findsOneWidget,
          reason: 'app actions must sit in the selection toolbar');
      expect(find.text('Copy'), findsOneWidget,
          reason: 'the platform buttons must still be there');
    });

    testWidgets('long-press on a voice note raises the sheet instead',
        (tester) async {
      var menus = 0;
      await pump(tester, msg(audioUrl: '/uploads/voice/x.bin', text: ''),
          onMenu: () => menus++);
      await tester.longPress(find.byType(MessageBubble));
      await tester.pumpAndSettle();
      expect(menus, 1, reason: 'no text there to select, so a sheet it is');
    });
  });

  group('the selection toolbar', () {
    testWidgets('Report appears only when it is allowed', (tester) async {
      await pump(tester, msg(), onReport: () {});
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      expect(find.text('Report'), findsOneWidget);

      // Your own message: nothing to report, so the button is not offered.
      await pump(tester, msg(mine: true));
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      expect(find.text('Report'), findsNothing);
    });

    testWidgets('Reply from the toolbar fires reply', (tester) async {
      var replies = 0;
      await pump(tester, msg(), onReply: () => replies++);
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      expect(replies, 1);
    });

    testWidgets('the like button says what it will do', (tester) async {
      await pump(tester, msg(likes: 1, likedByMe: true));
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      expect(find.text('Unlike'), findsOneWidget);
      expect(find.text('Like'), findsNothing);
    });

    testWidgets('text is selectable without any button being tapped first',
        (tester) async {
      await pump(tester, msg());
      expect(find.byType(SelectableText), findsOneWidget,
          reason: 'there is no mode to enter — it is always selectable');
    });
  });

  group('the toolbar puts this app first', () {
    // The bug: Android pads the selection toolbar with every PROCESS_TEXT
    // handler installed on the phone — Share, Ask ChatGPT, Read aloud — so
    // appending the app's actions at the end buried them behind the overflow
    // menu. Observed on a real device: only Copy and three OEM actions showed.
    testWidgets('app actions come before the platform extras',
        (tester) async {
      await pump(tester, msg(mine: true),
          onEdit: () {}, onDelete: () {});
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();

      final labels = tester
          .widgetList<Text>(find.descendant(
              of: find.byType(AdaptiveTextSelectionToolbar),
              matching: find.byType(Text)))
          .map((t) => t.data)
          .whereType<String>()
          .toList();

      expect(labels, contains('Copy'), reason: 'the one people reach for');
      for (final action in ['Reply', 'Edit', 'Delete', 'Like']) {
        expect(labels, contains(action), reason: 'buried: \$action');
      }
      // Copy leads, then the chat's own actions.
      expect(labels.indexOf('Copy'), lessThan(labels.indexOf('Reply')));

      // The load-bearing assertion. A test device has no PROCESS_TEXT
      // handlers installed, so nothing overflows here and simply listing the
      // labels cannot reproduce what the phone showed. What DOES reproduce it
      // is the ordering: every platform button other than Copy must come
      // after this app's, because on a real phone that tail is where Share,
      // Ask ChatGPT and Read aloud land — and anything after them is behind
      // the overflow menu.
      final selectAll = labels.indexOf('Select all');
      if (selectAll >= 0) {
        expect(labels.indexOf('Reply'), lessThan(selectAll),
            reason: 'app actions must precede the platform tail');
        expect(labels.indexOf('Like'), lessThan(selectAll));
      }
    });

    testWidgets('Edit and Delete are hidden on messages that are not yours',
        (tester) async {
      await pump(tester, msg(), onReport: () {});
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      expect(find.text('Report'), findsOneWidget);
    });

    testWidgets('Edit is hidden once the window has closed', (tester) async {
      // The page passes null when the window is up; the bubble must respect
      // that rather than offering something the server will refuse.
      await pump(tester, msg(mine: true));
      await tester.longPress(find.text('see you at six'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
    });
  });

  group('edited and deleted messages', () {
    testWidgets('an edited message says so', (tester) async {
      await pump(tester, msg(edited: true));
      expect(find.text('edited'), findsOneWidget);
    });

    testWidgets('a deleted message reads as deleted, not as a blank bubble',
        (tester) async {
      await pump(tester, msg(deleted: true, text: ''));
      expect(find.text('Message deleted'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing,
          reason: 'nothing left to select');
    });

    testWidgets('your own deletion is worded as yours', (tester) async {
      await pump(tester, msg(mine: true, deleted: true, text: ''));
      expect(find.text('You deleted this'), findsOneWidget);
    });

    testWidgets('a deleted message does not also claim to be edited',
        (tester) async {
      await pump(tester, msg(deleted: true, edited: true, text: ''));
      expect(find.text('edited'), findsNothing);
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
