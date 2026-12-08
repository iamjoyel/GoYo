import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs around every test file (flutter_test picks this file up by name).
///
/// SessionTokenStore keeps the session token in memory once read, as a
/// process-wide singleton. Tests set up their own SharedPreferences per test,
/// so each one starts from a fresh process's store, or the previous test's
/// token would be the one its requests carry.
///
/// Every request now reads the token from the keystore once. With no handler
/// on its channel, that call goes to the real engine, whose reply never comes
/// inside a `testWidgets` fake-async zone, so a page under test would wait on
/// it forever. Each test gets an empty in-memory keystore instead. A file that
/// installs its own handler in `setUp` replaces this one (it runs later), and
/// `FlutterSecureStorage.setMockInitialValues` bypasses the channel entirely.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final keystore = <String, String>{};
  setUp(() {
    SessionTokenStore.instance.resetForTest();
    keystore.clear();
    // The photo safety check answers "safe" unless a test says otherwise.
    // The real model needs TensorFlow Lite's native library, which a test
    // host does not have, and a background isolate, which a fake-async test
    // never lets answer.
    PhotoSafety.resetForTest();
    PhotoSafety.classifierOverride = (_) async => [0, 0, 1, 0, 0];
    // Only where the file set up the test binding itself: initialising it
    // here would change a plain-Dart file (its real HTTP would answer 400).
    // Without a binding there is no channel to hang on.
    final TestDefaultBinaryMessengerBinding binding;
    try {
      binding = TestDefaultBinaryMessengerBinding.instance;
    } catch (_) {
      return;
    }
    binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return keystore[key];
        case 'write':
          keystore[key!] = args['value'] as String;
          return null;
        case 'delete':
          keystore.remove(key);
          return null;
        case 'containsKey':
          return keystore.containsKey(key);
        case 'readAll':
          return Map<String, String>.of(keystore);
        case 'deleteAll':
          keystore.clear();
          return null;
      }
      return null;
    });
  });
  await testMain();
}
