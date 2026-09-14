import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The scale only holds if new code joins it.
///
/// Radii and timings written as bare numbers are the way a design system
/// rots: each one is defensible on its own and the set stops being a set.
/// These tests read the source and fail on a literal that belongs to a token,
/// so the next person either uses the token or comes here and argues for the
/// exception in writing.
void main() {
  final lib = Directory('lib');

  Iterable<File> dartFiles() => lib
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      // The tokens themselves have to state their own values somewhere.
      .where((f) => !f.path.endsWith('app_theme.dart'));

  /// Radii that are a proportion of the thing they round rather than a step
  /// on the scale: a 4px-tall bar wants a 2px radius whatever the scale says.
  const allowedRadii = {
    '2', // grabbers, quote strips, progress tracks
    '3', // the sign-up step bar, 5px tall
    '4', // page dots and progress tracks, 7-8px tall
    '16', // chat bubbles, which carry their own asymmetric shape
  };

  /// Timings that are not interaction feedback and so are not on the scale.
  const allowedDurations = {
    '550', // the celebration badge's elastic pop
    '700', // the profile level-up flourish
    '2600', // the confetti fall
  };

  test('every radius on the scale is written as its token', () {
    final offenders = <String>[];
    final radius = RegExp(r'Radius\.circular\(([0-9.]+)\)');

    for (final file in dartFiles()) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final m in radius.allMatches(lines[i])) {
          if (!allowedRadii.contains(m.group(1))) {
            offenders.add('${file.path}:${i + 1}  ${m.group(0)}');
          }
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use GoYoRadius.chip/control/card/sheet/pill. If this really '
            'is a proportional radius on a thin element, add it to '
            'allowedRadii above with the reason.\n${offenders.join('\n')}');
  });

  test('every interaction timing is written as its token', () {
    final offenders = <String>[];
    final ms = RegExp(r'Duration\(milliseconds:\s*([0-9]+)\)');
    // Waiting is not animating: a timeout or a poll has nothing on screen.
    final notMotion = RegExp(
        r'timeout|delay|debounce|Future\.delayed|interval|period|autoplay',
        caseSensitive: false);

    for (final file in dartFiles()) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (notMotion.hasMatch(lines[i])) continue;
        for (final m in ms.allMatches(lines[i])) {
          if (!allowedDurations.contains(m.group(1))) {
            offenders.add('${file.path}:${i + 1}  ${m.group(0)}');
          }
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use GoYoMotion.press/quick/settle/momentum. If this is a '
            'one-off flourish rather than interaction feedback, add it to '
            'allowedDurations above with the reason.\n${offenders.join('\n')}');
  });

  test('type is chosen from the scale, not spelled out at the call site', () {
    // The failure this catches is quiet: a hundred headings existed in
    // forty-one combinations and each one looked reasonable on its own.
    // Picking a font family and size by hand is how that happens, so the
    // font package is reachable from exactly two places — the scale that
    // defines the styles, and the theme that sets the app-wide family.
    final offenders = <String>[];

    for (final file in dartFiles()) {
      if (file.path.endsWith('main.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('GoogleFonts.')) {
          offenders.add('${file.path}:${i + 1}');
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use a GoYoType style. If a genuinely new one is needed, add '
            'it to GoYoType with its reason rather than inlining a font '
            'here.\n${offenders.join('\n')}');
  });

  /// Pages whose body type has been migrated onto GoYoType. The list is here
  /// rather than "all of lib" because the migration is going file by file —
  /// add a page as it is done, and the rule then holds it there.
  const migratedPages = {
    'home_page.dart',
    'explore_page.dart',
    'saved_page.dart',
    'profile_page.dart',
    'connect_page.dart',
    'soft.dart',
    'category_illustration.dart',
  };

  /// Files that have moved onto the soft-depth components. Same shape as
  /// [migratedPages]: a file joins when its migration is finished, and the
  /// rule below then holds it there.
  const softPages = {
    'soft.dart',
    'category_illustration.dart',
    'home_page.dart',
    'explore_page.dart',
    'place_sheet.dart',
    'account_settings_page.dart',
    'notification_settings_page.dart',
    'blocked_travellers_page.dart',
    'login_security_page.dart',
    'personal_info_page.dart',
    'login_page.dart',
    'signup_flow_page.dart',
    'action_popover.dart',
    'coming_soon_page.dart',
    'placeholder_page.dart',
    'profile_page.dart',
    'celebration_overlay.dart',
    'refer_friend_page.dart',
    'help_page.dart',
    'legal_pages.dart',
    'travel_preferences_page.dart',
    'slide_to_complete.dart',
    'trip_notes_popover.dart',
    'itinerary_map_page.dart',
    'itinerary_wizard.dart',
    'saved_page.dart',
    'connect_page.dart',
    'connect_search_page.dart',
    'message_bubble.dart',
    'biometric_auth_sheet.dart',
    'nearby_mesh_page.dart',
    'nearby_chat_page.dart',
    'nearby_broadcast_page.dart',
    'mesh_moderation_sheet.dart',
    'user_avatar.dart',
  };

  test('a soft page takes its depth and icon sizes from the system', () {
    // Before the redesign there were ~22 hand-written BoxShadows, two named
    // elevations each surface picked between by feel, and twelve different
    // icon sizes in three files. A migrated file gets depth from
    // SoftSurface / GoYo.raised / GoYo.floatShadow and icon sizes from
    // GoYoIconSize, or explains itself.
    //
    // The escape hatch is for art that is not interface: a map pin's drop
    // shadow, a photo's scrim. Append  // ignore: soft-depth  and say what it
    // is.
    final offenders = <String>[];
    final banned = RegExp(
        r'\bBoxShadow\(|GoYo\.softShadow\b|GoYo\.glassShadow\b'
        // An Icon whose size is a bare number. One level of nested parens is
        // enough for `color: GoYo.x.withValues(alpha: .6)` inside the call.
        r'|\bIcon\((?:[^()]|\([^()]*\))*?\bsize:\s*[0-9.]+');

    for (final file in dartFiles()) {
      final name = file.path.split(RegExp(r'[/\\]')).last;
      if (!softPages.contains(name)) continue;
      final source = file.readAsStringSync();
      final lines = source.split('\n');
      for (final m in banned.allMatches(source)) {
        final line = '\n'.allMatches(source.substring(0, m.start)).length;
        final text = lines[line];
        if (text.contains('ignore: soft-depth')) continue;
        offenders.add('${file.path}:${line + 1}  ${text.trim()}');
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use SoftSurface (or GoYo.raised / GoYo.floatShadow) for depth '
            'and GoYoIconSize for icons. If this is art rather than interface, '
            'append  // ignore: soft-depth  with what it is.\n'
            '${offenders.join('\n')}');
  });

  test('a migrated page picks its body type from the scale', () {
    // The hole the other three tests left open. Radii and timings were being
    // watched while ~500 hand-rolled TextStyles accumulated underneath them,
    // in forty-odd combinations of size and weight that each looked
    // reasonable alone — 12.5 next to 13 next to 13.5, all doing one job.
    //
    // The scale spans 12–25px. BELOW 12 is deliberate small chrome (badge and
    // pill labels, counters) where a jump to the nearest step would overflow
    // the thing it sits in, and 26+ is text sized to its container rather
    // than to the scale — an avatar's initial fills the circle it is drawn
    // in, the same way a 4px bar takes a 2px radius.
    final offenders = <String>[];
    final size = RegExp(r'fontSize:\s*([0-9.]+)');

    for (final file in dartFiles()) {
      final name = file.path.split(RegExp(r'[/\\]')).last;
      if (!migratedPages.contains(name)) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final m in size.allMatches(lines[i])) {
          final value = double.parse(m.group(1)!);
          if (value >= 12 && value < 26) {
            offenders.add('${file.path}:${i + 1}  fontSize: ${m.group(1)}');
          }
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use a GoYoType style — display/title/heading/strong/body/'
            'strongSmall/subtle/caption/label — with .copyWith() for a colour '
            'the token does not already carry. If this really is text sized to '
            'its container rather than to the scale, say so here.\n'
            '${offenders.join('\n')}');
  });

  test('the accent is chosen by the ground, not by the call site', () {
    // verdigris and verdigrisDeep are two WEIGHTS of one colour. Which one is
    // right depends on what is behind it, which a call site is in no position
    // to know -- and the evidence is unambiguous: of 405 uses, 8 picked
    // correctly and the rest painted the light-ground weight onto dark
    // surfaces at 3.2:1, so switches that were on looked off and outlined
    // buttons disappeared.
    //
    // GoYo.accent resolves the weight from the theme. The raw constants are
    // for a FILL you control -- a brand panel, a map pin, a glow -- where you
    // already know the ground because you drew it.
    final offenders = <String>[];

    for (final file in dartFiles()) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].contains('GoYo.verdigrisDeep')) continue;
        if (lines[i].contains('ignore: accent-fill')) continue;
        offenders.add('${file.path}:${i + 1}');
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use GoYo.accent. If this really is a fill whose ground you '
            'control, append the comment  // ignore: accent-fill  and say '
            'what the ground is.'
            '\n${offenders.length} site(s):\n${offenders.take(25).join('\n')}');
  });

  test('the brand dark is not used as a fill', () {
    // GoYo.abyss is 1.14:1 against the dark page, so as a fill it is a
    // shapeless void in dark mode — which is exactly what happened to every
    // selected chip, tab and day pill. A control that means "selected" wants
    // GoYo.ctaFill; a floating notice wants GoYo.inverseSurface. abyss stays
    // a FOREGROUND colour, and the brand screen it is named for.
    final offenders = <String>[];
    // A ternary whose OTHER arm is a surface token is a fill; one whose
    // other arm is a text colour is a foreground, and abyss is correct
    // there (it is what sits on a verdigris or brass fill).
    //
    // Both halves were widened after a sweep found four fills the first
    // version could not see. It read each file a LINE AT A TIME, so a ternary
    // the formatter had wrapped over three lines matched nothing; and it knew
    // only the name `backgroundColor`, while ChoiceChip spells the same thing
    // `selectedColor`. Three chip rows and a segmented control were invisible
    // when selected in dark mode the whole time this test was passing.
    // The soft-depth surfaces joined in 2026-09: a ternary between abyss and
    // the new ground is the same void in dark mode as one with bg.
    const surface =
        r'(GoYo\.(card|bg|line|ground|surfaceInset|floatSurface)|Colors\.transparent)';
    final asFill = RegExp(
        r'(backgroundColor|selectedColor|activeColor|fillColor)\s*:\s*'
        r'GoYo\.abyss\b'
        '|' r'GoYo\.abyss\s*:\s*' '$surface'
        '|' '$surface' r'\s*:\s*GoYo\.abyss\b');

    for (final file in dartFiles()) {
      final name = file.path.split(RegExp(r'[/\\]')).last;
      // The sign-in screen is a deliberate full-bleed brand surface — it is
      // the one place the brand dark IS the page.
      if (name == 'login_page.dart') continue;
      // Read the whole file rather than line by line: a wrapped ternary is
      // still a fill, and that is exactly the form that got through.
      final source = file.readAsStringSync();
      for (final m in asFill.allMatches(source)) {
        final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
        offenders.add('${file.path}:$line  '
            '${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}');
      }
    }

    expect(offenders, isEmpty,
        reason: 'Use GoYo.ctaFill for a selected/primary fill, or '
            'GoYo.inverseSurface for something that must stand off the '
            'page.\n${offenders.join('\n')}');
  });

  test('the scale itself has no duplicate steps', () {
    // Two names for one value is how a scale starts drifting: callers pick by
    // feel rather than by meaning, and the two then diverge.
    final source = File('lib/app_theme.dart').readAsStringSync();

    List<String> valuesIn(String className) {
      final body = RegExp('abstract final class $className {(.*?)\\n}',
              dotAll: true)
          .firstMatch(source)!
          .group(1)!;
      return RegExp(r'=\s*([0-9]+);')
          .allMatches(body)
          .map((m) => m.group(1)!)
          .toList();
    }

    final radii = valuesIn('GoYoRadius');
    expect(radii.toSet().length, radii.length, reason: 'duplicate radius step');

    for (final scale in ['GoYoSpace', 'GoYoIconSize']) {
      final steps = valuesIn(scale);
      // An empty match would pass the duplicate check without checking
      // anything, which is what a `4.0` spelling would cause.
      expect(steps, isNotEmpty, reason: '$scale steps must be whole numbers');
      expect(steps.toSet().length, steps.length,
          reason: 'duplicate $scale step');
    }
  });
}
