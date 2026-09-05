import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the traveller chose: follow the phone, or force one of the two.
enum GoYoTheme { system, light, dark }

/// Device-level theme choice (not tied to an account, so it works before
/// signing in). Persisted in SharedPreferences.
///
/// The value this notifier carries is the RESOLVED brightness — true meaning
/// dark — because that is what every widget wants. [mode] is the choice
/// behind it, and the two differ whenever the choice is `system`.
class ThemeController extends ValueNotifier<bool> {
  ThemeController._() : super(false);

  static final ThemeController instance = ThemeController._();

  /// Legacy key: a bare bool from when the only options were on and off.
  static const _prefKey = 'goyo_dark_mode';
  static const _modeKey = 'goyo_theme_mode';

  GoYoTheme _mode = GoYoTheme.system;
  GoYoTheme get mode => _mode;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_modeKey);
    if (saved != null) {
      _mode = GoYoTheme.values.firstWhere((m) => m.name == saved,
          orElse: () => GoYoTheme.system);
    } else if (prefs.containsKey(_prefKey)) {
      // Carry over a choice made before `system` existed, so nobody's phone
      // silently changes appearance on update.
      _mode = (prefs.getBool(_prefKey) ?? false)
          ? GoYoTheme.dark
          : GoYoTheme.light;
      await prefs.setString(_modeKey, _mode.name);
    }
    _resolve();
  }

  Future<void> setMode(GoYoTheme next) async {
    _mode = next;
    // Resolve BEFORE persisting. A switch has to answer on the frame the
    // finger lifted, and SharedPreferences is a round trip to disk — with the
    // write first, every toggle sat waiting on I/O before anything moved.
    // The choice is still saved, it just isn't on the path between the tap
    // and the repaint.
    _resolve();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modeKey, next.name);
  }

  /// Kept so the existing one-tap switches still work: it flips between light
  /// and dark, leaving `system` behind, which is what tapping a sun/moon
  /// plainly means.
  Future<void> toggle() => setMode(value ? GoYoTheme.light : GoYoTheme.dark);

  /// Recompute the resolved brightness. Called on load, on a choice, and when
  /// the phone's own setting changes while `system` is selected.
  void _resolve() {
    final resolved = switch (_mode) {
      GoYoTheme.light => false,
      GoYoTheme.dark => true,
      GoYoTheme.system =>
        PlatformDispatcher.instance.platformBrightness == Brightness.dark,
    };
    GoYo.dark = resolved;
    value = resolved;          // notifies only when it actually changed
  }

  /// The phone's light/dark setting moved. Only matters under `system`.
  void systemBrightnessChanged() {
    if (_mode == GoYoTheme.system) _resolve();
  }
}

/// GoYo brand palette — shared across all pages.
///
/// Brand colors (abyss, verdigris, brass) are constant across themes; the
/// surface and text tokens below switch with [dark].
class GoYo {
  static bool dark = false;

  // Brand constants — identical in light and dark mode.
  static const Color abyss = Color(0xFF0F1B3B);
  static const Color verdigris = Color(0xFF4EE2D6);
  static const Color verdigrisDeep = Color(0xFF17BBAE);
  static const Color brass = Color(0xFFFFB020);

  // Semantic, theme-aware tokens.
  /// Page background.
  static Color get bg => dark ? const Color(0xFF0B0E14) : const Color(0xFFF6F8FB);

  /// Card / sheet / elevated surface.
  static Color get card => dark ? const Color(0xFF161B28) : Colors.white;

  /// Hairline borders and dividers.
  static Color get line => dark ? const Color(0xFF272E41) : const Color(0xFFE8ECF2);

  /// Primary text ("ink"): the brand dark in light mode, near-white in dark.
  static Color get ink => dark ? const Color(0xFFE8ECF5) : abyss;

  /// Secondary text.
  static Color get textMuted =>
      dark ? const Color(0xFF97A0B5) : const Color(0xFF6E7787);

  /// Destructive actions (delete, log out, clear).
  static Color get danger =>
      dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);

  /// Soft background behind destructive actions.
  static Color get dangerTint =>
      dark ? const Color(0xFF35191D) : const Color(0xFFFDECEC);

  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: dark
              ? Colors.black.withValues(alpha: 0.35)
              : abyss.withValues(alpha: 0.06),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];
}

// ═══════════════════════════════════════════════════════════════════════════
// The design system
// ═══════════════════════════════════════════════════════════════════════════
//
// Built to the apple-design standard (see memory: goyo-ui-standard-apple).
// These exist because the app had grown twelve different corner radii, a dozen
// ad-hoc text styles and no shared sense of motion — every screen was locally
// reasonable and the set of them was not. Tokens fix that at the source: a
// screen that uses them is consistent without anyone policing it.

/// The corner scale. Four steps, each with a job.
///
/// Sizes in between were the problem — an 11 next to a 12 next to a 14 reads
/// as carelessness even when nobody can name why.
abstract final class GoYoRadius {
  /// Chips, badges, small inline controls.
  static const double chip = 10;

  /// The default. Buttons, list rows, popovers, small cards.
  static const double control = 14;

