import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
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

  /// The same accent at the weight that reads on a LIGHT ground — 5.0:1 on
  /// [ground], so it is legible as body text, which the lighter one is not.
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

  /// Card / sheet / elevated surface.
  static Color get card => dark ? const Color(0xFF141B22) : Colors.white;

  /// Hairline borders and dividers. Carries the ground's warmth in light mode,
  /// or it reads as a grey line drawn on a cream page.
  static Color get line => dark ? const Color(0xFF232C36) : const Color(0xFFE6E2DA);

  /// Primary text ("ink"): the brand dark in light mode, near-white in dark.
  static Color get ink => dark ? const Color(0xFFE9EDF0) : abyss;

  /// Secondary text.
  ///
  /// The light value moved from `#5C6B72` for the soft-depth grounds: on
  /// [ground] it measured 4.69:1 and on [surfaceInset] 4.3:1, so a placeholder
  /// inside a recessed field would have been the one unreadable word on the
  /// page. One step darker clears 5.0:1 on the recess and 5.5:1 on [ground].
  static Color get textMuted =>
      dark ? const Color(0xFF93A1AD) : const Color(0xFF52606A);

  /// Brass at a weight that can be read. The metallic itself is too light to
  /// carry text on a pale ground. Light moved from `#8A5F20` (4.3:1 on
  /// [surfaceInset]) to 4.7:1 there and 5.2:1 on [ground].
  static Color get brassInk =>
      dark ? const Color(0xFFD9A85C) : const Color(0xFF835A1D);

  /// Confirmation — a visit claimed, a spot verified, a route walkable.
  ///
  /// New token. Two files had independently reached for the same
  /// `Color(0xFF22C55E)`, which is how a palette acquires a fifth colour
  /// nobody chose.
  /// The light value is darker than it looks like it should be on purpose: at
  /// the obvious mid-green it only reached 3.1:1 on the page, and this is text on
  /// a profile at 12px, not a decorative dot. 5.2:1 puts it in line with the
  /// other light-mode tokens rather than making it the one nobody can read.
  /// Nudged again for the soft-depth recess, where `#15754B` fell to 4.4:1.
  static Color get success =>
      dark ? const Color(0xFF3FBF8A) : const Color(0xFF13704A);

  /// Soft background behind a confirmation.
  static Color get successTint =>
      dark ? const Color(0xFF10291F) : const Color(0xFFE3F4EC);

  /// Destructive actions (delete, log out, clear). Warmer than the old red —
  /// a delete confirmation should read as serious, not as an alarm.
  /// Light moved from `#C1453C`, which measured 4.26:1 on [ground] and 4.0:1
  /// on [surfaceInset] — an error message under a field has to be read.
  static Color get danger =>
      dark ? const Color(0xFFF08A82) : const Color(0xFFB23A31);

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

  // ── Soft depth ──────────────────────────────────────────────────────────
  //
  // "Soft depth, clear usability": surfaces are pressed out of, or into, the
  // ground they sit on, lit from the top left. [ground] replaced the old page
  // colour once every screen had moved onto it; [card] stays, because the
  // locked nav bar's glass is made of it.

  /// The page, and the material a soft surface is cut from. Raised surfaces
  /// use it too — the whole effect depends on a card being the same material
  /// as the page. Warm rather than a cool grey: a gallery wall, not a
  /// spreadsheet.
  ///
  /// Light is a step darker than the old `#F7F5F1` page so a white highlight
  /// can read on it at all. Dark lifts off the old near-black `#0A0F14`, since
  /// no shadow can be darker than black, but stays below [card]: the nav
  /// bar's glass is [card] at 26% and must still lighten the page behind it.
  static Color get ground =>
      dark ? const Color(0xFF11171D) : const Color(0xFFEFECE7);

  /// The floor of a recess: fields, tracks, a selected chip.
  static Color get surfaceInset =>
      dark ? const Color(0xFF0C1115) : const Color(0xFFE6E2DC);

  /// A surface floating over imagery — the map above all. It cannot be
  /// [ground]: OpenStreetMap's land colour is #F2EFE9, which [ground] meets at
  /// 1.03:1, so a ground-coloured search bar vanishes into the tiles.
  static Color get floatSurface =>
      dark ? const Color(0xFF1B232B) : Colors.white;

  /// The lit edge, top left.
  static Color get depthLight => dark
      ? Colors.white.withValues(alpha: 0.07)
      : Colors.white.withValues(alpha: 0.85);

  /// The shaded edge, bottom right. Warm in light mode — a neutral grey
  /// shadow on a cream page reads as dirt rather than depth.
  ///
  /// Tuned on the rendered gallery: at 0.45 a raised card in light mode was
  /// hard to tell from a flat one at arm's length.
  static Color get depthShade => dark
      ? Colors.black.withValues(alpha: 0.7)
      : const Color(0xFFA89F92).withValues(alpha: 0.55);

  /// How much lighter a raised surface is than what it rises from.
  ///
  /// Nothing in light mode, where the highlight and shade do the work. Dark
  /// mode cannot work that way: the ground is already near black, so a shadow
  /// has almost nothing to darken, and in the first rendered gallery a raised
  /// card and a flat one were the same dark rectangle. Dark themes show
  /// height with a lighter face — the surface nearer the light — and this is
  /// that face, composited over whatever the surface rises from.
  static Color get raisedLift => dark
      ? Colors.white.withValues(alpha: 0.045)
      : Colors.transparent;

  // ── Map chips ────────────────────────────────────────────────────────────
  //
  // The category row on Explore floats over live map tiles and follows its
  // own reference rather than the page recess. A resting pill is a
  // semi-opaque face with a soft shade thrown to its lower right and a
  // highlight glowing at its upper left. The selected pill has gone in: a
  // raised rim is left standing round its edge, with a fine border, and
  // inside it the face sits sunk in a greyer well, shaded along its top where
  // the rim overhangs it. Blur values are CSS blur radii (sigma = blur / 2),
  // and inner shadows read as CSS `inset`.

  /// A resting map chip's face: light and semi-opaque, so the map still
  /// shows through. Dark keeps more body, because its light label sits over
  /// a pale map. Both clear 4.5:1 for their label over every standard tile
  /// colour (see palette_contrast_test.dart).
  static Color get mapChipSurface => dark
      ? const Color(0xFF1B232B).withValues(alpha: 0.88)
      : Colors.white.withValues(alpha: 0.92);

  /// A pressed map chip's rim: the raised border left standing round the
  /// button once its face has gone in. Lighter than the well it holds.
  static Color get mapChipSurfacePressed => dark
      ? const Color(0xFF242D35).withValues(alpha: 0.95)
      : const Color(0xFFF5F5F6).withValues(alpha: 0.97);

  /// A pressed map chip's well: the face, sunk below its rim and a step
  /// greyer. The label sits here, and clears 4.5:1 over every standard tile.
  static Color get mapChipWell => dark
      ? const Color(0xFF10151A).withValues(alpha: 0.96)
      : const Color(0xFFE5E6E8).withValues(alpha: 0.97);

  /// How wide the rim stands round a pressed chip's well, in dp.
  static const double mapChipRimWidth = 3;

  /// The fine line round a pressed chip's rim, so the border holds its shape
  /// against a pale tile.
  static Color get mapChipRimEdge => dark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.07);

  /// A resting map chip's outer shadows: the shade it throws to the lower
  /// right, and the highlight at its upper left. Painted outside the pill
  /// only, so the translucent face never shows its own shadow through it.
  static List<BoxShadow> get mapChipShadow => [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
          offset: Offset(3, dark ? 4 : 5),
          blurRadius: dark ? 10 : 12,
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: dark ? 0.06 : 0.75),
          offset: Offset(dark ? -2 : -3, dark ? -2 : -3),
          blurRadius: dark ? 6 : 8,
        ),
      ];

  /// The same two once the chip is pressed in: a small soft shadow all round
  /// the rim, and the highlight reduced to a faint even halo.
  static List<BoxShadow> get mapChipShadowPressed => [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.35 : 0.1),
          offset: const Offset(0, 2),
          blurRadius: 6,
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: dark ? 0.04 : 0.5),
          offset: Offset.zero,
          blurRadius: 4,
        ),
      ];

  /// A pressed chip's well shading, read as CSS `inset`: the rim above casts
  /// a deep soft shade along the top of the well and down its ends
  /// (`inset 0 4px 10px`), and the bottom of the well catches a little light
  /// (`inset 0 -2px 5px`).
  static List<BoxShadow> get mapChipInnerShadows => [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.65 : 0.22),
          offset: const Offset(0, 4),
          blurRadius: 10,
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: dark ? 0.07 : 0.8),
          offset: const Offset(0, -2),
          blurRadius: 5,
        ),
      ];

  /// The edge of a control whose boundary IS the affordance: a field, a
  /// track, a segmented control. Neumorphic shadows alone sit far below the
  /// 3:1 WCAG asks of a boundary, and Android never reports
  /// `MediaQuery.highContrast`, so a "high contrast only" edge would never be
  /// drawn on the handset that needs it. 3.1:1 on [surfaceInset] in light,
  /// 3.3:1 or better on every soft surface in dark.
  static Color get lineStrong =>
      dark ? const Color(0xFF657380) : const Color(0xFF857E76);

  /// Offset and blur of a fully raised surface. Their sum is the shadow's
  /// reach, and it is held to [GoYoSpace.lg]: the pilot rows put a chip's
  /// shadow 16px from a scroll view's clip edge, and anything that reaches
  /// further is cut off flat.
  static const double depthOffset = 4;
  static const double depthBlur = 12;

  /// A raised surface at depth [t], 0 (flat) to 1 (fully raised). Depth
  /// animates by scaling alpha and offset only; the blur stays constant so a
  /// press sinks the surface rather than sharpening its shadow.
  static List<BoxShadow> raised([double t = 1]) {
    final k = t.clamp(0.0, 1.0);
    if (k == 0) return const [];
    final light = depthLight, shade = depthShade;
    return [
      BoxShadow(
        color: light.withValues(alpha: light.a * k),
        blurRadius: depthBlur,
        offset: Offset(-depthOffset * k, -depthOffset * k),
      ),
      BoxShadow(
        color: shade.withValues(alpha: shade.a * k),
        blurRadius: depthBlur,
        offset: Offset(depthOffset * k, depthOffset * k),
      ),
    ];
  }

  /// One soft drop for a surface over imagery. A highlight edge is invisible
  /// against map tiles, so floating surfaces get only the shadow. Same reach
  /// as [raised].
  static List<BoxShadow> get floatShadow => [
        BoxShadow(
          color: dark
              ? Colors.black.withValues(alpha: 0.5)
              : abyss.withValues(alpha: 0.14),
          blurRadius: depthBlur,
          offset: const Offset(0, depthOffset),
        ),
      ];
}

