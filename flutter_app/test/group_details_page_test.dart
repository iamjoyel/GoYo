import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/groups/group_chat_page.dart';
import 'package:flutter_app/groups/group_details_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'fake_group_server.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  late FakeGroupServer server;
  setUp(() async {
    server = FakeGroupServer();
    await server.start();
  });

  /// Through the chat, which is where it is opened from.
  Future<void> open(WidgetTester tester,
      {Size size = const Size(400, 1600), double text = 1}) async {
    await openOver(tester, () => GroupChatPage(ref: 'g-1'),
        size: size, text: text);
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await settle(tester);
    expect(find.byType(GroupDetailsPage), findsOneWidget);
    server.asked.clear();
    server.bodies.clear();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  Object? sent(String what) => server.bodies[server.asked.indexOf(what)];

  testWidgets('a member sees who is in it, and nothing for admins',
      (tester) async {
    server
      ..role = 'member'
      ..others.first['role'] = 'admin'
      ..blockedCy = true;
    await open(tester);
    expect(find.text('Ada (you)'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
    expect(find.text('You blocked them'), findsOneWidget);
    for (final absent in [
      'Change the name', 'Invite friends', 'Close group for everybody',
    ]) {
      expect(find.text(absent), findsNothing);
    }
    await tap(tester, 'Cy');
    expect(find.text('Remove from group'), findsNothing);
    expect(find.text('Leave group'), findsOneWidget);
    expect(find.text('Report group'), findsOneWidget);
  });

  testWidgets('an admin renames it', (tester) async {
    await open(tester);
    await tap(tester, 'Change the name');
    await tester.enterText(find.byType(TextField).last, ' Goa ');
    await tester.pump();
    await tap(tester, 'Save');
    expect(sent('PATCH '), {'name': 'Goa'});
    expect(find.text('Goa'), findsOneWidget);
  });

  testWidgets('makes admins and takes people out, asking before the second',
      (tester) async {
    await open(tester);
    await tap(tester, 'Ben');
    await tap(tester, 'Make admin');
    expect(sent('PUT /members/u-ben/role'), {'role': 'admin'});
    await tap(tester, 'Cy');
    await tap(tester, 'Remove from group');
    expect(server.asked, isNot(contains('DELETE /members/u-cy')));
    await tap(tester, 'Remove');
    expect(server.asked, contains('DELETE /members/u-cy'));
  });

  testWidgets('a refusal is said in its own words, and the page reads again',
      (tester) async {
    await open(tester);
    server.instead = (what) => what.startsWith('PUT /members')
        ? FakeGroupServer.refuse(404, 'Member not found')
        : null;
    server.others.removeLast();
    await tap(tester, 'Cy');
    await tap(tester, 'Make admin');
    expect(find.text('Member not found'), findsOneWidget);
    expect(find.text('Cy'), findsNothing);
  });

  testWidgets('invites friends who are not in it, and takes it back',
      (tester) async {
    server.invited = [FakeGroupServer.person('u-eve', 'Eve')];
    await open(tester);
    expect(find.text('Has not answered yet'), findsOneWidget);
    await tap(tester, 'Eve');
    await tap(tester, 'Cancel invitation');
    expect(server.asked, contains('DELETE /invites/u-eve'));

    await tap(tester, 'Invite friends');
    expect(find.text('Already in the group or invited'), findsOneWidget);
    await tap(tester, 'Ben');
    await tap(tester, 'Dee');
    await tap(tester, 'Invite');
    expect(sent('POST /invites'), {'ids': ['u-dee']});
    expect(find.byType(GroupDetailsPage), findsOneWidget);
  });

  testWidgets('an invitation that is refused keeps who was ticked',
      (tester) async {
    await open(tester);
    server.instead = (what) => what == 'POST /invites'
        ? FakeGroupServer.refuse(409, 'Dee declined. Try again in 7 days.')
        : null;
    await tap(tester, 'Invite friends');
    await tap(tester, 'Dee');
    await tap(tester, 'Invite');
    expect(find.text('Dee declined. Try again in 7 days.'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
  });

  testWidgets('mutes for a while, and back', (tester) async {
    await open(tester);
    await tap(tester, 'Mute notifications');
    await tap(tester, 'For 8 hours');
    expect((sent('PUT /mute') as Map)['hours'], 8);
    await tap(tester, 'Turn notifications back on');
    expect(server.asked, contains('DELETE /mute'));
  });

  testWidgets('reports the name with what is on the screen', (tester) async {
    server.photo = '/media/g.jpg';
    await open(tester);
    await tap(tester, 'Report group');
    expect(find.text('Report the photo'), findsOneWidget);
    await tap(tester, 'Report the name');
    await tap(tester, 'Something else');
    expect(sent('POST /report'),
        {'about': 'name', 'shown': 'Skye', 'reason': 'Something else'});
    expect(find.textContaining('Reported.'), findsOneWidget);
  });

  testWidgets('the only admin says who takes over', (tester) async {
    await open(tester);
    await tap(tester, 'Leave group');
    expect(find.text('Who takes over?'), findsOneWidget);
    await tap(tester, 'Leave');
    expect(server.asked, isNot(contains('POST /leave')));
    await tap(tester, 'Cy');
    await tap(tester, 'Leave');
    expect(sent('POST /leave'), {'successor_id': 'u-cy'});
    // Out of the chat too, and no word of having been thrown out.
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(GroupChatPage), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('leaving hears nothing of the group ending', (tester) async {
    server.role = 'member';
    await open(tester);
    server.instead = (what) {
      if (what != 'POST /leave') return null;
      server
        ..instead = ((_) => FakeGroupServer.refuse(404, 'Group not found'))
        ..tell('group_changed');
      return null;
    };
    await tap(tester, 'Leave group');
    await tap(tester, 'Leave');
    await settle(tester);
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a leave that failed leaves everything working', (tester) async {
    server.role = 'member';
    await open(tester);
    server.instead = (what) => what == 'POST /leave'
        ? FakeGroupServer.refuse(503, 'Try again in a moment.')
        : null;
    await tap(tester, 'Leave group');
    await tap(tester, 'Leave');
    expect(find.text('Try again in a moment.'), findsOneWidget);
    server.instead = (_) => FakeGroupServer.refuse(404, 'Group not found');
    server.tell('group_changed');
    await settle(tester);
    await settle(tester);
    expect(find.text('open'), findsOneWidget);
    expect(find.textContaining('not in this group any more'), findsOneWidget);
  });

  /// Hold back the answer to [what].
  Completer<void> hold(String what) {
    final gate = Completer<void>();
    server.slow = (asked) => asked == what ? gate.future : null;
    return gate;
  }

  testWidgets('gone back while leaving, the chat closes all the same',
      (tester) async {
    server.role = 'member';
    await open(tester);
    final left = hold('POST /leave');
    await tap(tester, 'Leave group');
    await tap(tester, 'Leave');
    await tester.tap(find.byTooltip('Back').last);
    await settle(tester);
    expect(find.byType(GroupDetailsPage), findsNothing);
    expect(find.byType(GroupChatPage), findsOneWidget);
    left.complete();
    await settle(tester);
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(GroupChatPage), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('and when it did not work, they hear of it and the chat goes on',
      (tester) async {
    server.role = 'member';
    await open(tester);
    server.instead = (what) => what == 'POST /leave'
        ? FakeGroupServer.refuse(503, 'Try again in a moment.')
        : null;
    final left = hold('POST /leave');
    await tap(tester, 'Leave group');
    await tap(tester, 'Leave');
    await tester.tap(find.byTooltip('Back').last);
    await settle(tester);
    await server.say('Ben', 'meanwhile');
    left.complete();
    await settle(tester);
    expect(find.text('Try again in a moment.'), findsOneWidget);
    expect(find.text('meanwhile'), findsOneWidget);
  });

  testWidgets('gone back while inviting, the details stay open',
      (tester) async {
    await open(tester);
    await tap(tester, 'Invite friends');
    await tap(tester, 'Dee');
    final invited = hold('POST /invites');
    await tap(tester, 'Invite');
    await tester.tap(find.byTooltip('Back').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    invited.complete();
    await settle(tester);
    expect(find.byType(GroupDetailsPage), findsOneWidget);
  });

  testWidgets('closing it is asked for, and final', (tester) async {
    await open(tester);
    await tap(tester, 'Close group for everybody');
    await tap(tester, 'Cancel');
    expect(server.asked, isNot(contains('DELETE ')));
    await tap(tester, 'Close group for everybody');
    await tap(tester, 'Close group');
    expect(server.asked, contains('DELETE '));
    expect(find.text('open'), findsOneWidget);
  });

  for (final (what, size, text) in [
    ('a small phone, largest text', const Size(320, 568), 3.0),
    ('a tablet', const Size(1280, 800), 1.0),
  ]) {
    testWidgets('it fits $what', (tester) async {
      server.name = 'The very long weekend in the Outer Hebrides with friends';
      server.others.add(FakeGroupServer.person(
          'u-x', 'Maximiliana-Alexandrina Featherstonehaugh'));
      await open(tester, size: size, text: text);
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(Scrollable).last, const Offset(0, -500));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      expect(json.encode(server.asked), isNotEmpty);
    });
  }
}
