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
/// "Deep ocean and brass". The old palette was a navy with a neon cyan on it,
/// which read as software rather than as travel — a bright saturated accent is
/// what makes an interface look like a dashboard. This one moves the ground to
/// a deep petrol, the accent to a muted jewel green that does not glow, and
/// keeps a single metallic for the moments that are genuinely worth marking.
///
/// The discipline that makes it read as premium is restraint, not richness:
/// [brass] is for arrival — a level earned, a trip finished — and appears on
/// almost no ordinary screen. An accent everywhere is an accent nowhere.
///
/// Brand colors (abyss, verdigris, brass) are constant across themes; the
/// surface and text tokens below switch with [dark].
class GoYo {
  static bool dark = false;

  // ── Brand constants — identical in light and dark mode ──────────────────

  /// The brand dark. A petrol blue-green with the depth navy was reaching for.
  static const Color abyss = Color(0xFF0B1F2A);

  /// The accent, at the weight that reads on a DARK ground.
  static const Color verdigris = Color(0xFF48B3A9);

  /// The same accent at the weight that reads on a LIGHT ground — 5.5:1 on
  /// [bg], so it is legible as body text, which the lighter one is not.
  /// The pairing is the same one the old teal/tealDark had, and call sites
  /// pick with `GoYo.dark ? verdigris : verdigrisDeep`.
  static const Color verdigrisDeep = Color(0xFF1F6F69);

  /// **The accent to use for anything drawn ON a page or card** — an icon, a
  /// label, a border, a spinner, a selected state.
  ///
  /// [verdigris] and [verdigrisDeep] are two WEIGHTS of one colour, not two
  /// colours, and picking between them is a function of the ground rather
  /// than a choice a call site should be making. Leaving that to call sites
  /// produced exactly what you would expect: of 405 uses, 8 picked correctly
  /// and the rest painted the light-ground weight onto dark surfaces at
  /// 3.2:1. Reach for this, and reach for the raw constants only when the
  /// ground is a FILL you control — a brand panel, a map pin, a glow.
  static Color get accent => dark ? verdigris : verdigrisDeep;

  /// The metallic. Decorative weight — for fills, rules and glows, never for
  /// small text on a light ground, where it only reaches 2.9:1. Use
  /// [brassInk] when it has to be read.
  static const Color brass = Color(0xFFC08A3E);

  // ── Semantic, theme-aware tokens ────────────────────────────────────────

  /// Page background. Warm off-white rather than a cool grey: a gallery wall,
  /// not a spreadsheet.
  static Color get bg => dark ? const Color(0xFF0A0F14) : const Color(0xFFF7F5F1);

  /// Card / sheet / elevated surface.
  static Color get card => dark ? const Color(0xFF141B22) : Colors.white;

  /// Hairline borders and dividers. Carries the ground's warmth in light mode,
  /// or it reads as a grey line drawn on a cream page.
  static Color get line => dark ? const Color(0xFF232C36) : const Color(0xFFE6E2DA);

  /// Primary text ("ink"): the brand dark in light mode, near-white in dark.
  static Color get ink => dark ? const Color(0xFFE9EDF0) : abyss;

  /// Secondary text.
  static Color get textMuted =>
      dark ? const Color(0xFF93A1AD) : const Color(0xFF5C6B72);

  /// Brass at a weight that can be read — 6:1 on [bg]. The metallic itself is
  /// too light to carry text on a pale ground.
  static Color get brassInk =>
      dark ? const Color(0xFFD9A85C) : const Color(0xFF8A5F20);

  /// Confirmation — a visit claimed, a spot verified, a route walkable.
  ///
  /// New token. Two files had independently reached for the same
  /// `Color(0xFF22C55E)`, which is how a palette acquires a fifth colour
  /// nobody chose.
  /// The light value is darker than it looks like it should be on purpose: at
  /// the obvious mid-green it only reached 3.1:1 on [bg], and this is text on
  /// a profile at 12px, not a decorative dot. 5.2:1 puts it in line with the
  /// other light-mode tokens rather than making it the one nobody can read.
  static Color get success =>
      dark ? const Color(0xFF3FBF8A) : const Color(0xFF15754B);