/// Where a surface sits relative to the ground it is cut from.
///
/// Neumorphism is one of these, not all of them. Primary actions are filled
/// rather than extruded, text regions and chat stay flat, and anything over
/// imagery floats — depth is spent where it builds hierarchy.
enum GoYoDepth {
  /// Recessed: fields, tracks, a selected chip.
  inset,

  /// On the ground: rows inside a card, disabled controls.
  flat,

  /// Pressed out of the ground: cards, secondary buttons, unselected chips.
  raised,

  /// Over imagery or above the page: map controls, sheets, a dragged row.
  floating,
}

/// The spacing scale.
///
/// The app had no spacing tokens, and a page built from 7, 9, 10, 11 and 14
/// has no rhythm even when each gap was chosen with care. Whole numbers on
/// purpose: `design_tokens_test` checks for duplicate steps with an integer
/// pattern, and `4.0` would slip past it.
abstract final class GoYoSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;

  /// Between sections of a page.
  static const double section = 32;
}

/// Icon sizes. The three pilot files alone used twelve between 12 and 24.
abstract final class GoYoIconSize {
  /// Inside a chip, a badge or a caption row.
  static const double small = 16;

  /// The default: buttons, list rows, map controls.
  static const double regular = 20;

  /// Headers.
  static const double large = 24;

