import 'dart:async';
import 'dart:io';

import 'package:flutter_app/services/telemetry_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// main() awaits TelemetryService.init() before runApp, so anything init
/// waits on is time every cold start spends without a first frame. The
/// device model and OS version came from a device_info_plus platform call
/// that init awaited, although only a telemetry batch (and a feedback
/// report) ever reads them. These pin the lookup off that path, and pin the
/// two readers to waiting for it, so the fields still arrive.
void main() {
  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  /// From [signature] to the method's closing brace at class-member indent.
  String body(String source, String signature) {
    final start = source.indexOf(signature);
    expect(start, isNonNegative, reason: '$signature not found');
    final end = source.indexOf('\n  }\n', start);
    expect(end, greaterThan(start), reason: 'end of $signature not found');
    return source.substring(start, end);
  }

  final awaitsLookup = RegExp(r'await\s+(_deviceContext|deviceLookup)\(');

  group('telemetry init', () {
    final source = read('lib/services/telemetry_service.dart');

    test('starts the device lookup without waiting for it', () {
      final load = body(source, 'Future<void> _load() async {');
      expect(
        load,
        isNot(matches(awaitsLookup)),
        reason: 'init() is awaited before runApp; awaiting a platform call '
            'here holds every cold start\'s first frame for it.',
      );
      expect(load, contains('_deviceReady ='),
          reason: 'the lookup must still be started, or batches lose the '
              'device fields');
    });

    test('flush waits for the device before building the batch', () {
      final flush = body(source, 'Future<void> flush() async {');
      final wait = flush.indexOf('await _deviceReady');
      final post = flush.indexOf('.post(');
      expect(wait, isNonNegative,
          reason: 'a batch sent before the lookup lands would go without '
              'its platform, OS and model');
      expect(post, isNonNegative, reason: 'flush no longer posts?');
      expect(wait, lessThan(post));
    });
  });

  test('feedback waits for the device before building its payload', () {
    final send = body(read('lib/services/feedback_service.dart'),
        'static Future<FeedbackOutcome> send({');
    final wait = send.indexOf('await TelemetryService.instance.deviceReady');
    final payload = send.indexOf('payload(');
    expect(wait, isNonNegative,
        reason: 'a report sent right after a cold start would arrive '
            'without its device fields');
    expect(payload, isNonNegative);
    expect(wait, lessThan(payload));
  });

  group('behaviour', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('init() returns while the device lookup is still in flight', () async {
      SharedPreferences.setMockInitialValues({});
      final lookup = Completer<Map<String, String>>();
      final t = TelemetryService.instance..deviceLookup = () => lookup.future;

      // Before the change this never completed: init sat on the lookup.
      await t.init().timeout(const Duration(seconds: 5));
      expect(t.device, isEmpty);

      var ready = false;
      unawaited(t.deviceReady.then((_) => ready = true));
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse, reason: 'deviceReady must wait for the lookup');

      lookup.complete({
        'platform': 'android',
        'os_version': 'Android 14',
        'device_model': 'OnePlus CPH2449',
      });
      await t.deviceReady;
      expect(t.device['device_model'], 'OnePlus CPH2449');
    });
  });
}
