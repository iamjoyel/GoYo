import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/legal_pages.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Terms and Privacy Policy caught up with the app on 2026-12-08: the
/// photo safety check, photo reports, share links, the 150/200 m check-in
/// rings, outdoor risks, and credits for the photos and data GoYo uses. Each
/// sentence must be in the app's copy (legal_pages.dart) and the website's
/// (legalContent.js), word for word, because a traveller can read either.
void main() {
  // The website writes quotes and apostrophes typographically; the words match.
  String read(String path) => File(path)
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .replaceAll('’', "'")
      .replaceAll('“', r'\"')
      .replaceAll('”', r'\"');

  final app = read('lib/legal_pages.dart');
  final site = read('../GoYo website/frontend/src/lib/legalContent.js');

  const sentences = [
    // Terms
    'Once you have completed a spot, you can add up to three photos of it.',
    'is checked automatically for sexually explicit content, first on your '
        'phone and again on our servers.',
    'A spot photo the check is unsure about is held for review',
    'wrong place, poor image quality, pornography or explicit content, hate '
        'speech or graphic violence, spam, or a copyright or legal issue.',
    'Once you have completed a spot, you can share a link to it.',
    'The page does not say who shared it.',
    'To complete a spot you must be within 150 metres of it, or within 200 '
        'metres of wide-area spots such as beaches, waterfalls and caves.',
    'never enter a cave or other hazardous place without the right equipment '
        'and knowledge.',
    'weather forecasts and elevation from Open-Meteo',
    'The main photos of spots come from free-licence image libraries',
    'https://goyonders.com/credits',
    'Report a photo, a place or another traveller falsely, or to harass someone.',
    // Privacy
    'your photos are not sent to any outside moderation service.',
    'Photo reports: if you report a spot photo, we store which photo it was',
    'Our servers send it only coordinates and dates, never your name, email '
        'address or account.',
    'It shows only the spot\'s name, description and main photo',
    'Photo reports you make are kept while your account exists and are '
        'deleted with it.',
  ];

  for (final s in sentences) {
    test('both say: ${s.length > 40 ? '${s.substring(0, 40)}…' : s}', () {
      expect(app, contains(s), reason: 'legal_pages.dart');
      expect(site, contains(s), reason: 'legalContent.js');
    });
  }

  test('the old 150 m wording is gone from both', () {
    for (final doc in [app, site]) {
      expect(doc, isNot(contains('within roughly 150 metres')));
    }
  });

  testWidgets('the Terms show the credits link at the end of section 12',
      (tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: LegalDocumentPage(doc: LegalDoc.terms)));
    // The list builds lazily, so each is found by scrolling to it.
    final heading = find.text('12. Photo and Data Credits');
    await tester.scrollUntilVisible(heading, 400);
    expect(heading, findsOneWidget);
    final link = find.text('Photo and data credits: goyonders.com/credits');
    await tester.scrollUntilVisible(link, 200);
    expect(link, findsOneWidget);
    expect(
        find.ancestor(of: link, matching: find.byType(InkWell)), findsOneWidget,
        reason: 'the link opens the page, so it must take a tap');
  });
}
