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

  /// True only when the server confirmed receipt; any failure is false so the
  /// caller can keep the text and let the user try again.
  static Future<bool> send({
    required FeedbackKind kind,
    required String text,
    String screen = '',
  }) async {
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/feedback'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode(payload(kind: kind, text: text, screen: screen)),
      ).timeout(const Duration(seconds: 20));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