  /// The one icon in an empty state, where it stands in for the content.
  static const double display = 32;
}

/// Widths for screens wider than a phone.
///
/// The app was drawn for a phone and had no idea of anything bigger: on a
/// 1067 dp tablet the spot cards became 1030 dp banners, the nav bar's four
/// slots spread across the whole screen and Home's text ran edge to edge.
/// Every cap here is wider than any phone, so a phone never meets one.
abstract final class GoYoLayout {
  /// Material's line between a phone and a tablet, measured on the display's
  /// shortest side. Below it a landscape window is too short for the app.
  static const double tabletShortestSide = 600;

  /// Home's column: Material's expanded breakpoint, and a comfortable width to
  /// read across. Wider screens centre it.
  static const double contentMaxWidth = 840;

  /// Explore's search field: long enough for any query, not a 1000 dp reach
  /// from the search icon to the filter button.
  static const double searchMaxWidth = 560;

  /// The nav bar: a little wider than the largest phone, so four slots stay a
  /// thumb's reach apart.
  static const double navBarMaxWidth = 480;

  /// A form, the sign-in panel or a floating summary, gutters included: the
  /// width Material already gives the app's bottom sheets on a tablet, so the
  /// trip wizard lines up with the Quick build sheet.
  static const double formMaxWidth = 640;