  /// Cards and panels that hold real content.
  static const double card = 20;

  /// Sheets and anything that meets the screen edge.
  static const double sheet = 26;

  /// Fully round — avatars, FABs, pills. Named so the intent is legible
  /// rather than expressed as an arbitrary large number.
  static const double pill = 999;
}

/// Type, with tracking that changes with size.
///
/// Letters read too far apart as they grow, so display sizes get negative
/// tracking and small text gets a touch of positive — a single letterSpacing
/// across the scale is wrong at one end or the other. Leading moves the other
/// way: tight on headings, generous on body.
abstract final class GoYoType {
  /// The wordmark on the sign-in screen. Brand, not interface — it is the
  /// only text in the app that is allowed to be this size, and it is named
  /// here so it reads as a deliberate exception rather than a stray literal.
  static TextStyle get wordmark => const TextStyle(
        fontSize: 38, height: 1.05, letterSpacing: -1,
        fontWeight: FontWeight.w800, color: Colors.white,
      );

  static TextStyle get display => TextStyle(
        fontSize: 30, height: 1.1, letterSpacing: -0.6,
        fontWeight: FontWeight.w800, color: GoYo.ink,
      );

  static TextStyle get title => TextStyle(
        fontSize: 22, height: 1.18, letterSpacing: -0.4,
        fontWeight: FontWeight.w800, color: GoYo.ink,
      );

  static TextStyle get heading => TextStyle(
        fontSize: 17, height: 1.25, letterSpacing: -0.2,
        fontWeight: FontWeight.w700, color: GoYo.ink,
      );

  static TextStyle get body => TextStyle(
        fontSize: 15, height: 1.45, letterSpacing: 0,
        fontWeight: FontWeight.w400, color: GoYo.ink,
      );

  /// Body size carrying weight: a row title, a button label, the answer to a
  /// question rather than the question.
  ///
  /// Emphasis is a weight, not a size — it adds presence without taking more
  /// room. Leaving that unnamed is what produced thirty different bold styles
  /// between 12.5 and 15.5, each one reasonable alone.
  static TextStyle get strong => TextStyle(
        fontSize: 15, height: 1.3, letterSpacing: -0.2,
        fontWeight: FontWeight.w700, color: GoYo.ink,
      );

  /// The same emphasis one step down: a chip, a badge, an inline action.
  static TextStyle get strongSmall => TextStyle(
        fontSize: 13, height: 1.3, letterSpacing: -0.1,
        fontWeight: FontWeight.w700, color: GoYo.ink,
      );

  /// Secondary text. Muted rather than smaller wherever possible — shrinking
  /// text to de-emphasise it costs legibility that weight and colour do not.
  static TextStyle get subtle => TextStyle(
        fontSize: 13.5, height: 1.4, letterSpacing: 0,
        color: GoYo.textMuted,
      );

  /// Captions, timestamps, counts.
  static TextStyle get caption => TextStyle(
        fontSize: 11.5, height: 1.3, letterSpacing: 0.1,
        color: GoYo.textMuted,
      );

  /// Safety numbers and key fingerprints — the app's only monospace.
  ///
  /// Proportional digits would let two different codes look alike at a glance,
  /// which is the one thing a fingerprint must never do. Named here so the
  /// next code to be compared by eye picks the same face.
  static TextStyle get mono => GoogleFonts.robotoMono(
        fontSize: 15, height: 1.4, letterSpacing: 1.2,
        fontWeight: FontWeight.w700, color: GoYo.ink,
      );

  /// Section eyebrows. The only place uppercase belongs, and it needs the
  /// extra tracking or the capitals crowd each other.
  static TextStyle get label => TextStyle(
        fontSize: 11, height: 1.2, letterSpacing: 0.7,
        fontWeight: FontWeight.w700, color: GoYo.textMuted,
      );
}

/// Motion.
///
/// Springs rather than fixed curves for anything a finger drives, because a
/// spring can be re-targeted mid-flight and a curve cannot. Critically damped
/// by default — overshoot on a menu that merely appeared feels wrong; it is
/// right only when a real flick preceded it.
abstract final class GoYoMotion {
  /// The default: settles without bouncing.
  static const Duration settle = Duration(milliseconds: 320);
  static const Curve settleCurve = Curves.easeOutCubic;

  /// After a gesture that carried momentum — a flick, a drag release.
  static const Duration momentum = Duration(milliseconds: 400);
  static const Curve momentumCurve = Curves.easeOutBack;

  /// Presses. Short enough to feel instant, long enough to be seen.
  static const Duration press = Duration(milliseconds: 90);

  /// A small state change that is not a press and not a transition: a chip
  /// selecting, a row highlighting, a chevron turning, a caption expanding.
  ///
  /// This is the step the scale was missing, and its absence is why the app
  /// had accumulated nine different values between 120ms and 260ms for the
  /// same gesture. Nothing at this size earns its own timing.
  static const Duration quick = Duration(milliseconds: 200);

  /// Reduced motion is a gentler equivalent, not the absence of feedback:
  /// callers swap movement for a cross-fade and keep the duration.
  static bool calm(BuildContext context) =>
      MediaQuery.of(context).disableAnimations;
}
