import 'package:flutter/material.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/signup_flow_page.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// GoYo is for anyone 13 or over (Connect stays 18+). The sign-up picker
/// stops at the youngest birthday the server accepts, so a 13-year-old can
/// pick their date and a 12-year-old cannot reach the server with one.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<void> openDobStep(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: SignupFlowPage(
        ticket: SignupTicket(
          ticket: 'signed.jwt.value',
          email: 'teen@example.com',
          suggestedFirstName: 'Ada',
          suggestedLastName: 'Lovelace',
        ),
      ),
    ));
    await tester.pumpAndSettle();
    // Step one arrives filled from the ticket's name.
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
  }

  testWidgets('the step says 13 is the minimum, and 18 for Connect',
      (tester) async {
    await openDobStep(tester);
    expect(find.textContaining('You must be at least 13'), findsOneWidget);
    expect(find.textContaining('18 to use Connect'), findsOneWidget);
    expect(find.textContaining('at least 18.'), findsNothing);
  });

  testWidgets('the picker reaches the day someone turns 13, and no later',
      (tester) async {
    await openDobStep(tester);
    await tester.tap(find.text('Select your date of birth'));
    await tester.pumpAndSettle();
    final dialog = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    final now = DateTime.now();
    expect(dialog.lastDate, DateTime(now.year - 13, now.month, now.day));
  });
}
