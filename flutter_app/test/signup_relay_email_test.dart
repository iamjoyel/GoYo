import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_app/login_page.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/signup_flow_page.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Hide My Email. Apple asks "Share My Email" or "Hide My Email" once per
/// app, and never again: a traveller who hid it by accident had no way back
/// from inside GoYo. Accounts are keyed by email, and none exists until the
/// last sign-up step, so the moment to offer the way back is the first one.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  const relay = 'k7x2qp9vdm@privaterelay.appleid.com';

  SignupTicket ticketFor(String email) => SignupTicket(
        ticket: 'signed.jwt.value',
        email: email,
        suggestedFirstName: 'Ada',
        suggestedLastName: 'Lovelace',
      );

  group('isApplePrivateRelay', () {
    test("Apple's relay addresses, in any case", () {
      expect(isApplePrivateRelay(relay), isTrue);
      expect(isApplePrivateRelay('K7X2QP9VDM@PrivateRelay.AppleID.com'),
          isTrue);
    });

    test('nothing else', () {
      for (final email in [
        'ada@example.com',
        'ada@icloud.com',
        'ada@appleid.com',
        'x@privaterelay.appleid.com.evil.com',
        'x@evilprivaterelay.appleid.com',
        'x@sub.privaterelay.appleid.com',
        'privaterelay.appleid.com',
        '',
      ]) {
        expect(isApplePrivateRelay(email), isFalse, reason: email);
      }
    });
  });

  group('sign-up, step one', () {
    Future<void> pumpFlow(WidgetTester tester, String email,
        {VoidCallback? onUseRealEmail}) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => SignupFlowPage(
                  ticket: ticketFor(email),
                  onUseRealEmail: onUseRealEmail,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('a relay address says what it is, and offers the way back',
        (tester) async {
      await pumpFlow(tester, relay);

      expect(find.textContaining("Apple's private relay address"),
          findsOneWidget);
      expect(find.textContaining('still reaches your inbox'), findsOneWidget);
      expect(find.text('Use my real email instead'), findsOneWidget);
    });

    testWidgets('an ordinary address says nothing of the kind',
        (tester) async {
      await pumpFlow(tester, 'ada@example.com');

      expect(find.textContaining('private relay'), findsNothing);
      expect(find.text('Use my real email instead'), findsNothing);
    });

    Future<void> askForRealEmail(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Use my real email instead'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use my real email instead'));
      await tester.pumpAndSettle();
      expect(find.text('Use your real email?'), findsOneWidget);
      expect(find.textContaining('Apple only asks once'), findsOneWidget);
    }

    testWidgets('cancelling leaves sign-up and tells the sign-in page',
        (tester) async {
      var told = 0;
      await pumpFlow(tester, relay, onUseRealEmail: () => told++);
      await askForRealEmail(tester);

      await tester.tap(find.text('Cancel sign-up'));
      await tester.pumpAndSettle();

      expect(told, 1);
      expect(find.text("What's your name?"), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('Back inside the step cross-fade still holds together',
        (tester) async {
      // For a moment the switcher holds the step being left and the step
      // coming back -- two copies of step one, notice and all.
      await pumpFlow(tester, relay);
      await tester.tap(find.text('Continue'));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Use my real email instead'), findsOneWidget);
    });

    testWidgets('keeping the private address changes nothing',
        (tester) async {
      var told = 0;
      await pumpFlow(tester, relay, onUseRealEmail: () => told++);
      await askForRealEmail(tester);

      await tester.tap(find.text('Keep private address'));
      await tester.pumpAndSettle();

      expect(told, 0);
      expect(find.text('Use your real email?'), findsNothing);
      expect(find.text("What's your name?"), findsOneWidget);
    });
  });

  /// Apple → sign-up → "Use my real email instead" → Cancel sign-up, on an
  /// iPhone of [size] at [textScale].
  Future<void> cancelFromLogin(WidgetTester tester,
      {Size size = const Size(412, 900), double textScale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      home: LoginPage(
        // What the server answers for an Apple ID it has not seen.
        signInWithApple: () async => AuthOutcome.fromResponse({
          'status': 'signup_required',
          'signup_ticket': 'signed.jwt.value',
          'email': relay,
        }),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Stop Using Apple ID'), findsNothing);

    await tester.ensureVisible(find.text('Continue with Apple'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue with Apple'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Use my real email instead'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use my real email instead'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel sign-up'));
    await tester.pumpAndSettle();
  }

  testWidgets('back on the sign-in page, the iPhone steps to reset it',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await cancelFromLogin(tester);

    expect(find.text('Continue with Apple'), findsOneWidget);
    // Both versions of Settings, then what to pick next time.
    expect(find.textContaining('Sign in with Apple → GoYo → Delete'),
        findsOneWidget);
    expect(find.textContaining('Sign-In & Security'), findsOneWidget);
    expect(find.textContaining('Stop Using Apple ID'), findsOneWidget);
    expect(find.textContaining('Share My Email'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the steps fit a small iPhone with larger text', (tester) async {
    // An iPhone SE at 130%: the steps are the longest thing the panel ever
    // holds, and the panel used not to scroll.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await cancelFromLogin(tester,
        size: const Size(375, 667), textScale: 1.3);

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Continue with Apple'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with Apple').hitTestable(), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
