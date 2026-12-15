import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/connect_page.dart';
import 'package:flutter_app/services/support_service.dart';
import 'package:flutter_app/support_chat_page.dart';
import 'package:flutter_app/support_inbox_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_app/widgets/support_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The pinned "GoYo Chat Support" row at the top of Connect.
///
/// The thing worth pinning here is WHERE it is, not that it exists. Connect's
/// Chats view returned the "No matches yet" empty state and nothing else, so
/// a row written into the conversations list would have been absent from the
/// one screen with nothing on it -- reached by the account most likely to be
/// asking us something, and until now a dead end. The same is true of the
/// three screens Connect shows instead of itself (too young, the card could
/// not be read, no card yet): each one is a notice with nobody to ask about
/// it.
///
/// So two things are tested, and they meet in the middle. [ConnectSupportRow]
/// itself is pumped, because only a real build can say the row is ABOVE its
/// body rather than merely in the same tree as it, and only a real tap can say
/// where it goes. Which screens are wrapped is read off the source, the way
/// the rest of this page's suite is: Connect's own build cannot be pumped
/// without a session, a profile fetch and a keystore, and the question asked
/// here -- can any screen reach the traveller without the row -- is a
/// question about the shape of `build`, which the source answers exactly.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  // Nothing in this file wants the real client; the one test that opens the
  // inbox installs its own. What is left behind refuses, so a test added
  // later that forgets to cannot reach api.goyonders.com.
  tearDown(() => SupportService.client =
      MockClient((_) async => http.Response('no client in this test', 503)));

  group('the row itself', () {
    Future<void> pumpRow(WidgetTester tester) => tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ConnectSupportRow(
                child: Center(child: Text('the body below')),
              ),
            ),
          ),
        );

    testWidgets('sits above the body, not merely beside it in the tree',
        (tester) async {
      await pumpRow(tester);
      final row = tester.getRect(find.byType(SoftListRow));
      final bodyText = tester.getRect(find.text('the body below'));
      expect(row.bottom, lessThanOrEqualTo(bodyText.top),
          reason: 'the whole row is clear of the body, above it');
      expect(row.top, lessThan(bodyText.top));
    });

    testWidgets('wears the shared support face and mark', (tester) async {
      await pumpRow(tester);
      expect(find.text('GoYo Chat Support'), findsOneWidget);
      // support_identity.dart, not a second avatar and a second tick: the
      // chat header and the conversations inbox draw these same two.
      expect(find.byType(SupportAvatar), findsOneWidget);
      expect(find.byType(SupportVerifiedBadge), findsOneWidget);
    });

    testWidgets('opens the conversations inbox, not a chat', (tester) async {
      // Two conversations, so the inbox stays a list: with only the general
      // thread it hands straight over to the chat, and a test that accepted
      // that could not tell the two destinations apart.
      SupportService.client = MockClient((_) async => http.Response(
            jsonEncode({
              'conversations': [
                {
                  'ref': 'general',
                  'kind': 'general',
                  'title': 'GoYo Chat Support',
                  'status': null,
                  'unread': 0,
                  'last_at': '2026-12-13T10:00:00',
                  'last_text': 'How can we help?',
                  'last_from': 'support',
                  'case': null,
                },
                {
                  'ref': 'case-1',
                  'kind': 'case',
                  'title': 'GoYo Chat Support',
                  'status': 'Open',
                  'unread': 0,
                  'last_at': '2026-12-12T10:00:00',
                  'last_text': 'Thanks for the report.',
                  'last_from': 'support',
                  'case': {
                    'ref': 'GY-7F3K2M',
                    'place_name': 'Dunluce Castle',
                    'category_label': 'Not this place',
                    'solved': false,
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      await pumpRow(tester);
      await tester.tap(find.text('GoYo Chat Support'));
      // Plain pumps, never pumpAndSettle: a held request's deadline falls due
      // inside the fake clock and the page then shows the offline line.
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.byType(SupportInboxPage), findsOneWidget);
      expect(find.byType(SupportChatPage), findsNothing,
          reason: 'the inbox decides whether a chat is the right page');
      // Takes the tree down, so nothing the inbox opened leaves a timer.
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('where Connect puts it', () {
    final src = File('lib/connect_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');

    /// One method's body, from its signature to the closing brace at its own
    /// indentation. [after] picks the class it belongs to, since both builds
    /// in this file start on a `_loading` check.
    String method(String signature, {String after = ''}) {
      final from = after.isEmpty ? 0 : src.indexOf(after);
      expect(from, isNonNegative, reason: '$after not found');
      final start = src.indexOf(signature, from);
      expect(start, isNonNegative, reason: '$signature not found');
      final end = src.indexOf('\n  }\n', start);
      expect(end, isNonNegative, reason: 'no end to $signature');
      return src.substring(start, end);
    }

    const buildSignature =
        '  Widget build(BuildContext context) {\n    if (_loading)';

    /// Connect's own build, from the gate down to the shell it returns for a
    /// traveller Connect is open to.
    final gate = () {
      final from = src.indexOf('if (_email == null) return _guestInvite();');
      if (from < 0) return '';
      return src.substring(from, src.indexOf('    return SafeArea(', from));
    }();

    test('the Chats empty state is under the row, not instead of it', () {
      // THE trap. The empty state used to be returned from the Chats build
      // itself, so an account with no matches, no intros and nobody waiting
      // got it and nothing else -- the one screen most likely to need us was
      // the only one with no way to reach us. Both bodies now hang off the
      // row, which is the same as saying the build returns only the row.
      final chats = method(buildSignature, after: 'class _ChatsViewState');
      expect(chats,
          contains('return ConnectSupportRow(child: _conversations());'));
      expect(chats, isNot(contains('SoftEmptyState')),
          reason: 'with nothing to show, the row is still above the notice');
      expect(chats, isNot(contains('RefreshIndicator')));

      final bodies = method('  Widget _conversations() {');
      expect(bodies, contains('SoftEmptyState'));
      expect(bodies, contains('RefreshIndicator'));
      expect(bodies.indexOf('SoftEmptyState'),
          lessThan(bodies.indexOf('RefreshIndicator')),
          reason: 'the empty state is still the first branch, as it was');
    });

    test('no closed screen is returned above the row', () {
      // Each of the three -- too young, the card could not be read, no card
      // yet -- reaches the traveller through the one wrapped return. A branch
      // that returned its own notice here would be a screen with no way to
      // reach us, which is how this started.
      expect(gate, contains('final closed = _closedNotice();'));
      expect(
          gate,
          contains(
              'if (closed != null) return ConnectSupportRow(child: closed);'));
      expect('return '.allMatches(gate).length, 2,
          reason: 'the guest invite and the wrapped notice, nothing else');
    });

    test('all three closed screens come out of the one wrapped method', () {
      final closed = method('  Widget? _closedNotice() {');
      // Under 18.
      expect(closed, contains('if (_adultsOnly) return _adultsOnlyNotice();'));
      // The card could not be read.
      expect(closed, contains("Couldn't load your traveller card"));
      // No card yet.
      expect(closed, contains('_ProfileSetupForm('));
      // Connect being open to this traveller is the one answer with no notice
      // in it, so the row is never drawn over the deck or the shell.
      expect(closed, contains('return null;'));
    });

    test('the row is written once', () {
      expect('class ConnectSupportRow'.allMatches(src).length, 1);
      expect("title: 'GoYo Chat Support'".allMatches(src).length, 1,
          reason: 'one row wrapped around four screens, not four copies');
    });
  });
}
