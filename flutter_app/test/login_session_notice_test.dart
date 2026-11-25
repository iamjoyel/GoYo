import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/login_page.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The sign-in page after SessionGuard let a session go. The traveller did
/// not sign out; the page says what happened, and signing in settles it --
/// the same account picks up where it left off, anyone else gets the wipe a
/// sign-out would have done.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  const note =
      'Your session ended. Sign in again to pick up where you left off.';

  Future<void> pumpLogin(WidgetTester tester, Map<String, Object> prefs) async {
    SharedPreferences.setMockInitialValues(prefs);
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: const Scaffold(body: LoginPage()),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('says the session ended', (tester) async {
    await pumpLogin(tester, {SessionGuard.endedEmailKey: 'ada@example.com'});
    expect(find.text(note), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says nothing of the kind to anyone else', (tester) async {
    await pumpLogin(tester, {});
    expect(find.text(note), findsNothing);
  });

  test('both ways in settle an ended session before storing a new one', () {
    final s =
        File('lib/login_page.dart').readAsStringSync().replaceAll('\r\n', '\n');
    String method(String marker) {
      final start = s.indexOf(marker);
      expect(start, isNonNegative, reason: '$marker not found');
      return s.substring(start, s.indexOf('\n  }\n', start));
    }

    final oauth = method('Future<void> _completeOAuthSignIn(');
    // By the account the server signed in, never the address, which can
    // pass to another account (local_account_id_test).
    expect(
        oauth, contains('SessionGuard.settleEndedSession(result.accountId)'));
    expect(oauth.indexOf('settleEndedSession'),
        lessThan(oauth.indexOf('SessionTokenStore.instance.write(')),
        reason: 'a wipe after storing the session would take it too');
    // The account before the address, so a store that sees the address
    // finds whose it is.
    for (final m in [oauth, method('Future<void> _completePasskeySignIn(')]) {
      final recorded = m.indexOf('AccountIdentity.record(prefs, ');
      expect(recorded, isNonNegative);
      expect(recorded, lessThan(m.indexOf("setString('user_email'")));
    }

    // A passkey may be refused (its token expired too); only a sign-in that
    // worked may settle. Settling first let a failed attempt clear the note,
    // and a different account signing in next skipped the wipe.
    final passkey = method('Future<void> _completePasskeySignIn(');
    final settle = passkey.indexOf('SessionGuard.settleEndedSession(account)');
    expect(settle, isNonNegative);
    expect(settle,
        greaterThan(passkey.indexOf('case PasskeyVerdict.unreachable:')));
    expect(
        passkey.indexOf(
            'SessionTokenStore.instance.write(record.token)', settle),
        isNonNegative,
        reason: 'a wipe for another account takes the session token with it');
  });
}
