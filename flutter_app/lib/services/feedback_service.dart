import 'dart:convert';

import '../api_config.dart';
import 'auth_service.dart';
import 'secure_http.dart' as http;
import 'telemetry_service.dart';

enum FeedbackKind {
  bug,
  idea,
  praise;

  String get wire => name;
}

/// What became of a send. [tooMany] is kept apart from [failed] because the
/// advice differs: the server's per-IP limit clears on its own in minutes,
/// and telling a keen tester to check their connection sends them retrying
/// into the same refusal.
enum FeedbackOutcome { sent, tooMany, failed }

/// Closed-test feedback, sent straight to our own API.
///
/// The body never names the sender: when signed in, the server takes the
/// email from the Bearer token, and when signed out the report is anonymous.
class FeedbackService {
  FeedbackService._();

  static Map<String, dynamic> payload({
    required FeedbackKind kind,
    required String text,
    String screen = '',
  }) {
    final t = TelemetryService.instance;
    final device = t.device;
    return {
      'kind': kind.wire,
      'text': text.trim(),
      'screen': screen,
      'install_id': t.installId,
      'app_version': TelemetryService.appVersion,
      'platform': device['platform'] ?? '',
      'os_version': device['os_version'] ?? '',
      'device_model': device['device_model'] ?? '',
    };
  }

  /// [FeedbackOutcome.sent] only when the server confirmed receipt; anything
  /// else leaves the caller keeping the text so the user can try again.
  static Future<FeedbackOutcome> send({
    required FeedbackKind kind,
    required String text,
    String screen = '',
  }) async {
    try {
      // The device lookup no longer holds up launch, so a report sent in the
      // first moments after a cold start could otherwise go without it.
      // Bounded, and outside the post's own timeout: a lookup that never
      // answers would leave the popover spinning, and a report without its
      // device fields beats no report.
      await TelemetryService.instance.deviceReady
          .timeout(const Duration(seconds: 5), onTimeout: () {});
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/feedback'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode(payload(kind: kind, text: text, screen: screen)),
      ).timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) return FeedbackOutcome.sent;
      if (res.statusCode == 429) return FeedbackOutcome.tooMany;
      return FeedbackOutcome.failed;
    } catch (_) {
      return FeedbackOutcome.failed;
    }
  }
}
