import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// GoYo opened to anyone 13 or over on 2026-11-06, with Connect kept 18+ and
/// under-18s using GoYo with a parent's or guardian's permission. The Privacy
/// Policy and Terms say so in the app (legal_pages.dart) and on the website
/// (legalContent.js), word for word: the stores' age ratings follow the
/// minimum these pages state.
void main() {
  // The website writes apostrophes typographically; the words are the same.
  String read(String path) => File(path)
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .replaceAll('’', "'");

  final app = read('lib/legal_pages.dart');
  final site = read('../GoYo website/frontend/src/lib/legalContent.js');

  const sentences = [
    'You must be at least 13 years old to create a GoYo account.',
    'Connect and Offline Connect, where travellers find and message one '
        'another, are only for people aged 18 and over.',
    'We will not create an account for anyone under 13, and we use your date '
        'of birth to keep Connect for adults.',
    'We do not knowingly collect personal information from anyone under 13.',
    'if we learn that we have collected personal information from a child '
        'under 13, we will close the account and delete that information as '
        'quickly as possible.',
    // A higher local age of majority would shut teenagers out almost
    // everywhere; it is the parent's permission that answers it now.
    'Where local law sets a higher minimum age for consent to data '
        'processing, that higher age applies to use of the Service.',
    'You must be at least 13 years old to create an account and use GoYo.',
    'If you are under 18, or under the age of majority where you live, you may '
        'use GoYo only with the permission of a parent or guardian, who agrees '
        'to these Terms on your behalf.',
    'You must be 18 or older to use Connect and Offline Connect.',
    'We may suspend or terminate any account we believe belongs to someone '
        'under 13, or a Connect profile we believe belongs to someone under 18.',
  ];

  for (final s in sentences) {
    test('both say: ${s.substring(0, 40)}…', () {
      expect(app, contains(s), reason: 'legal_pages.dart');
      expect(site, contains(s), reason: 'legalContent.js');
    });
  }

  test('neither still calls GoYo an adult service', () {
    for (final doc in [app, site]) {
      expect(doc, isNot(contains('GoYo is an adult service')));
      expect(doc,
          isNot(contains('You must be at least 18 years old to create an account')));
      expect(doc, isNot(contains('higher age of majority')));
    }
  });

  test('Connect is still 18+ in the community rules', () {
    for (final doc in [app, site]) {
      expect(doc, contains('You must be 18 or older to use it'));
    }
  });

  // The age change moved the date to November 6, 2026; later changes move it
  // on again, so both copies must carry the same date, no earlier than that.
  test('the change moved the last-updated date on both', () {
    final appDate = RegExp(r'_kLastUpdated = "([^"]+)"').firstMatch(app)![1]!;
    final siteDate =
        RegExp(r"LAST_UPDATED = '([^']+)'").firstMatch(site)![1]!;
    expect(siteDate, appDate);
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December',
    ];
    final m = RegExp(r'^(\w+) (\d{1,2}), (\d{4})$').firstMatch(appDate)!;
    final date = DateTime(int.parse(m[3]!), months.indexOf(m[1]!) + 1,
        int.parse(m[2]!));
    expect(months, contains(m[1]), reason: appDate);
    expect(date.isBefore(DateTime(2026, 11, 6)), isFalse, reason: appDate);
  });
}