  /// Soft background behind a confirmation.
  static Color get successTint =>
      dark ? const Color(0xFF10291F) : const Color(0xFFE3F4EC);

  /// Destructive actions (delete, log out, clear). Warmer than the old red —
  /// a delete confirmation should read as serious, not as an alarm.
  static Color get danger =>
      dark ? const Color(0xFFF08A82) : const Color(0xFFC1453C);

  /// Soft background behind destructive actions.
  static Color get dangerTint =>
      dark ? const Color(0xFF33191A) : const Color(0xFFFBEAE8);

  // ── Text on a saturated fill ────────────────────────────────────────────
  //
  // A badge is text on a FILL, not on the page, and the two fills behave
  // differently: the metallic is mid-tone in BOTH themes, while the green
  // flips from dark to light with the theme. Guessing "white" for both is how
  // the Paid badge ended up at 3.0:1 in light mode and the Free badge at
  // 2.1:1 in dark. Named here, checked in palette_contrast_test.

  /// Text and icons on a [brass] fill. Always the dark ink — white on the
  /// metallic is 3.0:1 whichever theme you are in.
  static Color get onBrass => abyss;

  /// Text and icons on a [success] fill. Flips with the theme, because the
  /// green does: dark green in light mode wants white, light green in dark
  /// mode wants ink.
  static Color get onSuccess => dark ? abyss : Colors.white;

  /// Text and icons on a [danger] fill. Flips for the same reason [onSuccess]
  /// does: the red is deep in light mode and a salmon in dark, so white reads
  /// on it at 5.0:1 in one theme and 2.4:1 in the other. All three of the
  /// app's destructive fills -- the unread count, the swipe-to-delete
  /// affordance and the recording mic -- had spelled out `Colors.white`, and
  /// so were legible in light mode and washed out in dark.
  static Color get onDanger => dark ? abyss : Colors.white;

  // ── The filled call-to-action ───────────────────────────────────────────
  //
  // A filled button flips which end of the palette it sits on: the brand dark
  // carries white in light mode, and would disappear into the ground in dark
  // mode, where the accent carries the brand dark instead. That pair was
  // written out by hand at eight sites in two different ways -- seven Save
  // buttons using Colors.black and one CTA helper using the brand dark -- so
  // the two drifted. Naming it here is what stops them drifting again.

  /// Fill for a primary button.
  static Color get ctaFill => dark ? verdigris : abyss;

  /// Text and icons on [ctaFill].
  static Color get onCta => dark ? abyss : Colors.white;

  /// How far secondary text on [ctaFill] may be dimmed, per theme.
  ///
  /// The two themes have wildly different room to spend, and one number was
  /// being used for both. Light draws white on the near-black [abyss] fill and
  /// starts from 16.89:1, so dimming to 0.6 still reads at 6.75:1. Dark draws
  /// [abyss] on mid-tone [verdigris] and starts from 6.67:1, so the SAME 0.6
  /// lands at 3.08:1 -- which is how the sent bubble's timestamps, its voice
  /// duration, its "You deleted this" and its whole reply quote came to be
  /// unreadable in exactly one theme.
  ///
  /// 0.88 is the floor that clears 4.5:1 on both grounds this is drawn over:
  /// the fill itself (5.44:1) and the quote strip painted on top of it
  /// (4.88:1). Dark barely dims at all, because it cannot afford to.
  static double dimOnCta(double light) => dark ? 0.88 : light;

