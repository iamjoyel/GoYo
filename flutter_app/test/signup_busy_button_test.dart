import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/auth_service.dart';
import 'package:flutter_app/signup_flow_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/contrast.dart';

/// The sign-up button while the code is on its way. It turns its spinner on
/// and its tap off, and the theme's disabled fill is the line colour -- so
/// the spinner, drawn in the CTA's own ink, was white on a pale grey in light
/// mode and abyss on a dark grey in dark mode. The button looked dead in the
/// one moment it was working.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => GoYo.dark = false);

  final ticket = SignupTicket(
    ticket: 'signed.jwt.value',
    email: 'ada@example.com',
    suggestedFirstName: 'Ada',
    suggestedLastName: 'Lovelace',
  );

  Future<void> pumpFlow(WidgetTester tester, bool dark,
      Future<bool> Function(SignupTicket) sendCode) async {
    GoYo.dark = dark;
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(
          dark: dark,
          systemBars:
              dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark),
      home: SignupFlowPage(ticket: ticket, sendCode: sendCode),
    ));
    await tester.pumpAndSettle();
  }

  Color fillOf(WidgetTester tester) => tester
      .widget<Material>(find
          .descendant(
              of: find.byType(FilledButton), matching: find.byType(Material))
          .first)
      .color!;

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';

    testWidgets('$theme: the busy button keeps its fill, so the spinner shows',
        (tester) async {
      // The code never arrives: the page stays busy for the whole test.
      final sending = Completer<bool>();
      await pumpFlow(tester, dark, (_) => sending.future);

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
      // Entering the last step sends the code.
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull, reason: 'no second tap while busy');

      final fill = fillOf(tester);
      expect(fill, GoYo.ctaFill);
      final spinner = tester.widget<CircularProgressIndicator>(find.descendant(
          of: find.byType(FilledButton),
          matching: find.byType(CircularProgressIndicator)));
      final ratio = contrast(spinner.color!, fill);
      expect(ratio, greaterThanOrEqualTo(3.0),
          reason: 'In $theme mode the spinner is '
              '${ratio.toStringAsFixed(2)}:1 on its button.');
    });

    testWidgets('$theme: a button that cannot be pressed yet still looks it',
        (tester) async {
      await pumpFlow(tester, dark, (_) async => true);

      // The date of birth step, with no date chosen.
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      expect(fillOf(tester), isNot(GoYo.ctaFill),
          reason: 'only a busy button borrows the live fill');
    });
  }
}
