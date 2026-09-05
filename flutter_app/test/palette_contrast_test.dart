import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';

/// A colour that cannot be read is not a design decision, it is a bug.
///
/// This exists because it caught one. The obvious mid-green for [GoYo.success]
/// looked completely fine next to the other tokens and reached only 3.1:1 on
/// the light ground — and it is used on a 12px XP figure, not on a decorative
/// dot. Nothing about the swatch said so; the arithmetic did.
///
/// WCAG 2.1 AA wants 4.5:1 for normal text. Every token below is used as text
/// somewhere, so every token below is held to it, in both themes.
void main() {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

  double luminance(Color c) =>
      0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);

  double contrast(Color a, Color b) {
    final la = luminance(a), lb = luminance(b);
    final hi = math.max(la, lb), lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Text tokens, paired with every ground they are actually drawn on.
  void checkTheme(String label, {required bool dark}) {
    test('$label: every text colour is readable on both surfaces', () {
      GoYo.dark = dark;
      final grounds = {'bg': GoYo.bg, 'card': GoYo.card};
      final text = <String, Color>{
        'ink': GoYo.ink,
        'textMuted': GoYo.textMuted,
        // Was `dark ? verdigris : verdigrisDeep` — which asserted a pairing
        // the app did not implement. 397 of 405 call sites used a raw
        // constant instead, so this passed while the app painted the
        // light-ground weight onto dark surfaces. Assert the token call
        // sites are actually told to use.
        'accent': GoYo.accent,
        'brassInk': GoYo.brassInk,
        'success': GoYo.success,
        'danger': GoYo.danger,
      };

      final failures = <String>[];
      text.forEach((name, colour) {
        grounds.forEach((groundName, ground) {
          final ratio = contrast(colour, ground);
          if (ratio < 4.5) {
            failures.add('$name on $groundName is '
                '${ratio.toStringAsFixed(2)}:1 (needs 4.5:1)');
          }
        });
      });

      expect(failures, isEmpty,
          reason: 'Darken the light value or lighten the dark one. If a token '
              'is genuinely never used for text, take it out of this list and '
              'say why.\n${failures.join('\n')}');
    });
  }

  checkTheme('light', dark: false);
  checkTheme('dark', dark: true);

  test('the filled button can be read in both themes', () {
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final ratio = contrast(GoYo.onCta, GoYo.ctaFill);
      expect(ratio, greaterThanOrEqualTo(4.5),
          reason: 'onCta on ctaFill is ${ratio.toStringAsFixed(2)}:1 in '
              '${dark ? 'dark' : 'light'} mode. The primary action is the one '
              'control that must never be borderline.');
    }
  });

  test('a filled badge can be read in both themes', () {
    // The gap the first version of this test had: it checked text against the
    // page and card grounds, but a badge is text on a FILL. The entry-cost
    // badge was white on the metallic at 3.02:1 and passed anyway, because
    // nothing here looked at that pair.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final pairs = <String, List<Color>>{
        'paid badge': [GoYo.onBrass, GoYo.brass],
        'free badge': [GoYo.onSuccess, GoYo.success],
      };
      pairs.forEach((name, pair) {
        final ratio = contrast(pair[0], pair[1]);
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: '$name is ${ratio.toStringAsFixed(2)}:1 in '
                '${dark ? 'dark' : 'light'} mode. A badge is text on a fill — '
                'check the pair, not the fill against the page.');
      });
    }
  });

  test('a fill is distinguishable from the page it sits on', () {
    // The gap that let selected states disappear. Everything here checked a
    // FOREGROUND against its ground; nothing checked whether a fill could be
    // told apart from the surface behind it. GoYo.abyss was used as the
    // "selected" fill for chips, tabs, day pills, chat bubbles and buttons —
    // and against the dark page it is 1.14:1, so selected and unselected
    // looked identical and your own chat bubbles had no edges.
    //
    // 3:1 is the WCAG threshold for a non-text boundary, which is what a
    // fill's edge is.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final fills = <String, Color>{
        'ctaFill': GoYo.ctaFill,
        'inverseSurface': GoYo.inverseSurface,
      };
      final grounds = <String, Color>{'bg': GoYo.bg, 'card': GoYo.card};
      fills.forEach((fillName, fill) {
        grounds.forEach((groundName, ground) {
          final ratio = contrast(fill, ground);
          expect(ratio, greaterThanOrEqualTo(3.0),
              reason: '$fillName on $groundName is '
                  '${ratio.toStringAsFixed(2)}:1 in '
                  '${dark ? 'dark' : 'light'} mode. A control whose fill '
                  'matches the page has no edge, so a selected state reads '
                  'as unselected.');
        });
      });
    }
  });

  test('the inverse surface can carry its own text', () {
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final ratio = contrast(GoYo.onInverseSurface, GoYo.inverseSurface);
      expect(ratio, greaterThanOrEqualTo(4.5),
          reason: 'onInverseSurface on inverseSurface is '
              '${ratio.toStringAsFixed(2)}:1 in ${dark ? 'dark' : 'light'} '
              'mode — a snackbar nobody can read is a message nobody gets.');
    }
  });

  test('the metallic is not mistaken for a text colour', () {
    // GoYo.brass is the decorative weight and does NOT clear 4.5:1 on the
    // light ground — that is why GoYo.brassInk exists. Pinning it here so a
    // future "simplification" that collapses the two is caught rather than
    // quietly making every brass label unreadable.
    GoYo.dark = false;
    expect(contrast(GoYo.brass, GoYo.bg), lessThan(4.5),
        reason: 'If brass now clears 4.5:1, brassInk may be redundant — check '
            'deliberately rather than letting the two drift together.');
  });

  tearDown(() => GoYo.dark = false);
}
