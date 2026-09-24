// Where a closed tester finds the feedback popover: the Help page (for
// guests as well as signed-in travellers) and the Support card on Profile.
//
// Both pages are pumped signed out, so neither reaches for the network.
import 'package:flutter/material.dart';
import 'package:flutter_app/help_page.dart';
import 'package:flutter_app/login_page.dart';
import 'package:flutter_app/profile_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The popover's text field hint; its title is also "Send feedback", so the
/// hint is what tells "the popover is open" apart from "the button is there".
const _popoverHint = 'What happened, and on which screen?';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Help page', () {
    Future<void> pumpHelp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: HelpPage()));
      await tester.pumpAndSettle();
    }

    testWidgets('a guest is told feedback is below', (tester) async {
      await pumpHelp(tester);

      expect(find.textContaining('send feedback below'), findsOneWidget);
    });

    testWidgets('a guest can open the feedback popover', (tester) async {
      await pumpHelp(tester);

      final button = find.text('Send feedback');
      expect(button, findsOneWidget);
      expect(find.text(_popoverHint), findsNothing);

      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(find.text(_popoverHint), findsOneWidget);
    });
  });

  group('Profile page', () {
    testWidgets('the Support card has a Send feedback row that opens it',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 6000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ProfilePage(onLogout: () {})),
      ));
      await tester.pumpAndSettle();

      final row = find.text('Send feedback');
      expect(row, findsOneWidget);
      expect(find.text('Tell us what to fix or add'), findsOneWidget);

      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(find.text(_popoverHint), findsOneWidget);
    });
  });

  group('Login page', () {
    // Signed out, the Profile tab IS the login page, so this is the one
    // entry point a guest tester can actually reach.
    testWidgets('a guest can open Send feedback from it', (tester) async {
      tester.view.physicalSize = const Size(1440, 6000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      await tester.pumpAndSettle();

      final button = find.text('Send feedback');
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(find.text(_popoverHint), findsOneWidget);
    });
  });
}
