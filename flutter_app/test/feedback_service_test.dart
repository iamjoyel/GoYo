import 'package:flutter_app/services/feedback_service.dart';
import 'package:flutter_app/services/telemetry_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The server reads the sender from the Bearer token, so the body must never
/// carry an email — a signed-out tester's feedback stays anonymous.
void main() {
  test('each kind has the wire value the server accepts', () {
    expect(FeedbackKind.bug.wire, 'bug');
    expect(FeedbackKind.idea.wire, 'idea');
    expect(FeedbackKind.praise.wire, 'praise');
  });

  test('payload carries kind, trimmed text, screen and app version', () {
    final p = FeedbackService.payload(
        kind: FeedbackKind.idea, text: '  add dark map  \n', screen: 'explore');
    expect(p['kind'], 'idea');
    expect(p['text'], 'add dark map');
    expect(p['screen'], 'explore');
    expect(p['app_version'], TelemetryService.appVersion);
  });

  test('payload has device fields and never an email', () {
    final p = FeedbackService.payload(kind: FeedbackKind.bug, text: 'x');
    expect(p.containsKey('email'), isFalse);
    for (final k in [
      'install_id', 'platform', 'os_version', 'device_model', 'screen'
    ]) {
      expect(p[k], isA<String>(), reason: k);
    }
  });
}