  /// A spot card is never narrower than it is on a 360 dp phone, so the grid
  /// only adds a column when the photos keep their proportions.
  static const double spotCardMinWidth = 320;
  static const int maxSpotColumns = 4;

  /// How wide Home's column is on a screen [screenWidth] wide.
  static double contentWidth(double screenWidth) =>
      screenWidth < contentMaxWidth ? screenWidth : contentMaxWidth;

  /// The side padding that holds content to a centred column [maxWidth] wide
  /// (gutters included): [edge] on a phone, plus half of whatever a wider
  /// screen has beyond the column. Padding rather than a boxed column, so a
  /// horizontal shelf can still scroll out to the screen's edges.
  static double sideGutter(double screenWidth,
          {double maxWidth = contentMaxWidth, double edge = GoYoSpace.xl}) =>
      edge +
      (screenWidth - (screenWidth < maxWidth ? screenWidth : maxWidth)) / 2;

  /// [sideGutter] for the screen [context] is on.
  static double sideGutterOf(BuildContext context,
          {double maxWidth = contentMaxWidth, double edge = GoYoSpace.xl}) =>
      sideGutter(MediaQuery.sizeOf(context).width,
          maxWidth: maxWidth, edge: edge);

  /// The share of a screen [screenWidth] wide that Home's column takes: all
  /// of it on a phone.
  static double columnShare(double screenWidth) =>
      screenWidth > contentMaxWidth ? contentMaxWidth / screenWidth : 1.0;

  /// How many spot cards sit side by side in [available] dp, with
  /// [GoYoSpace.lg] between them.
  static int spotColumns(double available) =>
      ((available + GoYoSpace.lg) / (spotCardMinWidth + GoYoSpace.lg))
          .floor()
          .clamp(1, maxSpotColumns);

