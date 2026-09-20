import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';

/// The bottom navigation bar is frozen.
///
/// The soft-depth redesign restyles every surface in the app EXCEPT this one,
/// by the traveller-facing owner's explicit instruction ("don't touch bottom
/// navigation bar keep it as it"). A redesign that sweeps through shared
/// tokens can change a component without ever opening its file, so "nobody
/// edited the nav bar" is not enough: this pins both its source and the value
/// of every token it reads.
///
/// If a change here is intended, it is a decision for the owner, not a test to
/// update in passing. Record the new hash only once they have asked for it.
void main() {
  String source() =>
      // Normalised, so a CRLF checkout on Windows hashes the same as LF.
      File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  String sha(String s) => sha256.convert(utf8.encode(s)).toString();

  test('the nav bar widgets are byte-for-byte unchanged', () {
    final s = source();
    final start = s.indexOf('class _LiquidGlassNavBar');
    final glow = s.indexOf('class _GlowCapsule');
    expect(start, isNonNegative, reason: '_LiquidGlassNavBar not found');
    expect(glow, greaterThan(start), reason: '_GlowCapsule not found after it');
    final end = s.indexOf('\n}\n', glow) + 3;

    expect(
      sha(s.substring(start, end)),
      '0594c90e837c6837120dd9f2554d4d04f43e912c6120fe5ad8dc7da090b9802f',
      reason: '_LiquidGlassNavBar or _GlowCapsule changed. The nav bar is '
          'frozen by the owner; see this file\'s header.',
    );
  });

  test('the nav bar tabs are unchanged', () {
    final s = source();
    final a = s.indexOf('  static const _navItems = [');
    expect(a, isNonNegative, reason: '_navItems not found');
    final b = s.indexOf('];', a) + 2;
    expect(
      sha(s.substring(a, b)),
      '1f950f604acdfe7831b808a48bcb004bee2b1b2d23439eb448db4273bf67c343',
      reason: 'The nav bar tab icons or labels changed.',
    );
  });

  /// Not the frozen widget, but the one thing its call site must keep doing.
  test('the bar is still given text at its designed size', () {
    final s = source();
    final bar = s.indexOf('bottomNavigationBar:');
    expect(bar, isNonNegative, reason: 'bottomNavigationBar not found');
    final barSite = s.substring(bar, s.indexOf('_LiquidGlassNavBar(', bar));
    expect(
      barSite,
      contains('withClampedTextScaling'),
      reason: 'The capsule cannot hold a scaled-up label: at 200 % it read '
          '"Ho…" and at 115 % it cut "Explore" (QA A-10). The bar itself is '
          'frozen, so the limit lives at this call site — keep it here.',
    );
    expect(barSite, contains('maxScaleFactor: 1.0'));
  });

  test('every token the nav bar reads keeps its value, in both themes', () {
    // The redesign adds tokens instead of retuning these for exactly this
    // reason. Values recorded 2026-09-14 from 1.0.0+35.
    const expected = {
      false: {
        'card': Color(0xFFFFFFFF),
        'accent': Color(0xFF1F6F69),
        'ink': Color(0xFF0B1F2A),
      },
      true: {
        'card': Color(0xFF141B22),
        'accent': Color(0xFF48B3A9),
        'ink': Color(0xFFE9EDF0),
      },
    };
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final actual = {
        'card': GoYo.card,
        'accent': GoYo.accent,
        'ink': GoYo.ink,
      };
      expected[dark]!.forEach((name, colour) {
        expect(actual[name]!.toARGB32(), colour.toARGB32(),
            reason: '$name changed in ${dark ? 'dark' : 'light'} mode');
      });

      final glass = GoYo.glassShadow.single;
      expect(glass.blurRadius, 28);
      expect(glass.offset, const Offset(0, 10));
      expect(
        glass.color.toARGB32(),
        dark
            ? Colors.black.withValues(alpha: 0.55).toARGB32()
            : GoYo.abyss.withValues(alpha: 0.13).toARGB32(),
      );
    }
    expect(GoYo.verdigris.toARGB32(), 0xFF48B3A9);
    expect(GoYoMotion.quick, const Duration(milliseconds: 200));
    expect(GoYoRadius.pill, 999);
    expect(GoYoRadius.sheet, 26);
  });

  tearDown(() => GoYo.dark = false);
}
