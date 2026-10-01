import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';

/// Before Flutter draws anything, Android shows the activity's window
/// background. That window was white (black in dark mode) while the first
/// frame is the warm [GoYo.ground], so every launch flashed a colour the app
/// never uses, and the flash read as a slower start. Now the window is painted
/// in the ground itself and the hand-off cannot be seen.
///
/// Android resources cannot read a Dart constant, so the ground is written
/// twice: once in app_theme.dart and once in `@color/goyo_ground`. These tests
/// keep the copies equal. They also pin the Android 12+ splash, which is only
/// documented to reuse a single-colour window background (ours is a
/// layer-list), so it gets its own attribute in its own resource folders.
void main() {
  const res = 'android/app/src/main/res';

  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  String hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}'
          .toUpperCase();

  String? colour(String xml, String name) => RegExp(
    '<color name="$name">([^<]+)</color>',
  ).firstMatch(xml)?.group(1)?.trim().toUpperCase();

  /// The body of `<style name="$name" ...>`, or null when it is absent.
  String? style(String xml, String name) => RegExp(
    '<style name="$name"[^>]*>(.*?)</style>',
    dotAll: true,
  ).firstMatch(xml)?.group(1);

  String? parent(String xml, String name) =>
      RegExp('<style name="$name" parent="([^"]+)"').firstMatch(xml)?.group(1);

  String? item(String? styleBody, String attr) => styleBody == null
      ? null
      : RegExp(
          '<item name="${RegExp.escape(attr)}">([^<]+)</item>',
        ).firstMatch(styleBody)?.group(1)?.trim();

  tearDown(() => GoYo.dark = false);

  test('@color/goyo_ground is GoYo.ground, light and dark', () {
    GoYo.dark = false;
    final light = hex(GoYo.ground);
    GoYo.dark = true;
    final dark = hex(GoYo.ground);

    expect(colour(read('$res/values/colors.xml'), 'goyo_ground'), light);
    expect(colour(read('$res/values-night/colors.xml'), 'goyo_ground'), dark);
  });

  test('both launch backgrounds paint the ground', () {
    for (final dir in ['drawable', 'drawable-v21']) {
      final xml = read('$res/$dir/launch_background.xml');
      final first = RegExp(
        r'<item android:drawable="([^"]+)"',
      ).firstMatch(xml)?.group(1);
      expect(first, '@color/goyo_ground', reason: '$dir/launch_background.xml');
    }
  });

  test('NormalTheme, behind Flutter while it draws, is the ground too', () {
    for (final dir in [
      'values',
      'values-night',
      'values-v31',
      'values-night-v31',
    ]) {
      final xml = read('$res/$dir/styles.xml');
      expect(
        item(style(xml, 'NormalTheme'), 'android:windowBackground'),
        '@color/goyo_ground',
        reason: '$dir/styles.xml NormalTheme',
      );
    }
  });

  test('the Android 12+ splash is the ground, in light and dark', () {
    for (final dir in ['values-v31', 'values-night-v31']) {
      final xml = read('$res/$dir/styles.xml');
      expect(
        item(style(xml, 'LaunchTheme'), 'android:windowSplashScreenBackground'),
        '@color/goyo_ground',
        reason: '$dir/styles.xml LaunchTheme',
      );
    }
  });

  // A v31 folder replaces the whole style on Android 12+, so an edit made
  // only to values/styles.xml would silently miss every Android 12+ phone.
  test('the v31 styles are copies of their counterparts plus the splash', () {
    for (final (base, v31) in [
      ('values', 'values-v31'),
      ('values-night', 'values-night-v31'),
    ]) {
      final a = read('$res/$base/styles.xml');
      final b = read('$res/$v31/styles.xml');
      for (final name in ['LaunchTheme', 'NormalTheme']) {
        expect(parent(b, name), parent(a, name), reason: '$v31 $name parent');
        expect(
          item(style(b, name), 'android:windowBackground'),
          item(style(a, name), 'android:windowBackground'),
          reason: '$v31 $name windowBackground',
        );
      }
    }
  });

  test(
    'the icon PNGs stay on disk for the launcher tool, out of the bundle',
    () {
      final pubspec = read('pubspec.yaml');
      final start = pubspec.indexOf('\nflutter:\n');
      final end = pubspec.indexOf('\nflutter_launcher_icons:\n');
      expect(start, isNonNegative);
      expect(end, greaterThan(start));

      final flutterSection = pubspec.substring(start, end);
      expect(flutterSection, contains('\n  assets:\n'));
      expect(
        RegExp(
          r'^\s*-\s*assets/icon/?\s*$',
          multiLine: true,
        ).hasMatch(flutterSection),
        isFalse,
        reason:
            'nothing in lib/ loads assets/icon/, so bundling it only '
            'makes the APK bigger',
      );

      final launcherIcons = pubspec.substring(end);
      expect(
        launcherIcons,
        contains('image_path: "assets/icon/goyo_icon.png"'),
      );
      expect(File('assets/icon/goyo_icon.png').existsSync(), isTrue);
    },
  );
}