  /// Whether a display whose shortest side is [shortestSide] dp should hold
  /// the app in portrait. An unknown display (zero, or NaN) keeps the lock.
  static bool portraitOnly(double shortestSide) =>
      !(shortestSide >= tabletShortestSide);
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

/// The app's one `ThemeData`, rebuilt by `main.dart` on every light/dark flip.
///
/// Until the soft-depth redesign there was no component theme at all, so every
/// stock control drew Material's defaults unless its call site restyled it by
/// hand. This fills that gap — and is deliberately NARROW, because a component
/// theme reaches every call site at once, including the ones nobody meant to
/// touch:
///
/// * No border and no fill in [InputDecorationTheme]. A theme's
///   `enabledBorder`/`focusedBorder` beat a call site's plain `border:`, and a
///   theme fill lands wherever a site left `filled` null — about 45 existing
///   fields, several of them borderless text inside a decorated pill, would
///   have grown a grey box and a focus outline. Soft fields get their look
///   from `SoftField`, which states every variant itself.
/// * No minimum size on buttons. The compact CTAs inside cards and the saved
///   grid were laid out around Material's 40px, and 48 would overflow them.
/// * No `width` or `behavior` on snackbars: a theme width silently discards
///   the three call sites' own `margin`, and floating would move eighty
///   snackbars that were laid out full-width.
/// * Never `iconTheme`, `typography` or `fontFamily`. The frozen nav bar's
///   icons and its Inter label inherit exactly those.
///
/// Every text style is merged INTO the Inter text theme rather than assigned:
/// buttons, chips, dialogs and tooltips replace the inherited style with the
/// theme's outright, and a bare [GoYoType] style carries no font family, so
/// assigning one would quietly draw that control in Roboto.
ThemeData buildGoYoTheme({
  required bool dark,
  required SystemUiOverlayStyle systemBars,
}) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  final seeded = ColorScheme.fromSeed(
    seedColor: GoYo.verdigris,
    brightness: brightness,
  );
  // The whole surface family, not just `surface`: M3 paints dialogs, sheets,
  // menus and pickers with the `surfaceContainer*` steps, and a seeded scheme
  // tints each of those teal — a cool panel next to a warm page. They float
  // above the page, so they take the floating surface.
  final float = GoYo.floatSurface;
  final scheme = seeded.copyWith(
    primary: GoYo.accent,
    onPrimary: GoYo.onCta,
    error: GoYo.danger,
    onError: GoYo.onDanger,
    surface: float,
    onSurface: GoYo.ink,
    onSurfaceVariant: GoYo.textMuted,
    surfaceContainerLowest: float,
    surfaceContainerLow: float,
    surfaceContainer: float,
    surfaceContainerHigh: float,
    surfaceContainerHighest: float,
    surfaceTint: Colors.transparent,
    outline: GoYo.lineStrong,
    outlineVariant: GoYo.line,
    inverseSurface: GoYo.inverseSurface,
    onInverseSurface: GoYo.onInverseSurface,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
  );
  final text = GoogleFonts.interTextTheme(base.textTheme);
  TextStyle label(TextStyle step) => text.labelLarge!.merge(step.inheritsColour);