  // ── The inverse surface ─────────────────────────────────────────────────
  //
  // A floating notice has to contrast with the PAGE, so it cannot be another
  // dark panel in dark mode. GoYo.abyss was being used for snackbars and for
  // the slide-to-complete track, which works on a pale ground and is 1.14:1
  // on a dark one -- a toast nobody can see is a message nobody gets.

  /// A surface that deliberately opposes the page: dark on light, light on
  /// dark. For transient things that must be noticed — snackbars, a track.
  static Color get inverseSurface =>
      dark ? const Color(0xFFE9EDF0) : abyss;

  /// Text and icons on [inverseSurface].
  static Color get onInverseSurface => dark ? abyss : Colors.white;

  // ── Elevation ───────────────────────────────────────────────────────────
  //
  // Two steps, because there were two in practice and only one had a name:
  // every glass surface in the app invented its own heavier shadow inline.

  /// A card lifted just off the page.
  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: dark
              ? Colors.black.withValues(alpha: 0.35)
              : abyss.withValues(alpha: 0.06),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];

  /// A floating translucent surface — the nav bar, a hero card, a popover.
  /// Bigger surfaces read as thicker material, so this is deeper and softer
  /// than [softShadow] rather than simply darker.
  static List<BoxShadow> get glassShadow => [
        BoxShadow(
          color: dark
              ? Colors.black.withValues(alpha: 0.55)
              : abyss.withValues(alpha: 0.13),
          blurRadius: 28,
          offset: const Offset(0, 10),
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

/// The type scale, with the colour left off.
///
/// Every [GoYoType] step carries a colour, and applying one to a button label
/// overrides the button's own `foregroundColor` — which is how eight labels
/// ended up painted in `GoYo.ink` regardless of what they sat on. In light
/// mode that made them the exact colour of their own fill: 1.0:1, invisible.
///
/// A `TextStyle` with no colour means "inherit", and that is what a button
/// label wants: the button already states its foreground for the enabled AND
/// disabled states, and restating the enabled one at the label would quietly
/// break the disabled one.
extension GoYoTypeInherit on TextStyle {
  TextStyle get inheritsColour => TextStyle(
        fontSize: fontSize,
        height: height,
        letterSpacing: letterSpacing,
        fontWeight: fontWeight,
        fontFamily: fontFamily,
      );
}

/// The Material pickers — date, date range and time — in GoYo's palette.
///
/// Four call sites each built a fresh `ColorScheme.dark()` or `.light()` and
/// overrode three fields on it. Those constructors are the MATERIAL BASELINE,
/// not this app's scheme, so every field nobody named came back off-brand —
/// and two of them are drawn on:
///
/// * The date-range picker fills the days BETWEEN the two endpoints with
///   `secondaryContainer`, which the baseline sets to a cyan the palette has
///   never contained, and writes the dates on it in the baseline `onSurface`
///   — white. 1.8:1, in the control whose whole job is showing which days
///   the trip covers.
/// * The date-of-birth picker went further and rebuilt the entire
///   `ThemeData`, losing the app's font, and put white on the accent, which
///   is the LIGHT weight in dark mode: 2.5:1 on the selected day.
///
/// Deriving from the app's own theme means a field nobody names is already
/// right, rather than being whatever Material shipped as a default. Only the
/// deliberate differences are stated below.
ThemeData goYoPickerTheme(BuildContext context) {
  final theme = Theme.of(context);
  return theme.copyWith(
    colorScheme: theme.colorScheme.copyWith(
      // The accent is a constant in both themes, so what sits on it is a
      // constant too — the brand dark, at 6.7:1, in light mode and dark.
      primary: GoYo.verdigris,
      onPrimary: GoYo.abyss,
      surface: GoYo.card,
      onSurface: GoYo.ink,
      // The in-between days of a selected range. A wash of the accent rather
      // than a fill, because these days are context, not the choice itself.
      secondaryContainer: GoYo.verdigris.withValues(alpha: 0.22),
      onSecondaryContainer: GoYo.ink,
    ),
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
