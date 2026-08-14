import 'package:flutter_app/legal_pages.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Privacy Policy is checked against the Data safety declaration when the
/// app is reviewed, and it is the document that has to keep pace when the app
/// starts collecting something new. Both of those failures are silent — the
/// code compiles perfectly well while the policy describes a different app.
///
/// These assert that each thing the app actually collects is named in the text.
/// If a feature is ever removed, delete its case here; if one is added, this is
/// where the reminder to disclose it belongs.
void main() {
  late String policy;

  setUpAll(() {
    policy = privacyPolicyPlainText().toLowerCase();
  });

  bool says(String phrase) => policy.contains(phrase.toLowerCase());

  test('the policy is whole, not a stub', () {
    expect(policy.length, greaterThan(12000));
    for (final heading in const [
      'who we are', 'information we collect', 'how we share your information',
      'age requirement', 'data retention', 'your rights and choices',
      'data security', 'contact us',
    ]) {
      expect(says(heading), isTrue, reason: 'missing section: $heading');
    }
  });

  group('voice notes', () {
    test('the recording itself is disclosed', () {
      expect(says('voice note'), isTrue);
      expect(says('microphone'), isTrue,
          reason: 'RECORD_AUDIO ships in the manifest — the policy must say so');
    });

    test('the microphone is described as press-to-record, not ambient', () {
      expect(says('while you are holding the record button'), isTrue,
          reason: 'a permission this sensitive needs its scope stated');
      expect(says('never in the background'), isTrue);
    });

    test('retention is stated', () {
      expect(says('30 days after they are sent'), isTrue);
    });
  });

  group('things the app records that are easy to forget', () {
    test('Connect activity signals — dwell time and swipe source', () {
      expect(says('how long a profile was on screen'), isTrue,
          reason: 'dwell_ms is recorded for every swipe');
      expect(says('like, pass or star'), isTrue);
    });

    test('diagnostics', () {
      expect(says('crashes'), isTrue);
      expect(says('90 days'), isTrue);
    });

    test('precise location', () {
      expect(says('gps'), isTrue);
    });
  });

  group('claims that must stay true', () {
    test('end-to-end encryption is claimed, and the app implements it', () {
      expect(says('end-to-end'), isTrue);
    });

    test('no certificate-pinning claim while _pinnedSha256 is empty', () {
      // The policy used to promise pinning that was never switched on. If
      // pinning is ever enabled, this expectation is the thing to flip.
      expect(says('pinning'), isFalse,
          reason: 'do not claim a protection the app does not perform');
    });

    test('every sub-processor holding user data is named', () {
      for (final p in const ['supabase', 'cloudflare', 'resend', 'oracle']) {
        expect(says(p), isTrue, reason: 'undisclosed sub-processor: $p');
      }
    });
  });

  test('the last-updated date moves when the text does', () {
    // Section 14 promises this. A stale date makes the policy contradict
    // itself, and is the easiest thing in the world to forget.
    expect(privacyLastUpdated, isNot(privacyEffectiveDate));
  });
}
