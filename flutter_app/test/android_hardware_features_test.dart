import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Play Console refused 1.0.3 (51): "android.hardware.screen.portrait affects
/// Phone, Tablet, Desktop, and Android XR users". Android turns any activity
/// locked to portrait (the uCrop crop screen is) into a REQUIRED portrait
/// screen, and Play hides the app from devices that do not report one. Every
/// hardware feature the app can live without must say android:required="false".
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');

  bool optional(String feature) => RegExp(
        '<uses-feature\\s+android:name="${RegExp.escape(feature)}"'
        '\\s+android:required="false"\\s*/>',
      ).hasMatch(manifest);

  test('a portrait-locked activity does not make a portrait screen required', () {
    if (manifest.contains('android:screenOrientation="portrait"')) {
      expect(optional('android.hardware.screen.portrait'), isTrue,
          reason: 'declare android.hardware.screen.portrait required="false"');
    }
  });

  test('no hardware feature is declared as required', () {
    final required = RegExp(r'<uses-feature[^>]*android:required="true"').allMatches(manifest);
    expect(required, isEmpty);
    final bare = RegExp(r'<uses-feature(?![^>]*android:required=)[^>]*/>').allMatches(manifest);
    expect(bare, isEmpty, reason: 'a <uses-feature> without android:required defaults to required');
  });

  // TensorFlow Lite's manifest makes Android add these on its own; 1.0.4 (53)
  // was first built asking for the phone-state permission.
  test('permissions a library would add, and GoYo never uses, are removed', () {
    for (final name in ['READ_PHONE_STATE', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE']) {
      expect(manifest, contains('"android.permission.$name" tools:node="remove"'));
    }
  });
}
