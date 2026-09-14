# GoYo "Soft Depth" redesign — foundation + Home/Explore pilot

## Context

GoYo's tokens (radius, type, motion, palette) are consistent, but its **surfaces and controls are not**:
zero shared button/card/chip/field widgets, ~11 hand-rolled chip variants, ~6 text-field styles, 13
home-made back buttons, 118 bare `GestureDetector`s with no press feedback, two competing CTA recipes,
~22 one-off `BoxShadow`s, and a `ThemeData` (`main.dart:162-175`) with no component themes. The user wants
a premium, calm, tactile neumorphic system — **"soft depth, clear usability"** — used selectively for
hierarchy, with explicit interaction states and independently tuned light/dark themes. The bottom nav
bar must stay exactly as it is.

Decided with the user:
- **Rollout:** foundation (tokens + shared components + theme) and a **Home + Explore pilot**, sideloaded
  to the OnePlus for review, *then* the remaining screens.
- **Palette:** keep brand (abyss ink, verdigris accent, brass = achievement); retune grounds, surfaces,
  highlights, shadows, and only the text tokens that must move to keep 4.5:1.
- **Category icons:** extract each illustration from `category icons/*.PNG` into a small transparent
  asset; chips drawn in Flutter with real text.
- **Map overlays:** a soft *floating* surface (one drop shadow), not dual-shadow neumorphism.

Process: `dev-workflow` skill. On approval this becomes `.claude/workflow/soft-depth-redesign/design.md` +
`plan.md`; work in `.worktrees/soft-depth-redesign` on `feat/soft-depth-redesign`; each UI task names
`anthropic-skills:apple-design`. An independent Plan-agent review has already been folded in.

---

## 1. The design system

### 1.1 Four depth tiers — neumorphism is one tool, not the whole look

| Tier | Looks like | Used for |
|---|---|---|
| **Inset** | recessed; inner shade top-left, inner light bottom-right, `surfaceInset` fill | text fields, slider/progress/XP tracks, segmented track, selected chip/tile |
| **Inset-lite** | flat `surfaceInset` fill + 1px inner gradient edge (no blur) | anything <48px or repeated in a list: status pills, icon tiles, travel badges, skeletons |
| **Flat** | ground, no shadow | rows inside a card, chat bubbles, disabled controls |
| **Raised** | ground fill, light top-left + shade bottom-right | content cards, secondary buttons, icon buttons, unselected chips/tiles |
| **Floating** | `floatSurface` fill + one soft drop shadow + hairline | over the map/imagery, sheets, dialogs, popovers, a dragged itinerary row |

Rules:
- **Primary actions are filled** (`ctaFill`/`onCta`, 14:1 light / 6.7:1 dark) with a Raised shadow; a
  same-colour bump is never the only cue for the main action.
- **Depth is never the only state signal** (WCAG 1.4.11): selected/focus/error add a ring, colour or icon,
  plus semantics. Fields, tracks and segmented controls always carry a `lineStrong` edge ≥3:1 — Android
  never reports `MediaQuery.highContrast`, so that cannot be the fallback.
- One light source (top-left) in both themes; max one Raised-in-Raised nesting; list rows are Flat inside
  one Raised group.
- Iconography: keep the `_rounded` family (462 of 480 uses already); sizes collapse to `GoYoIconSize`
  16 / 20 / 24; icon colour follows the state table.

### 1.2 Tokens — additive, so unmigrated screens and the nav bar do not move

`GoYo.bg` and `GoYo.card` are **not changed** until Phase C finishes. Migrated surfaces opt in to the new
`ground`. (Changing `bg` now would put the frozen dark `card #141B22` *below* a lifted ground on 141
legacy sites, and flip the nav glass from lightening the page to darkening it.)

| New / changed token (`lib/app_theme.dart`) | Light | Dark | Why |
|---|---|---|---|
| `ground` *(new)* | `#EFECE7` | `#11171D` | white highlight reads on light; dark stays **≤ `card`** so nav glass still lightens it |
| `surfaceInset` *(new)* | `#E6E2DC` | `#0C1115` | |
| `floatSurface` *(new)* | `#FFFFFF` | `#1B232B` | ground is 1.03:1 against OSM land `#F2EFE9` — invisible on the map |
| `depthLight` / `depthShade` *(new)* | white α.85 / `#A89F92` α.45 | white α.055 / black α.6 | |
| `lineStrong` *(new)* | ≥3:1 on `surfaceInset` and `ground` | same | field/track edge |
| `raised([t])`, `floatShadow` *(new)* | reach (\|offset\|+blur) capped ≤ `GoYoSpace.lg` | | so parents don't clip |
| `textMuted` | `#5C6B72`→`#52606A` | — | 4.69→5.5 on ground, 5.0 on inset |
| `danger` | `#C1453C`→`#B23A31` | — | old value 4.26 on ground |
| `success` / `brassInk` | `#13704A` / `#835A1D` | — | ≥4.7 on inset |
| `bg`, `card`, `softShadow`, `glassShadow`, `accent`, `ink`, `verdigris`, `inverseSurface` | frozen | frozen | nav bar + legacy sites |

