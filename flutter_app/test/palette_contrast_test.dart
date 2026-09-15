import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/contrast.dart';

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
  /// Text tokens, paired with every ground they are actually drawn on.
  void checkTheme(String label, {required bool dark}) {
    test('$label: every text colour is readable on both surfaces', () {
      GoYo.dark = dark;
      // The soft-depth surfaces are grounds too: text sits on the page, in a
      // recessed field, and on a surface floating over the map.
      final grounds = {
        'card': GoYo.card,
        'ground': GoYo.ground,
        'surfaceInset': GoYo.surfaceInset,
        'floatSurface': GoYo.floatSurface,
        // A raised face is lifted in dark mode, so it is a ground of its own.
        'raised on ground': over(GoYo.raisedLift, GoYo.ground),
        'raised on a sheet': over(GoYo.raisedLift, GoYo.floatSurface),
      };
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
        // Both added after the sweep that found them white in one theme:
        // the delete affordance and the unread count sat on `danger`, which
        // is a deep red in light mode and a salmon in dark, and the accent
        // is a fill too -- a switch thumb, a checkbox tick, a timeline dot.
        'destructive fill': [GoYo.onDanger, GoYo.danger],
        'accent fill': [GoYo.onCta, GoYo.accent],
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
      final grounds = <String, Color>{
        'card': GoYo.card,
        'ground': GoYo.ground,
        'surfaceInset': GoYo.surfaceInset,
        'floatSurface': GoYo.floatSurface,
      };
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

  test('soft depth never relies on shadow alone for a boundary', () {
    // Neumorphic edges are, by construction, a few percent off the ground —
    // far below the 3:1 WCAG asks of a control's boundary. The system answers
    // that with a real edge and a real ring, so those are what get measured.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final theme = dark ? 'dark' : 'light';
      final surfaces = <String, Color>{
        'ground': GoYo.ground,
        'surfaceInset': GoYo.surfaceInset,
      };
      final edges = <String, Color>{
        'lineStrong (field and track edge)': GoYo.lineStrong,
        'accent (selected and focus ring)': GoYo.accent,
        'danger (error ring)': GoYo.danger,
      };
      edges.forEach((edge, colour) {
        surfaces.forEach((surface, ground) {
          final ratio = contrast(colour, ground);
          expect(ratio, greaterThanOrEqualTo(3.0),
              reason: 'In $theme mode $edge on $surface is '
                  '${ratio.toStringAsFixed(2)}:1. A ring or edge that cannot '
                  'be seen is a state that does not exist.');
        });
      });
    }
  });

  test('the soft light source is lit from one side and shaded on the other',
      () {
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final ground = GoYo.ground;
      expect(luminance(over(GoYo.depthLight, ground)),
          greaterThan(luminance(ground)),
          reason: 'depthLight must brighten the ground it lands on');
      expect(luminance(over(GoYo.depthShade, ground)), lessThan(luminance(ground)),
          reason: 'depthShade must darken the ground it lands on');
    }
  });

  test('the dark ground stays below the nav bar glass', () {
    // The frozen nav bar is GoYo.card at 26% over the page. Lift the dark
    // ground past the card and that glass starts darkening the page instead
    // of lightening it — a visible change to a component nobody touched.
    GoYo.dark = true;
    expect(luminance(GoYo.ground), lessThanOrEqualTo(luminance(GoYo.card)));
  });

  test('a raised shadow never reaches past its scroll gutter', () {
    // Chip rows and card lists leave GoYoSpace.lg between a surface and the
    // clip edge; a shadow that reaches further is cut off flat.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      for (final s in [...GoYo.raised(), ...GoYo.floatShadow]) {
        final dx = s.offset.dx.abs(), dy = s.offset.dy.abs();
        final reach = s.blurRadius + (dx > dy ? dx : dy);
        expect(reach, lessThanOrEqualTo(GoYoSpace.lg));
      }
    }
  });

  test('a map chip keeps its label readable over any tile', () {
    // The category row on Explore is semi-opaque, so its ink label is read
    // against the face blended with whatever tile is underneath. These are
    // OpenStreetMap's standard colours, from the palest land to a motorway.
    const tiles = {
      'land': Color(0xFFF2EFE9),
      'water': Color(0xFFAAD3DF),
      'motorway': Color(0xFFE892A2),
      'trunk road': Color(0xFFF9B29C),
      'primary road': Color(0xFFFCD6A4),
      'park': Color(0xFFC8FACC),
      'forest': Color(0xFFADD19E),
      'building': Color(0xFFD9D0C9),
      'residential': Color(0xFFE0DFDF),
    };
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final faces = {
        'resting': GoYo.mapChipSurface,
        // A pressed chip's label sits in its well.
        'pressed': GoYo.mapChipWell,
      };
      faces.forEach((state, face) {
        tiles.forEach((name, tile) {
          final ratio = contrast(GoYo.ink, over(face, tile));
          expect(ratio, greaterThanOrEqualTo(4.5),
              reason: 'A $state map chip label is '
                  '${ratio.toStringAsFixed(2)}:1 over $name in '
                  '${dark ? 'dark' : 'light'} mode. Give the face more body '
                  'rather than letting the map show through at the cost of '
                  'the word.');
        });
      });
    }
    GoYo.dark = false;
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
    expect(contrast(GoYo.brass, GoYo.ground), lessThan(4.5),
        reason: 'If brass now clears 4.5:1, brassInk may be redundant — check '
            'deliberately rather than letting the two drift together.');
  });

  testWidgets('the pickers are themed from the palette, not from Material',
      (tester) async {
    // What this catches: the four picker call sites each built a fresh
    // `ColorScheme.dark()` / `.light()` -- the Material BASELINE -- and named
    // three fields on it. Every field they did not name came back as a
    // Material default, and the date-range picker draws on one of them: the
    // days between the two endpoints took the baseline `secondaryContainer`
    // (a cyan) under the baseline `onSurface` (white). 1.8:1, measured off
    // the handset, in the control that shows which days the trip covers.
    //
    // Checking the three pairs the picker actually paints is the only way to
    // see that; nothing that looks at GoYo's own tokens ever would.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final theme = dark ? 'dark' : 'light';
      late ColorScheme scheme;

      // The app's real theme: the picker derives from it, so a bare seeded
      // ThemeData here would measure a scheme the traveller never sees.
      GoogleFonts.config.allowRuntimeFetching = false;
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(
          dark: dark,
          systemBars:
              dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        ),
        home: Builder(builder: (context) {
          scheme = goYoPickerTheme(context).colorScheme;
          return const SizedBox.shrink();
        }),
      ));
      // MaterialApp animates from the previous iteration's theme. Measured
      // mid-flight, the sheet is still the light one under dark-mode ink.
      await tester.pumpAndSettle();

      final pairs = <String, List<Color>>{
        'the selected day': [scheme.onPrimary, scheme.primary],
        'a day in between': [
          scheme.onSecondaryContainer,
          // The range wash is translucent, so measure it composited on the
          // sheet rather than as if it were solid.
          over(scheme.secondaryContainer, scheme.surface),
        ],
        'an unselected day': [scheme.onSurface, scheme.surface],
        // M3 draws the date and time pickers on surfaceContainerHigh.
        'the picker sheet itself': [
          scheme.onSurface,
          scheme.surfaceContainerHigh,
        ],
      };

      pairs.forEach((what, pair) {
        final ratio = contrast(pair[0], pair[1]);
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: 'In $theme mode $what is '
                '${ratio.toStringAsFixed(2)}:1. A picker is a control the '
                'traveller reads dates off, not decoration.');
      });
    }
  });

  test('secondary text on a sent bubble survives being dimmed', () {
    // The bug this pins: one alpha was used for both themes. Light draws
    // `onCta` white on the near-black `abyss` fill and can afford to drop to
    // 0.55; dark draws it as `abyss` on mid-tone `verdigris`, where the same
    // 0.55 measured 2.76:1. The voice duration, the timestamps, the "edited"
    // label, the deleted-message row and the entire reply quote were all
    // below 4.5:1 -- in dark only, which is why reading the light theme said
    // everything was fine.
    //
    // The numbers below are the LIGHT alphas, passed through GoYo.dimOnCta
    // exactly as the widget passes them. Revert that helper to `light` and
    // seven of these fail.
    for (final dark in [false, true]) {
      GoYo.dark = dark;
      final theme = dark ? 'dark' : 'light';

      // The quote strip is a translucent wash ON the fill, so anything drawn
      // in it is measured against the composite, not against the fill.
      final quoteStrip =
          over(GoYo.onCta.withValues(alpha: 0.08), GoYo.ctaFill);

      final cases = <String, List<Object>>{
        // what                       light alpha, ground,     minimum
        'the voice-note duration': [0.55, GoYo.ctaFill, 4.5],
        'the timestamp and "edited"': [0.6, GoYo.ctaFill, 4.5],
        '"You deleted this"': [0.6, GoYo.ctaFill, 4.5],
        'the deleted-message icon': [0.55, GoYo.ctaFill, 3.0],
        'the reply quote label': [0.75, quoteStrip, 4.5],
        'the reply quote text': [0.72, quoteStrip, 4.5],
        'the reply quote mic icon': [0.7, quoteStrip, 3.0],
      };

      cases.forEach((what, spec) {
        final ground = spec[1] as Color;
        final ink = GoYo.onCta.withValues(alpha: GoYo.dimOnCta(spec[0] as double));
        final ratio = contrast(over(ink, ground), ground);
        expect(ratio, greaterThanOrEqualTo(spec[2] as double),
            reason: 'In $theme mode $what is ${ratio.toStringAsFixed(2)}:1 '
                'against its own bubble. Dimming is a tone, not a licence to '
                'stop being readable.');
      });
    }
  });

  tearDown(() => GoYo.dark = false);
}
