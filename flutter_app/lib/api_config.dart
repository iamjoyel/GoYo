import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;

class ApiConfig {
  static String get baseUrl {
    if (kIsWeb) {
      return 'http://127.0.0.1:8000';
    } else if (Platform.isAndroid) {
      // For both physical devices (via USB with adb reverse) and emulators
      // Run: adb reverse tcp:8000 tcp:8000
      return 'http://127.0.0.1:8000';
    } else {
      // iOS simulator, desktop, etc.
      return 'http://127.0.0.1:8000';
    }
  }
}
