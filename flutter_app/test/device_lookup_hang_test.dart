import 'dart:async';

import 'package:flutter_app/services/feedback_service.dart';
import 'package:flutter_app/services/telemetry_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The device lookup is no longer awaited at launch, so feedback and telemetry
/// batches wait for it instead. If the platform call never answers, that wait
/// must still end: unbounded, the feedback popover spun forever, and flush()
/// held `_sending` for the rest of the session so nothing was ever reported
/// again. Both now give the lookup five seconds, then go without its fields.
///
/// A file of its own because TelemetryService is a singleton that loads once
/// per isolate, and every test here needs that one load to have started a
/// lookup that never answers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final telemetry = TelemetryService.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    telemetry.deviceLookup = () => Completer<Map<String, String>>().future;
    // An empty queue, so this only loads: it starts the hung lookup and
    // returns without reaching the wait.
    await telemetry.flush();
  });

  testWidgets('feedback still goes out', (tester) async {
    FeedbackOutcome? outcome;
    unawaited(FeedbackService.send(kind: FeedbackKind.bug, text: 'x')
        .then((o) => outcome = o));

    await tester.pump(const Duration(seconds: 4));
    expect(outcome, isNull, reason: 'the lookup gets its chance first');
    await tester.pump(const Duration(seconds: 2));
    // The test binding answers every request 400, so this is `failed`; what
    // matters is that it answered at all, letting the popover stop spinning.
    expect(outcome, isNotNull, reason: 'send() waited on the lookup forever');
  });

  testWidgets('a telemetry batch still goes out', (tester) async {
    telemetry.recordMetric('hang_test', 1);
    var done = false;
    unawaited(telemetry.flush().then((_) => done = true));

    await tester.pump(const Duration(seconds: 4));
    expect(done, isFalse, reason: 'the lookup gets its chance first');
    await tester.pump(const Duration(seconds: 2));
    expect(done, isTrue,
        reason: 'flush() waited on the lookup forever, holding _sending, so '
            'no later flush could run');
  });
}