All starting values are contrast-checked; final values are tuned on the handset in the gallery (A10).
New classes: `GoYoSpace` (4/8/12/16/20/24/32, whole numbers so the duplicate test really runs),
`GoYoIconSize` (16/20/24), `GoYoDepth` enum. `GoYoMotion.calm` → `MediaQuery.disableAnimationsOf` (stops
every pressable rebuilding on each keyboard frame).

### 1.3 States (every component)

| State | Treatment |
|---|---|
| Pressed | `onTapDown` → depth to `t 0.25` + scale 0.97 (no scale under `calm`); held ≥ `GoYoMotion.press` so a fast tap is visible; `onTapCancel` releases when a scroll wins; filled CTA darkens 8% |
| Selected | sinks to Inset + 1.5px accent ring + accent label/icon + `Semantics(selected)`; floating: shadow drops, ring shows |
| Focused | 2px accent ring via `FocusableActionDetector`; fields: ring painted by the inset border |
| Disabled | Flat, `textMuted` α.6, no press, `Semantics(enabled: false)` |
| Loading | size kept, label → 18px spinner, not tappable; content → static Inset-lite skeletons (no loops: `pumpAndSettle`) |
| Success / Error | fields: success tick / danger ring + icon + message *below* with native semantics; sections: `SoftNotice` |
| Combined | selected+pressed = inset deepens; selected+disabled = ring at α.4; floating+selected+pressed = scale only |

### 1.4 Components — new `lib/widgets/soft.dart`

No new dependency (core `BoxShadow` has no inset).
- `SoftSurface` — tweens only `t` (−1 inset … 0 flat … +1 raised) and scale; colours read at build/paint
  so a theme flip restyles; calls `Theme.of(context)` so even `const` instances rebuild. Never inside a
  `ClipRRect` — it clips its own child. Inset painter: path cached per size, outer rect inflated
  ≥3σ+|offset|, `Shadow.convertRadiusToSigma` so raised/inset meet at t=0, blur constant (only alpha and
  offset scale), `shouldRepaint` compares colours too.
- `SoftPressable` — `GestureDetector` tap callbacks + explicit `AnimationController`, `Semantics(button,
  enabled, selected, onTap)`, `FocusableActionDetector`, haptic on commit.
- `SoftButton.primary/.secondary/.tertiary/.destructive(compact:)` — 52px, compact 44px.
- `SoftIconButton(floating:, active:, busy:)`, `SoftIconButton.back` (replaces the 13 home-made backs later).
- `SoftChip(label, illustration, selected, floating)`; `SoftSegmented<T>` (critically damped thumb).
- `SoftInsetBorder extends InputBorder` — paints inset blur + `lineStrong` edge + focus/error ring, with
  `lerpFrom/lerpTo`; `SoftField` passes it as every border variant with `fillColor: surfaceInset`,
  `filled: true`, label above. Keeps `TextField` type and native error semantics.
