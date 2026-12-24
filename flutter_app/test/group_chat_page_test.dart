import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_api.dart';
import 'package:flutter_app/groups/group_chat_page.dart';
import 'package:flutter_app/groups/group_models.dart';
import 'package:flutter_app/services/connect_crypto.dart';
import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_app/services/secure_http.dart' as http;
import 'package:flutter_app/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'fake_group_server.dart';
import 'fake_trip.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late FakeGroupServer server;
  setUp(() async {
    server = FakeGroupServer();
    await server.start();
  });

  Future<void> open(WidgetTester tester,
          {Size size = const Size(400, 800), double text = 1}) =>
      openOver(tester, () => GroupChatPage(ref: 'g-1'), size: size, text: text);

  Future<void> write(WidgetTester tester, String words) async {
    await tester.enterText(find.byType(TextField), words);
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
  }

  int sends() => server.asked.where((a) => a == 'POST /messages').length;

  testWidgets('who said what, opened, with the day and who joined',
      (tester) async {
    server.add({'kind': 'system', 'text': 'joined',
      'subject': FakeGroupServer.person('u-ben', 'Ben')});
    await server.say('Ben', 'castle at six?');
    await server.say('Ben', 'bring boots');
    await server.say(null, 'yes!');
    server.add({'hidden': true});
    server.add({'deleted': true, 'sender': FakeGroupServer.person('u-cy', 'Cy')});
    await open(tester);
    expect(find.text('castle at six?'), findsOneWidget);
    expect(find.text('yes!'), findsOneWidget);
    expect(find.textContaining('Ben joined'), findsOneWidget);
    expect(find.text('Message from someone you blocked'), findsOneWidget);
    expect(find.text('Message deleted'), findsOneWidget);
    // Two in a row by Ben, and his name once.
    expect(find.text('Ben'), findsOneWidget);
    expect(find.text('Ada'), findsNothing);
    expect(find.text('Skye'), findsOneWidget);
    expect(server.lastRead, 6);
  });

  testWidgets('what is written goes sealed, and shows as it was typed',
      (tester) async {
    await open(tester);
    await write(tester, ' hello all ');
    expect(find.text('hello all'), findsOneWidget);
    expect(server.messages.single['text'], isNot(contains('hello')));
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
  });

  testWidgets('one that did not go says so, and is never posted twice',
      (tester) async {
    await open(tester);
    var lost = true;
    server.instead = (what) {
      if (what != 'POST /messages' || !lost) return null;
      throw http.ClientException('no signal');
    };
    await write(tester, 'hello');
    expect(find.text('Not sent. Tap to retry'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);
    // Had it arrived after all, the same client_id would find it.
    lost = false;
    await tester.tap(find.text('Not sent. Tap to retry'));
    await settle(tester);
    expect(find.text('Not sent. Tap to retry'), findsNothing);
    expect(find.text('hello'), findsOneWidget);
    expect(server.messages, hasLength(1));
    final ids = [
      for (var i = 0; i < server.asked.length; i++)
        if (server.asked[i] == 'POST /messages')
          (server.bodies[i] as Map)['client_id'],
    ];
    expect(ids, [ids.first, ids.first]);
  });

  testWidgets('a lost answer to one that arrived makes no second one',
      (tester) async {
    await open(tester);
    var first = true;
    server.instead = (what) {
      if (what != 'POST /messages' || !first) return null;
      first = false;
      final body = server.bodies.last as Map;
      server.add({
        'text': body['text'], 'encrypted': true, 'mine': true,
        'key_version': body['key_version'], 'client_id': body['client_id'],
      });
      throw http.ClientException('lost on the way back');
    };
    await write(tester, 'hello');
    expect(find.text('Not sent. Tap to retry'), findsOneWidget);
    // Coming back to the app finds it in the group.
    server.tell(ConnectService.ready);
    await settle(tester);
    expect(find.text('Not sent. Tap to retry'), findsNothing);
    expect(find.text('hello'), findsOneWidget);
    expect((sends(), server.messages.length), (1, 1));
  });

  testWidgets('several go one after another, in order', (tester) async {
    await open(tester);
    for (final words in ['one', 'two', 'three']) {
      await tester.enterText(find.byType(TextField), words);
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
    }
    await settle(tester);
    expect(server.messages, hasLength(3));
    final tops = [
      for (final words in ['one', 'two', 'three'])
        tester.getTopLeft(find.text(words)).dy,
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('a new key is fetched, and it goes once', (tester) async {
    await server.say('Ben', 'hi');
    await open(tester);
    server.version = 2;
    await write(tester, 'after Cy left');
    expect(server.messages.last['key_version'], 2);
    expect(server.messages, hasLength(2));
    expect(find.text('Not sent. Tap to retry'), findsNothing);
  });

  testWidgets('a refusal is said in the words of the server', (tester) async {
    await open(tester);
    server.instead = (what) => what == 'POST /messages'
        ? FakeGroupServer.refuse(429, 'Slow down a little.')
        : null;
    await write(tester, 'hello');
    expect(find.text('Slow down a little.'), findsOneWidget);
    expect(find.text('Not sent. Tap to retry'), findsOneWidget);
  });

  testWidgets('leaving with one unsent asks first', (tester) async {
    await open(tester);
    server.instead = (what) => what == 'POST /messages'
        ? throw http.ClientException('no signal')
        : null;
    await write(tester, 'hello');
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    expect(find.text('Leave without sending?'), findsOneWidget);
    await tester.tap(find.text('Stay'));
    await settle(tester);
    expect(find.byType(GroupChatPage), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    await tester.tap(find.text('Leave'));
    await settle(tester);
    expect(find.byType(GroupChatPage), findsNothing);
  });

  testWidgets('what others send, change and like arrives by itself',
      (tester) async {
    await open(tester);
    final m = await server.say('Ben', 'first');
    server.tell('group_message', {'message': m, 'quiet': false});
    await settle(tester);
    expect(find.text('first'), findsOneWidget);
    expect(server.lastRead, 1);

    final sealed = await ConnectCrypto.encryptGroup('g-1', 'second');
    m.addAll({'text': sealed.text, 'edited_at': '2026-12-01 10:00:00'});
    server.tell('group_message_changed',
        {'message': {...m, 'likes': 2}..remove('liked')});
    await settle(tester);
    expect(find.text('second'), findsOneWidget);
    expect(find.text('first'), findsNothing);
    expect(find.text('edited'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    // Of another group: nothing to do with this one.
    server.tell('group_message', {'ref': 'g-2', 'message': {...m, 'id': 9}});
    await settle(tester);
    expect(find.byType(MessageBubble), findsOneWidget);
  });

  testWidgets('the name of the writer begins where their message does',
      (tester) async {
    await server.say('Ben', 'something a good deal longer than the name');
    await open(tester);
    final words = find.text('something a good deal longer than the name');
    expect(tester.getTopLeft(find.text('Ben')).dx,
        lessThanOrEqualTo(tester.getTopLeft(words).dx));
  });

  testWidgets('held, a message stays where it was', (tester) async {
    await server.say('Ben', 'here I am');
    await open(tester);
    final words = find.text('here I am');
    final before = tester.getTopLeft(words).dx;
    await tester.longPress(words);
    await settle(tester);
    expect(tester.getTopLeft(words.last).dx, closeTo(before, 8));
  });

  testWidgets('older ones come as they scroll up', (tester) async {
    for (var i = 1; i <= 120; i++) {
      server.add({'text': 'message $i',
        'sender': FakeGroupServer.person('u-ben', 'Ben')});
    }
    await open(tester);
    expect(find.text('message 120'), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 900));
      await settle(tester);
    }
    expect(find.text('message 1'), findsOneWidget);
    expect(server.asked.where((a) => a == 'GET /messages'), hasLength(3));
  });

  testWidgets('away for longer than a page leaves no hole', (tester) async {
    await server.say('Ben', 'before');
    await open(tester);
    for (var i = 1; i <= 60; i++) {
      server.add({'text': 'missed $i',
        'sender': FakeGroupServer.person('u-ben', 'Ben')});
    }
    server.tell(ConnectService.ready);
    await settle(tester);
    expect(find.text('missed 60'), findsOneWidget);
    for (var i = 0; i < 10; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 900));
      await settle(tester);
    }
    expect(find.text('before'), findsOneWidget);
    expect(find.text('missed 1'), findsOneWidget);
  });

  /// Hold back the next answer to [what] until the completer is completed.
  Completer<void> hold(String what) {
    final gate = Completer<void>();
    var first = true;
    server.slow = (asked) {
      if (asked != what || !first) return null;
      first = false;
      return gate.future;
    };
    return gate;
  }

  Map<String, Object?> talk(String words) => server.add(
      {'text': words, 'sender': FakeGroupServer.person('u-ben', 'Ben')});

  int reads() => server.asked.where((a) => a == 'GET /messages').length;

  Future<void> scrollUp(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 900));
      await settle(tester);
    }
  }

  testWidgets('one that arrives before the first page hides nothing older',
      (tester) async {
    for (var i = 1; i <= 120; i++) {
      talk('message $i');
    }
    final page = hold('GET /messages');
    await open(tester);
    server.tell('group_message', {'message': talk('live'), 'quiet': false});
    await settle(tester);
    page.complete();
    await settle(tester);
    expect(find.text('live'), findsOneWidget);
    await scrollUp(tester);
    expect(find.text('message 1'), findsOneWidget);
  });

  testWidgets('nor one that arrives while it catches up', (tester) async {
    talk('before');
    await open(tester);
    for (var i = 1; i <= 60; i++) {
      talk('missed $i');
    }
    final page = hold('GET /messages');
    server.tell(ConnectService.ready);
    server.tell('group_message', {'message': talk('live'), 'quiet': false});
    await settle(tester);
    page.complete();
    await settle(tester);
    await scrollUp(tester);
    expect(find.text('missed 1'), findsOneWidget);
    expect(find.text('before'), findsOneWidget);
  });

  testWidgets('what came live is not taken for a hole', (tester) async {
    talk('before');
    await open(tester);
    for (var i = 1; i <= 60; i++) {
      server.tell('group_message',
          {'message': talk('live $i'), 'quiet': false});
    }
    await settle(tester);
    server.tell('group_changed');
    await settle(tester);
    await scrollUp(tester);
    expect(find.text('before'), findsOneWidget);
    expect(reads(), 2);
  });

  testWidgets('an older answer does not bring back what was deleted',
      (tester) async {
    final m = await server.say('Ben', 'a secret');
    await open(tester);
    final page = hold('GET /messages');
    server.tell('group_changed');
    await settle(tester);
    m.addAll({'deleted': true, 'text': null, 'encrypted': false});
    server.tell('group_message_changed', {'message': {...m}..remove('liked')});
    await settle(tester);
    page.complete();
    await settle(tester);
    expect(find.text('Message deleted'), findsOneWidget);
    expect(find.text('a secret'), findsNothing);
  });

  testWidgets('opened from outside, with the lock switched off, it is open',
      (tester) async {
    await server.say('Ben', 'hi');
    // As after a cold start: which account it is has not been read yet.
    await tester.runAsync(() async {
      await ConnectCrypto.setGateEnabled(false);
      await ConnectCrypto.bindAccount(null);
    });
    await open(tester);
    await tester.runAsync(() => pumpEventQueue());
    await settle(tester);
    expect(find.text('hi'), findsOneWidget);
    expect(find.text('Messages are locked'), findsNothing);
  });

  testWidgets('one that a lock stopped is told of after they left',
      (tester) async {
    await server.say('Ben', 'hi');
    await open(tester);
    server.version = 2;
    final refusal = hold('POST /messages');
    await write(tester, 'on my way');
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    ConnectCrypto.lock();
    refusal.complete();
    await settle(tester);
    expect(find.text('Your last group message was not sent.'), findsOneWidget);
  });

  testWidgets('an edit of one that is gone says so and keeps the words',
      (tester) async {
    await server.say(null, 'helo');
    await open(tester);
    await tester.longPress(find.text('helo'));
    await settle(tester);
    await tester.tap(find.text('Edit'));
    await settle(tester);
    server.instead = (what) {
      if (!what.startsWith('PATCH')) return null;
      server.messages.first.addAll(
          {'deleted': true, 'text': null, 'encrypted': false});
      return FakeGroupServer.refuse(404, 'Message not found');
    };
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Save'));
    await settle(tester);
    expect(find.textContaining('was deleted'), findsOneWidget);
    expect(find.text('Editing your message'), findsNothing);
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('You deleted this'), findsOneWidget);
  });

  testWidgets('taken out while saving an edit, no message is said to be gone',
      (tester) async {
    await server.say(null, 'helo');
    await open(tester);
    await tester.longPress(find.text('helo'));
    await settle(tester);
    await tester.tap(find.text('Edit'));
    await settle(tester);
    server.instead = (what) {
      if (what.startsWith('PATCH')) server.out = 'removed';
      return null;
    };
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Save'));
    await settle(tester);
    await settle(tester);
    expect(find.textContaining('was deleted'), findsNothing);
    expect(find.text('helo'), findsOneWidget);
    expect(find.textContaining('You were removed from this group.'),
        findsOneWidget);
  });

  testWidgets('taken out between two answers, the chat stays', (tester) async {
    await server.say('Ben', 'hi');
    // The messages were read as a member; the group is not there any more.
    server.instead = (what) {
      if (what == 'GET ') server.out = 'removed';
      return null;
    };
    await open(tester);
    expect(find.byType(GroupChatPage), findsOneWidget);
    expect(find.text('hi'), findsOneWidget);
    expect(find.textContaining('You were removed from this group.'),
        findsOneWidget);
  });

  testWidgets('answering quotes, also what is further back', (tester) async {
    await server.say('Cy', 'the question');
    for (var i = 0; i < 55; i++) {
      server.add({'text': 'talk $i',
        'sender': FakeGroupServer.person('u-ben', 'Ben')});
    }
    await server.say('Ben', 'the answer', replyTo: 1);
    await open(tester);
    expect(find.text('the question'), findsOneWidget);
    expect(find.text('Cy'), findsOneWidget);
    await tester.drag(find.text('the answer'), const Offset(80, 0));
    await settle(tester);
    expect(find.text('Replying to Ben'), findsOneWidget);
    await write(tester, 'thanks');
    expect(server.messages.last['reply_to_id'], 57);
    expect(find.text('Replying to Ben'), findsNothing);
  });

  Future<void> menu(WidgetTester tester, String words) async {
    await tester.longPress(find.text(words));
    await settle(tester);
  }

  testWidgets('an admin may delete anybody\'s, a member not', (tester) async {
    await server.say('Ben', 'rude');
    await open(tester);
    await menu(tester, 'rude');
    expect(find.text('Edit'), findsNothing);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(find.text('Message deleted'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    server.role = 'member';
    await server.say('Ben', 'fine');
    await open(tester);
    await menu(tester, 'fine');
    expect(find.text('Report'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
  });

  testWidgets('one\'s own can be edited for ten minutes', (tester) async {
    await server.say(null, 'old', at: '2026-12-01 10:00:00');
    await server.say(null, 'helo');
    server.role = 'member';
    await open(tester);
    await menu(tester, 'old');
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);

    await tester.enterText(find.byType(TextField), 'a draft');
    await menu(tester, 'helo');
    await tester.tap(find.text('Edit'));
    await settle(tester);
    expect(find.text('Editing your message'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('Save'));
    await settle(tester);
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('helo'), findsNothing);
    expect(find.text('Editing your message'), findsNothing);
    expect(find.text('a draft'), findsOneWidget, reason: 'it comes back');
    expect(server.messages[1]['text'], isNot(contains('hello')));
  });

  testWidgets('a like shows at once, and goes back when it fails',
      (tester) async {
    await server.say('Ben', 'nice');
    await open(tester);
    Future<void> like() async {
      await tester.tap(find.text('nice'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('nice'));
      await settle(tester);
    }

    await like();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    server.instead = (what) => what.endsWith('/like')
        ? throw http.ClientException('no signal')
        : null;
    await like();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
  });

  testWidgets('a report says whether it arrived', (tester) async {
    await server.say('Ben', 'rude');
    await open(tester);
    server.instead = (what) => what.endsWith('/report')
        ? throw http.ClientException('no signal')
        : null;
    await menu(tester, 'rude');
    await tester.tap(find.text('Report'));
    await settle(tester);
    await tester.tap(find.text('Harassment or abuse'));
    await settle(tester);
    expect(find.textContaining('Not reported.'), findsOneWidget);
  });

  testWidgets('locked, nothing readable is left', (tester) async {
    await server.say('Ben', 'secret');
    await open(tester);
    expect(find.text('secret'), findsOneWidget);
    ConnectCrypto.lock();
    await settle(tester);
    expect(find.text('secret'), findsNothing);
    expect(find.text('Messages are locked'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Unlock'));
    await settle(tester);
    // It asks the phone, whose answer the fake clock never brings.
    await tester.runAsync(() => pumpEventQueue());
    await settle(tester);
    expect(find.text('secret'), findsOneWidget);
  });

  testWidgets('taken out of the group, the page closes and says so',
      (tester) async {
    await server.say('Ben', 'hi');
    await open(tester);
    // With something open over it.
    await menu(tester, 'hi');
    server.instead = (_) => FakeGroupServer.refuse(404, 'Group not found');
    server.tell('group_changed');
    await settle(tester);
    await settle(tester);
    expect(find.byType(GroupChatPage), findsNothing);
    expect(find.text('Report'), findsNothing);
    expect(find.text('open'), findsOneWidget);
    expect(find.textContaining("not in this group any more"), findsOneWidget);
  });

  /// Everything somebody who is out of a group may ask of it.
  const allowed = {'GET /messages', 'POST /key', 'DELETE /kept'};

  testWidgets('out of the group, the chat is there to read and no more',
      (tester) async {
    server
      ..out = 'left'
      ..name = 'What they call it now'
      ..nameThen = 'Skye';
    await server.say('Ben', 'castle at six?');
    await server.say(null, 'yes!');
    server.add({'changed_after': true, 'text': null,
      'sender': FakeGroupServer.person('u-ben', 'Ben')});
    server.add({'kind': 'system', 'text': 'left', 'mine': true});
    await openOver(tester, () => const GroupChatPage(ref: 'g-1'));
    expect(find.text('Skye'), findsOneWidget);
    expect(find.text('What they call it now'), findsNothing);
    expect(find.text('castle at six?'), findsOneWidget);
    expect(find.text('Edited after you left'), findsOneWidget);
    expect(find.textContaining('You left this group.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    // It was not known beforehand, so the group itself was asked for once.
    expect(server.asked.where((a) => a == 'GET '), hasLength(1));
    server.asked.clear();

    // The title leads nowhere, a swipe answers nothing, two taps like nothing.
    await tester.tap(find.text('Skye'));
    await settle(tester);
    expect(find.text('Group details'), findsNothing);
    await tester.drag(find.text('castle at six?'), const Offset(80, 0));
    await settle(tester);
    expect(find.textContaining('Replying'), findsNothing);
    await tester.tap(find.text('castle at six?'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('castle at six?'));
    await settle(tester);

    await menu(tester, 'castle at six?');
    for (final not in ['Like', 'Reply', 'Edit', 'Delete', 'Save trip']) {
      expect(find.text(not), findsNothing, reason: not);
    }
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Report'));
    await settle(tester);
    await tester.tap(find.text('Harassment or abuse'));
    await settle(tester);
    expect(find.textContaining('Reported.'), findsOneWidget);
    // Their own from a minute ago too.
    await menu(tester, 'yes!');
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    await tester.tapAt(const Offset(5, 790));
    await settle(tester);
    await menu(tester, 'Edited after you left');
    expect(find.text('Copy'), findsNothing);
    expect(find.text('Report'), findsOneWidget);
    await tester.tapAt(const Offset(5, 790));
    await settle(tester);

    ConnectService.instance.receive('{"type": "ready"}');
    await settle(tester);
    expect(server.asked.toSet().difference(allowed),
        {'POST /messages/1/report'});
  });

  testWidgets('known to be over, only the chat is ever asked for',
      (tester) async {
    server.out = 'removed';
    await server.say('Ben', 'hi');
    await openOver(
        tester,
        () => const GroupChatPage(
            ref: 'g-1',
            kept: KeptGroup(
                ref: 'g-1', name: 'Skye', removed: true, leftAt: 'x')));
    expect(find.text('hi'), findsOneWidget);
    expect(find.text('You were removed'), findsOneWidget);
    expect(find.textContaining('You were removed from this group.'),
        findsOneWidget);
    expect(server.asked.toSet(), {'GET /messages', 'POST /key'});
  });

  testWidgets('taken out while it is open, it turns to reading where it is',
      (tester) async {
    await server.say('Ben', 'hi');
    await open(tester);
    await tester.enterText(find.byType(TextField), 'about to say');
    server.out = 'removed';
    server.add({'kind': 'system', 'text': 'removed', 'mine': true});
    server.tell('group_changed');
    await settle(tester);
    await settle(tester);
    expect(find.byType(GroupChatPage), findsOneWidget);
    expect(find.text('hi'), findsOneWidget);
    expect(find.text('You were removed'), findsNWidgets(2));
    expect(find.byType(TextField), findsNothing);

    // Invited back and in again, from another phone of theirs.
    server.out = null;
    server.messages.clear();
    await server.say('Ben', 'welcome back');
    ConnectService.instance.receive('{"type": "ready"}');
    await settle(tester);
    await settle(tester);
    expect(find.text('welcome back'), findsOneWidget);
    expect(find.text('hi'), findsNothing);
    expect(find.text('3 people'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('words that were on their way when they were taken out',
      (tester) async {
    await open(tester);
    server.instead = (what) {
      if (what != 'POST /messages') return null;
      server.out = 'removed';
      return FakeGroupServer.refuse(404, 'Group not found');
    };
    await write(tester, 'too late');
    await settle(tester);
    expect(find.text('too late'), findsNothing);
    expect(find.textContaining('You were removed from'), findsOneWidget);
    // Nothing unsent holds them there.
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('the chat is deleted from under it', (tester) async {
    server.out = 'left';
    await server.say('Ben', 'hi');
    await open(tester);
    await tester.tap(find.text('Delete chat'));
    await settle(tester);
    expect(find.text('Delete this chat?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(server.asked, contains('DELETE /kept'));
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('of trips in it, only their own can still be stopped',
      (tester) async {
    server.out = 'left';
    server.add({'text': 'x', 'mine': true, 'trip': tripCard(mine: true)});
    server.add({'text': 'x', 'trip': tripCard(shared: false),
      'sender': FakeGroupServer.person('u-ben', 'Ben')});
    await open(tester);
    await menu(tester, 'Skye in spring');
    expect(find.text('Stop sharing'), findsOneWidget);
    expect(find.text('Reply'), findsNothing);
  });

  testWidgets('locked, it says whose chat it is and no word of it',
      (tester) async {
    server.out = 'left';
    await server.say('Ben', 'secret');
    ConnectCrypto.lock();
    await open(tester);
    expect(find.text('Skye'), findsOneWidget);
    expect(find.text('Messages are locked'), findsOneWidget);
    expect(find.text('Delete chat'), findsOneWidget);
    expect(find.text('secret'), findsNothing);
  });

  testWidgets('one that could not be loaded can be tried again',
      (tester) async {
    server.instead = (_) => throw http.ClientException('no signal');
    await open(tester);
    expect(find.text("Couldn't load this chat"), findsOneWidget);
    expect(find.text(GroupFailure.offlineMessage), findsOneWidget);
    server.instead = null;
    await server.say('Ben', 'hi');
    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(find.text('hi'), findsOneWidget);
  });

  for (final (what, size, text) in [
    ('a small phone, largest text', const Size(320, 568), 3.0),
    ('a tablet', const Size(1280, 800), 1.0),
  ]) {
    testWidgets('it fits $what', (tester) async {
      server.name = 'The very long weekend in the Outer Hebrides with friends';
      await server.say('Ben', 'word ' * 60);
      await server.say(null, 'A' * 200, replyTo: 1);
      await open(tester, size: size, text: text);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(TextField)).width, lessThan(800));
      server
        ..out = 'removed'
        ..nameThen = server.name
        ..tell('group_changed');
      await settle(tester);
      await settle(tester);
      expect(find.text('Delete chat'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