  final control = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(GoYoRadius.control),
  );

  // Filled and elevated buttons are both used as the primary action (personal
  // info uses Elevated, everything else Filled), so they share one recipe.
  // Disabled keeps the app's existing "line" fill, so a disabled CTA looks as
  // it did before.
  final primaryStyle = ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith((s) =>
        s.contains(WidgetState.disabled) ? GoYo.line : GoYo.ctaFill),
    foregroundColor: WidgetStateProperty.resolveWith((s) =>
        s.contains(WidgetState.disabled) ? GoYo.textMuted : GoYo.onCta),
    overlayColor: WidgetStateProperty.resolveWith((s) =>
        s.contains(WidgetState.pressed)
            ? GoYo.onCta.withValues(alpha: 0.10)
            : null),
    elevation: const WidgetStatePropertyAll(0),
    shape: WidgetStatePropertyAll(control),
    textStyle: WidgetStatePropertyAll(label(GoYoType.strong)),
  );

  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: GoYo.ground,
    // An AppBar overrides the system bar style with one it guesses from its
    // own background, and the pickers are the only screens in the app that
    // still use one. State it here so their guess cannot differ from the
    // theme the rest of the app is drawn in.
    appBarTheme: AppBarTheme(systemOverlayStyle: systemBars),
    filledButtonTheme: FilledButtonThemeData(style: primaryStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: primaryStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.disabled)
                ? GoYo.textMuted.withValues(alpha: 0.6)
                : GoYo.ink),
        side: WidgetStateProperty.resolveWith((s) => BorderSide(
              color: s.contains(WidgetState.disabled)
                  ? GoYo.line
                  : GoYo.lineStrong,
            )),
        shape: WidgetStatePropertyAll(control),
        textStyle: WidgetStatePropertyAll(label(GoYoType.strong)),
      ),
    ),
    // No fill: a text button is the quiet action beside a filled one.
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.disabled)
                ? GoYo.textMuted.withValues(alpha: 0.6)
                : GoYo.accent),
        shape: WidgetStatePropertyAll(control),
        textStyle: WidgetStatePropertyAll(label(GoYoType.strongSmall)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      // Colour only: a hint at a different size from the text that replaces
      // it makes the field jump as the first letter is typed.
      hintStyle: text.bodyLarge!.copyWith(color: GoYo.textMuted),
      labelStyle: text.bodyLarge!.copyWith(color: GoYo.textMuted),
      floatingLabelStyle: text.bodyLarge!.copyWith(color: GoYo.accent),
      errorStyle: text.bodySmall!.copyWith(color: GoYo.danger),
      prefixIconColor: GoYo.textMuted,
      suffixIconColor: GoYo.textMuted,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: GoYo.accent,
      selectionColor: GoYo.accent.withValues(alpha: 0.28),
      selectionHandleColor: GoYo.accent,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: GoYo.inverseSurface,
      contentTextStyle:
          text.bodyMedium!.copyWith(color: GoYo.onInverseSurface),
      // The accent on the inverse surface: the deep weight on the pale dark-
      // mode notice, the bright weight on the near-black light-mode one.
      actionTextColor: dark ? GoYo.verdigrisDeep : GoYo.verdigris,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: float,
      modalBackgroundColor: float,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: GoYo.lineStrong,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: float,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GoYoRadius.card),
      ),
      titleTextStyle: text.titleLarge!.merge(GoYoType.heading),
      contentTextStyle: text.bodyMedium!.merge(GoYoType.body),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected) ? GoYo.onCta : GoYo.lineStrong),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected) ? GoYo.accent : GoYo.surfaceInset),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? Colors.transparent
              : GoYo.lineStrong),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected) ? GoYo.accent : Colors.transparent),
      checkColor: WidgetStatePropertyAll(GoYo.onCta),
      side: BorderSide(color: GoYo.lineStrong, width: 1.5),
      // Proportional to an 18px box; the chip radius would make it a circle.
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: GoYo.accent,
      inactiveTrackColor: GoYo.surfaceInset,
      thumbColor: GoYo.accent,
      overlayColor: GoYo.accent.withValues(alpha: 0.12),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: GoYo.accent,
      linearTrackColor: GoYo.surfaceInset,
      circularTrackColor: Colors.transparent,
    ),
    chipTheme: ChipThemeData(
      side: BorderSide(color: GoYo.line),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GoYoRadius.chip),
      ),
      labelStyle: label(GoYoType.strongSmall).copyWith(color: GoYo.ink),
      checkmarkColor: GoYo.accent,
      selectedColor:
          Color.alphaBlend(GoYo.accent.withValues(alpha: 0.16), float),
    ),
    dividerTheme: DividerThemeData(color: GoYo.line),
    popupMenuTheme: PopupMenuThemeData(
      color: float,
      surfaceTintColor: Colors.transparent,
      shape: control,
      textStyle: text.bodyLarge!.merge(GoYoType.body),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: GoYo.inverseSurface,
        borderRadius: BorderRadius.circular(GoYoRadius.chip),
      ),
      textStyle: text.bodySmall!.copyWith(color: GoYo.onInverseSurface),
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
  ///
  /// Reads only the one field: `MediaQuery.of` made every caller depend on
  /// the whole MediaQuery, so each pressable rebuilt on every frame of the
  /// keyboard sliding up over a list.
  static bool calm(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);
}