- `SoftProgressBar`, `SoftSheet`, `SoftNotice.info/.success/.error`, `SoftSkeleton`, `SoftSectionHeader`.
- `CategoryIllustration(name, iconName)` — slug (lower, spaces→`_`, `&`→`and`) → alias map → asset; else
  fall back to a Material icon map (Home's `home_page.dart:1138` map moves here); else empty. Finally reads
  `CategoryModel.iconName` (`models/place_model.dart:4`, written but never read today).

### 1.5 `buildGoYoTheme({dark, systemBars})` in `app_theme.dart`

`main.dart:162-182` calls it; the Inter `textTheme` is built inside it exactly as today (app_theme is
exempt from the GoogleFonts rule). Deliberately limited so it cannot restyle existing sites unasked:
- `colorScheme`: whole surface family from tokens (`surface`, `onSurface`, `surfaceContainerLowest…Highest`,
  transparent `surfaceTint`, `outline`/`outlineVariant`).
- Buttons: `minimumSize: Size(0, 48)` (never `fromHeight`), radius control, disabled + pressed overlay,
  label = `textTheme.labelLarge!.merge(GoYoType.strong.inheritsColour)` (a bare `GoYoType` style would
  drop Inter); `textButtonTheme` sets no fill.
- `inputDecorationTheme`: hint/label/error styles and icon colours **only** — no fill, no border variants
  (a theme border beats a call site's `border:` and would hit ~45 fields).
- `snackBarTheme` colours/shape only (no `width`, no `insetPadding`); `bottomSheetTheme` background +
  handle colour only; `dialogTheme`, `switchTheme`, `sliderTheme`, `checkboxTheme`,
  `progressIndicatorTheme`, `chipTheme`, `dividerTheme`, `popupMenuTheme`, `tooltipTheme`.
- **Never** `iconTheme`, `typography` or `fontFamily` — the nav's icons and its Inter label inherit them.

---

## 2. Bottom nav bar — locked by tests, not by eyeballing

- `test/nav_bar_lock_test.dart`: SHA-256 of `main.dart` from `class _LiquidGlassNavBar` to
  `class _OfflineBanner` (L545-893) must equal the recorded hash; and the values of every token it reads
  (`card, glassShadow, accent, ink, verdigris`, `GoYoMotion.quick`, `GoYoRadius.pill/sheet`) are pinned in
  both themes.
- Interim: Home/Explore paint `ground` while other tabs still paint `bg`, so the glass shows a slightly
  different page behind it per tab until Phase C sets `bg := ground` (light `#F7F5F1`→`#EFECE7`; dark
  `#0A0F14`→`#11171D`, which stays below `card`). Before/after nav screenshots in both themes at the A-phase
  device smoke test and at the pilot gate.

---

## 3. Phase A — foundation (order keeps the tree compiling and the theme tested early)

Baseline: `flutter analyze --no-fatal-infos` + `flutter test` in the worktree, recorded verbatim; nav bar
screenshots, both themes, from the handset.

- **A0 (start first, runs alongside) Category illustrations.** Scratchpad Pillow script, never committed:
  locate chip interior → isolate the left-hand illustration by colour distance from the chip surface →
  soft alpha matte + edge decontamination (no white halo on dark) → trim → height 24dp at 1×/2×/3× →
  `flutter_app/assets/categories/[2.0x/|3.0x/]<slug>.png`. Slugs follow the live API
  (`/api/app/categories`: beach, waterfall, castle, mountain_peak, church, museum, historical_landmark,
  park, tourist_attraction, bed_and_food, photo_spot, movie_spots, river, lake) + `all`, `activities`,
  `benches`; source typos (`Watefall`, `Histortical`) mapped by hand. Preview composites on both grounds and
  inspect. Add `assets/categories/` to `pubspec.yaml`. Source folder untouched. **If the matte is not clean,
  stop and ask the user for transparent sources.**
- **A1 Tokens** per 1.2 with why-comments. `palette_contrast_test.dart`: add `ground`, `surfaceInset`,
  `floatSurface` to the grounds at L21 and L111; new checks — `lineStrong` and the accent ring ≥3:1 on
  ground and inset, `depthShade` darker / `depthLight` lighter than ground, dark `ground` ≤ `card`
  luminance. Add `nav_bar_lock_test.dart`.
- **A2 `buildGoYoTheme()`** + swap in `main.dart` (surgical). New `test/app_theme_test.dart` under the real
  theme, both modes: FilledButton in an unconstrained Row; focused borderless `TextField` in a Container
  gains no fill/border; SnackBar with `margin`; AlertDialog with two TextButtons at 320px; `showDatePicker`;
  themed button label resolves to Inter. Move the picker contrast test onto `buildGoYoTheme`, measured on
  `surfaceContainerHigh`. Run full suite. **Device smoke** (release sideload): settings, Connect, dialogs,
  snackbars above the nav bar, pickers, nav before/after.
- **A3 `SoftSurface` + inset painter + `raised()` reach cap.** Tests: each tier in both themes; flat paints
  no shadow; reach ≤ `GoYoSpace.lg`; `const SoftSurface` restyles across a theme toggle. Profile a 30-row
  gallery list with `flutter run --profile` on the handset.
- **A4 `SoftPressable`, `SoftButton`, `SoftIconButton(.back)`.** Tests: pressed on tap-down before release;
  a drag inside a `ListView` leaves nothing pressed; `loading` blocks taps and keeps width; disabled exposes
  no tap action; focus ring reachable.
- **A5 `SoftInsetBorder` + `SoftField`.** Tests: still a `TextField`; error text below with semantics;
  focus+error shows danger ring; lerp animates without exceptions.
- **A6 `SoftChip`, `SoftSegmented`, `SoftProgressBar`, `SoftSheet`, `SoftNotice`, `SoftSkeleton`,
  `SoftSectionHeader`.** Tests: chip `Semantics.selected` + ring; combined states render.
- **A7 `CategoryIllustration`.** Tests: known slug/alias resolve; unknown → Material fallback → empty; a
  source test that every slug in the const set has 1×/2×/3× files.
- **A8 Guard rails** in `design_tokens_test.dart`: widen the abyss-fill `$surface` alternation (L202) to
  `ground|surfaceInset|floatSurface`; `valuesIn('GoYoSpace')` / `('GoYoIconSize')`; new `softPages` set that
  fails on raw `BoxShadow(`, `GoYo.softShadow`, `GoYo.glassShadow`, or an icon `size:` outside
  `GoYoIconSize`, unless the line has `// ignore: soft-depth`; add `widgets/soft.dart` to `softPages` and
  `migratedPages`.
- **A9 (merged into A3-A6)** every component test pumps under `buildGoYoTheme`.
- **A10 Design gallery** `lib/dev/soft_gallery_page.dart` (non-`const` route builder, per
  `route_rebuild_test`): every component × state, plus review mock-ups of the pieces the pilot does not reach
  — itinerary timeline group, travel badge, day `SoftSegmented`, dragged row, XP bar + brass level medallion
  + "+XP" badge, and map overlays on an OSM-coloured backdrop. Reachable only in builds with
  `--dart-define=GOYO_GALLERY=true` (const-gated row in `profile_page.dart`'s menu). Tune 1.2 values here.

## 4. Phase B — pilot (each task adds its file to `softPages` when that file is done)

- **B1 Home ground, header, search** (`home_page.dart`) — page containers `:365/:374/:418` → `GoYo.ground`;
  bell `:531` → `SoftIconButton` (danger badge kept); search tap-target `:955` → Inset pill with edge;
  `_sectionHeader :983` → `SoftSectionHeader`.
- **B2 Home cards** — `_UpcomingTripCard :1374`, `_PlanTripCard :1493` → Raised group + `SoftPressable`, icon
  tiles and status pills Inset-lite, CTAs → `SoftButton.primary(compact)`; `_DestinationCard :1636` → Raised
  image card (image clipped inside), fake "View spot" `Container` → `SoftButton.secondary(compact)`;
  `_HeroBanner :1036` + `_HighlightsCarousel :1189` slides → Raised image cards with
  `CarouselOptions(clipBehavior: Clip.none)`; empty state `:1212` → `SoftNotice`.
- **B3 Home category chips** `:1129-1187` → `SoftChip` + `CategoryIllustration(name:)`; row height = chip +
  2× shadow reach, scaled by `MediaQuery.textScalerOf`.
- **B4 Home states** — spinner `:363` → skeleton layout; error `:372` → `SoftNotice.error` + primary "Try
  again"; notifications sheet `:720` → `SoftSheet`, rows `:876` Flat. → add `home_page.dart` to `softPages`.
- **B5 Explore map overlays** (`explore_page.dart`, Floating) — search `:2018` (filter trigger `:2071`
  ring when active, clear `:2113`); chips `:2129` → `SoftChip(floating, illustration: iconName)`;
  `_mapButton :2180` → `SoftIconButton(floating, busy)`; map-button column (`top: 160`, `:1603-1605`) placed
  from the overlay's measured height so taller chips cannot collide. Pins `:2457`, puck `:2406`, halo keep
  their art (`// ignore: soft-depth`); status-bar style `:1451-1456` unchanged.
- **B6 Explore sheets** — places sheet `:1659` → `SoftSheet` on `ground` (list gutters `:1681` leave room for
  shadow reach); `_buildPlaceCard :2227` → Raised image card, bookmark `:2336` → `SoftIconButton`; rating/cost
  sheet `:1837` rows `:1913` / tiles `:1968` → `SoftChip`/`SoftSegmented`, `Colors.amber` → `GoYo.brass`;
  add-place sheet `:765` — replace the inline-coloured `ChoiceChip`s (`:863/:883`) with `SoftChip` and drop the
  `Switch`'s inline colours (`:905`) so the theme applies. → add `explore_page.dart` to `softPages`.
- **B7 Spot sheet** (`widgets/place_sheet.dart`, shared with route map, itinerary, saved grid) — sheet
  `:308-325` → `SoftSheet`; bookmark `:551` → `SoftIconButton`; category chips `:585` → Inset-lite pills with
  illustration; navigate circle `:726` → filled round `SoftIconButton`; completed panel `:763` →
  `SoftNotice.success`, its `OutlinedButton`s → `SoftButton.secondary`; off-palette purple XP badge
  `:486-534` → brass medallion. `SlideToComplete :682` waits for Phase C1. → add to `softPages`.

**Gate — device review.** Handset currently runs the upload-key release sideload installed 2026-09-14, so
`adb install -r` works; confirm with `dumpsys package com.goyonders.goyo` first, and ask before any
uninstall. Build `flutter build apk --release --dart-define=GOYO_GALLERY=true`; set the in-app theme to
System so `adb shell cmd uimode night yes|no` flips it; `screencap` Home, Explore (pale and busy tiles),
spot sheet, filter sheet, gallery, nav bar — both themes; send via `SendUserFile`. Phase C starts only after
sign-off; at the very end, ask whether to restore the Play build.

## 5. Phase C — remaining screens (each group returns through the plan gate)

1. **Itinerary** — `saved_page.dart` (day timeline Raised group with Flat rows; travel/free/break/meal badges
   Inset-lite; `ReorderableListView :2239` gets a `proxyDecorator` → Floating dragged row; day tabs `:2532`
   → `SoftSegmented`; stay-card navy `#1D2E5C :3087` → palette), `itinerary_wizard.dart` (`_choiceCard :907`
   selected = Inset + ring; progress `:584` → `SoftProgressBar`; marker `#2563EB` → palette),
   `widgets/slide_to_complete.dart` (Inset track + Raised thumb — update `slide_to_complete_test.dart`
   L94-145 deliberately, keeping the ≥3:1 track), `widgets/trip_notes_popover.dart`,
   `itinerary_map_page.dart` overlays (Floating).
2. **Profile & XP** — `profile_page.dart` (XP bar `:390-436` → `SoftProgressBar`, brass level medallion,
   `_menuCard :663` Raised group, avatar `#25355F` → palette), `widgets/celebration_overlay.dart`
   (`#123240/#27C0A8/#FFB020` → palette), `refer_friend_page.dart`, settings pages (account, notifications,
   travel prefs, `personal_info_page.dart`'s 12 stock outline fields → `SoftField`, login security, blocked,
   help, legal).
3. **Connect** — `connect_page.dart` (`_segTab :491` → `SoftSegmented`, `_pill :3803` → `SoftChip`, composer
   `:5664` Inset, glass actions `#8FB8FF/#FF4E5B/#7EC8F8` → palette, bubbles stay Flat), `connect_search_page.dart`,
   `widgets/biometric_auth_sheet.dart` (`Colors.green` → `GoYo.success`), `nearby_*`.
4. **Auth & shared** — `login_page.dart`, `signup_flow_page.dart` (keep the real `FilledButton :915` for
   `auth_flow_test`), `widgets/action_popover.dart` (Floating; keep `Material` ancestor + positions for
   `action_popover_test`).
5. **Close-out** — `bg := ground`, remove the alias, all pages in `softPages`/`migratedPages`. `card` stays
   (nav bar).

## 6. Verification

- Per task: named tests; per phase: full `flutter analyze --no-fatal-infos` + `flutter test` vs baseline;
  `git diff --stat` shows no reformatting; `nav_bar_lock_test` green throughout.
- Handset, both themes: pilot screens, map overlays over pale and busy tiles, gallery states, snackbars
  above the nav bar, pickers, `--profile` scroll of Explore list and gallery.
- Accessibility: TalkBack announces chip selection and button labels; font scale 1.3 does not clip chips or
  buttons; animations off (`adb shell settings put global animator_duration_scale 0`) keeps pressed/selected
  feedback without scale.
- `/code-review high` before finishing; merge/PR/keep is the user's call.

## 7. Risks

- Neumorphic edges are inherently low-contrast → filled primaries, rings, always-on `lineStrong` edges.
- Blur cost in lists → Inset-lite below 48px/in lists, Raised groups instead of per-row shadows, profiled on
  the handset in A3.
- Illustration matte quality on dark → explicit stop-and-ask in A0.
- Interim mixed look until Phase C: Home/Explore/spot sheet are soft; other screens keep today's look plus
  the gentle theme-level control polish.

---

## Baseline (dev-workflow phase 2) — 2026-09-14, worktree at 66a9e9c

- `flutter analyze --no-fatal-infos` → **No issues found!** (47.1s)
- `flutter test` → **All tests passed!** (+404)

Deviation from phase 4: tasks are implemented inline rather than by a fresh subagent per task, because
the foundation is one tightly coupled design system (tokens → painter → components → theme) whose
consistency depends on one author holding all of it. Review stage A is covered by `/code-review` at
phase 6.
