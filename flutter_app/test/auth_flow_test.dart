import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/legal_pages.dart';
import 'package:flutter_app/login_page.dart';
import 'package:flutter_app/signup_flow_page.dart';
import 'package:flutter_app/services/auth_config.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/widgets/biometric_auth_sheet.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

Widget _wrap(Widget child) => MaterialApp(home: child);

/// A ticket like the one the backend hands back for a first-time email.
final _ticket = SignupTicket(
  ticket: 'signed.jwt.value',
  email: 'ada@example.com',
  suggestedFirstName: 'Ada',
  suggestedLastName: 'Lovelace',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// Renders the login page as it looks on [platform]. The override has to be
  /// cleared before the test body returns, or the framework flags it.
  Future<void> pumpLogin(WidgetTester tester, TargetPlatform platform) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(_wrap(const LoginPage()));
    await tester.pumpAndSettle();
  }

  group('login page — platform-specific providers', () {
    testWidgets('Android offers Google only', (tester) async {
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('Continue with Apple'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('iOS offers both Apple and Google', (tester) async {
      await pumpLogin(tester, TargetPlatform.iOS);

      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      // Apple must not be less prominent than Google (App Store rule 4.8).
      final apple = tester.getTopLeft(find.text('Continue with Apple')).dy;
      final google = tester.getTopLeft(find.text('Continue with Google')).dy;
      expect(apple, lessThan(google));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the dev test login and demo phone sign-in are gone',
        (tester) async {
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Test login (dev only)'), findsNothing);
      expect(find.byIcon(Icons.bug_report_rounded), findsNothing);
      expect(find.text('Continue with phone number'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('no passkey enrolled → no passkey shortcut', (tester) async {
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Sign in with passkey'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('an enrolled passkey adds the biometric shortcut',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'goyo_passkey_enabled': true,
        'goyo_passkey_email': 'ada@example.com',
        'goyo_passkey_name': 'Ada Lovelace',
      });
      // The token lives in the keystore now, and a record without one is not
      // a usable passkey — so the shortcut needs both halves present.
      FlutterSecureStorage.setMockInitialValues(
          {'goyo_passkey_token': 'session-token'});
      BiometricAvailability.debugOverrideAvailable = true;
      addTearDown(() => BiometricAvailability.debugOverrideAvailable = null);
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Sign in with passkey'), findsOneWidget);
      expect(find.byIcon(Icons.fingerprint_rounded), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('metadata with no stored token offers no shortcut',
        (tester) async {
      // Prefs restored from a backup without the keystore entry. Offering the
      // shortcut here would fail at the moment of signing in.
      SharedPreferences.setMockInitialValues({
        'goyo_passkey_enabled': true,
        'goyo_passkey_email': 'ada@example.com',
        'goyo_passkey_name': 'Ada Lovelace',
      });
      FlutterSecureStorage.setMockInitialValues({});
      BiometricAvailability.debugOverrideAvailable = true;
      addTearDown(() => BiometricAvailability.debugOverrideAvailable = null);
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Sign in with passkey'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
        'a passkey whose device lost its screen lock hides the shortcut',
        (tester) async {
      // The passkey is only as strong as the challenge behind it. If every
      // biometric and the screen lock have been removed, offering the
      // shortcut would be offering a sign-in with no check at all.
      SharedPreferences.setMockInitialValues({
        'goyo_passkey_enabled': true,
        'goyo_passkey_email': 'ada@example.com',
        'goyo_passkey_name': 'Ada Lovelace',
      });
      FlutterSecureStorage.setMockInitialValues(
          {'goyo_passkey_token': 'session-token'});
      BiometricAvailability.debugOverrideAvailable = false;
      addTearDown(() => BiometricAvailability.debugOverrideAvailable = null);
      await pumpLogin(tester, TargetPlatform.android);

      expect(find.text('Sign in with passkey'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('google client id per platform', () {
    test('the web client is what the backend audience-checks', () {
      expect(AuthConfig.googleConfigured, isTrue);
      expect(AuthConfig.googleServerClientId, endsWith('.apps.googleusercontent.com'));
      // Must be the Web client, never the iOS one.
      expect(AuthConfig.googleServerClientId,
          isNot(equals(AuthConfig.googleIosClientId)));
    });

    test('Android gets no explicit clientId (comes from google-services.json)',
        () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(AuthConfig.platformClientId, isNull,
          reason: 'passing the iOS client on Android causes ApiException: 10');
      debugDefaultTargetPlatformOverride = null;
    });

    test('iOS gets the iOS client id', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(AuthConfig.platformClientId, AuthConfig.googleIosClientId);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('sign-up flow', () {
    Future<void> pumpFlow(WidgetTester tester) async {
      await tester.pumpWidget(_wrap(SignupFlowPage(ticket: _ticket)));
      await tester.pumpAndSettle();
    }

    testWidgets('starts on the name step, prefilled from the provider',
        (tester) async {
      await pumpFlow(tester);

      expect(find.text("What's your name?"), findsOneWidget);
      expect(find.text('1 of 4'), findsOneWidget);
      // Provider-verified address is shown, not editable.
      expect(find.text('ada@example.com'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Ada'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Lovelace'), findsOneWidget);
    });

    testWidgets('walks name → date of birth → gender', (tester) async {
      await pumpFlow(tester);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('When were you born?'), findsOneWidget);
      expect(find.text('2 of 4'), findsOneWidget);

      // Date of birth is required before continuing.
      final continueBtn = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(continueBtn.onPressed, isNull);

      await tester.tap(find.text('Select your date of birth'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('How do you identify?'), findsOneWidget);
      expect(find.text('3 of 4'), findsOneWidget);
      expect(find.text('Male'), findsOneWidget);
      expect(find.text('Female'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
    });

    testWidgets('an empty name blocks the first step', (tester) async {
      await pumpFlow(tester);

      await tester.enterText(find.widgetWithText(TextField, 'Lovelace'), '');
      await tester.pumpAndSettle();

      final continueBtn = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(continueBtn.onPressed, isNull);
    });

    testWidgets('the referral field stays hidden until asked for',
        (tester) async {
      await pumpFlow(tester);

      expect(find.text('Referral code (optional)'), findsNothing);
      await tester.ensureVisible(find.text('Have a referral code?'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Have a referral code?'));
      await tester.pumpAndSettle();
      expect(find.text('Referral code (optional)'), findsOneWidget);
    });

    /// Drives the flow to the final (email confirmation) step.
    Future<void> reachVerifyStep(WidgetTester tester) async {
      await pumpFlow(tester);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select your date of birth'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('the last step asks for consent, with both documents linked',
        (tester) async {
      await reachVerifyStep(tester);

      expect(find.text('Confirm your email'), findsOneWidget);
      expect(find.textContaining('I agree to the'), findsOneWidget);
      expect(find.text('Terms of Service'), findsOneWidget);
      expect(find.text('Privacy Policy'), findsOneWidget);
    });

    testWidgets('an unticked consent box blocks account creation',
        (tester) async {
      await reachVerifyStep(tester);

      // Six valid digits are not enough on their own.
      await tester.enterText(find.byType(TextField).last, '123456');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
          reason: 'must not be able to create an account without consent');

      // Ticking the box unlocks it.
      await tester.tap(find.byKey(const Key('signup_consent_checkbox')));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull);

      // Unticking locks it again.
      await tester.tap(find.byKey(const Key('signup_consent_checkbox')));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
    });

    testWidgets('a full code does not auto-submit while consent is unticked',
        (tester) async {
      await reachVerifyStep(tester);

      // Entering all six digits normally fires submit; without consent it
      // must not, so the six digits stay on screen and nothing is sent.
      await tester.enterText(find.byType(TextField).last, '123456');
      await tester.pumpAndSettle();

      expect(find.text('Confirm your email'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
    });

    testWidgets('tapping Privacy Policy opens the full document',
        (tester) async {
      await reachVerifyStep(tester);

      await tester.tap(find.text('Privacy Policy'));
      await tester.pumpAndSettle();
      // The signup step is gone; the legal document page is on top.
      expect(find.text('Confirm your email'), findsNothing);
      expect(find.byType(LegalDocumentPage), findsOneWidget);
    });

    testWidgets('tapping Terms of Service opens the full document',
        (tester) async {
      await reachVerifyStep(tester);

      await tester.tap(find.text('Terms of Service'));
      await tester.pumpAndSettle();
      expect(find.byType(LegalDocumentPage), findsOneWidget);
    });

    testWidgets('back from the first step leaves sign-up entirely',
        (tester) async {
      await tester.pumpWidget(_wrap(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => SignupFlowPage(ticket: _ticket)),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text("What's your name?"), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
    });
  });
}
