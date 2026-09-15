# Phase C migration brief — every agent reads this in full first

You are migrating GoYo Flutter screens onto the **soft-depth** design system ("soft depth, clear
usability"). The foundation and a pilot (Home, Explore, spot sheet) are finished and approved.
Your job is a **visual restyle of the files you are assigned — nothing else**.

Worktree: `O:\GoYo App\.worktrees\soft-depth-redesign\flutter_app` (branch `feat/soft-depth-redesign`).
Work ONLY in that directory. Other agents are editing other files in the same worktree at the same time.

## Read before editing (in this order)

1. `lib/widgets/soft.dart` — the components. Read the whole file; the doc comments are the spec.
2. `lib/app_theme.dart` — tokens: `GoYo.*` colours (esp. `ground`, `surfaceInset`, `floatSurface`,
   `lineStrong`, `raisedLift`, `ctaFill/onCta`, `onBrass`, `onSuccess`, `onDanger`, `accent`),
   `GoYoRadius`, `GoYoSpace`, `GoYoIconSize`, `GoYoType`, `GoYoMotion`, `GoYoDepth`.
3. The pilot, as worked examples of exactly the style expected:
   `git show eee7a82 -- lib/home_page.dart` and `git show 2882617 -- lib/explore_page.dart lib/widgets/place_sheet.dart`.

## Hard rules (a violation means your work is thrown away)

- **Surgical diffs.** Never run `dart format` or any formatter. Match the file's existing style by
  hand. Change only the lines the restyle needs. Do not reorder, rename, or "clean up" unrelated code.
- **Never rewrite a file through PowerShell** `Get-Content`/`Set-Content` (it re-encodes UTF-8 into
  mojibake and adds a BOM). Use the Edit tool only. Never add a BOM.
- **Behaviour is frozen.** Do not change logic, data flow, network calls, navigation targets, strings a
  user reads (except where noted below), `Key`s, callbacks, or state handling. If a restyle seems to
  need a behaviour change, don't — note it in your report.
- **No commits, no `git stash`, no `flutter pub get`, no `flutter test`, no `flutter build`.** The lead
  runs tests and commits. You may run `dart analyze <your files>` and the guard script below.
- **Do not touch** `lib/main.dart`, `lib/app_theme.dart`, `lib/widgets/soft.dart`, any `test/` file
  (except the one explicitly assigned to you), or any file not in your assignment. If you need a new
  shared component, do not add it — build it locally in your file as a private widget and say so in
  your report.
- Comments record *why*, in the house voice (see existing comments). Don't add "what" comments. Keep
  existing comments unless the code they describe is gone.

## The system (how to restyle)

**Page ground.** A migrated page paints `GoYo.ground` (not `GoYo.bg`): `Scaffold(backgroundColor:
GoYo.ground)` or the page's root `Container(color: GoYo.ground)`. Inner fills that were `GoYo.bg`
become recesses: `SoftSurface(depth: GoYoDepth.inset, lite: true)` or `GoYo.surfaceInset`.

**Four tiers** (`SoftSurface(depth: …)`):
- *Raised* — content cards, secondary buttons, unselected chips/tiles. Replaces every
  `color: GoYo.card + Border.all(GoYo.line) + GoYo.softShadow` card recipe.
- *Inset* (`lite: true` below 48px or in repeated list items) — fields, tracks, icon tiles,
  status pills, selected choice tiles.
- *Flat* — rows inside a card, chat bubbles, disabled.
- *Floating* — over maps/photos, sheets, dialogs, popovers, a dragged row.

**Rules that must hold:**
- Primary action = `SoftButton.primary` (filled). Secondary = `.secondary`. Quiet = `.tertiary`
  (`danger: true` for a quiet destructive). Loud destructive = `.destructive`. `compact: true` inside
  cards. `expand: true` for full width. Use `loading:` instead of swapping in a spinner by hand.
- Selected state = `selected: true` on `SoftSurface`/`SoftChip` (recess + accent ring + accent label)
  **plus** `Semantics(selected:)` (SoftPressable/SoftChip do that). Never `ctaFill` as a selected fill.
- Tappable custom surfaces: `SoftPressable(onTap:, builder: (context, s) => SoftSurface(pressed:
  s.pressed, ring: s.focused ? GoYo.accent : null, ringWidth: 2, …))`. Pass `semanticLabel` only when
  the visible text is not the right announcement (it replaces the child's text).
- Back button + page title rows → `SoftPageHeader(title:, subtitle:, actions: [...])` or
  `SoftIconButton.back()`. Icon-only buttons → `SoftIconButton(icon:, tooltip:, onPressed:)`
  (`floating:` over imagery, `filled:` for a primary round action, `active:` for an on toggle,
  `busy:` while working, `circle:`).
- Settings/menu lists → `SoftGroup(children: [SoftListRow(...), SoftListRow.toggle(...)])`.
  `SoftListRow(chevron: false)` for a row that does something rather than going somewhere.
- 38–44px tinted icon squares → `SoftIconTile(icon:, tone:)`. Small tinted labels/badges on the ground
  → `SoftPill(label:, tone:)`. Status/notice banners → `SoftNotice.info/.success/.warning/.error`.
  Empty screens → `SoftEmptyState(icon:, title:, message:, action:)`. Section titles with the 4px accent
  bar → `SoftSectionHeader`. Progress bars → `SoftProgressBar`. Segmented tabs → `SoftSegmented`.
  Full-page loading spinner → a static `SoftSkeleton` layout where the shape is known; a centred
  spinner is acceptable where it isn't. No looping animations.
- Text fields → `SoftField` where the field is a plain labelled input. Where a `TextField` is embedded in
  custom chrome (chat composer, search pill), keep the `TextField` with `InputBorder.none` and put it in
  a `SoftSurface(depth: GoYoDepth.inset, edge: true)`.
- Bottom sheets: `showModalBottomSheet(backgroundColor: Colors.transparent, builder: … SoftSheet(child:
  …))`. For a `DraggableScrollableSheet` whose list must fill: `SoftSheet(fill: true, handle: false,
  padding: EdgeInsets.zero, child: …)` and keep the list's own handle. Raised things inside a sheet are
  automatically made of the sheet (`SoftGround`).
- Dialogs: keep `AlertDialog`; delete `backgroundColor: GoYo.card` and shape overrides (the theme
  styles it). Actions: `TextButton` stays OK, or `SoftButton.tertiary(compact: true)` /
  `SoftButton.tertiary(danger: true, compact: true)`.
- Snackbars: leave `SnackBar`s alone unless they hard-code `Colors.*`/`GoYo.abyss` backgrounds — then
  drop the colour (the theme paints `inverseSurface`).
- Material `Switch`/`Slider`/`Checkbox`: delete inline `activeColor/activeTrackColor/activeThumbColor/
  inactive*` so the theme applies (the inline verdigris was wrong in dark mode).
- **Colours:** text on a `brass` fill uses `GoYo.onBrass`, on `success` → `GoYo.onSuccess`, on `danger`
  → `GoYo.onDanger`, on `ctaFill`/`accent` → `GoYo.onCta`. Text on raw `verdigris` fill → `GoYo.abyss`.
  White/`Colors.white` text is only OK on photos/scrims. `Colors.green/amber/red/blue` and off-palette
  hex colours → palette tokens (success / brass / danger / accent). Keep `GoYo.verdigrisDeep` out.
- **Tokens only:** radii `GoYoRadius.*` (bare numbers allowed only 2/3/4/16); spacing prefer
  `GoYoSpace.*` in the lines you touch; icon sizes `GoYoIconSize.small/regular/large/display`;
  text `GoYoType.*` (+`.copyWith(color:)`), no `fontSize` 12–25 literals in lines you touch (below 12
  is allowed for tiny badge text). Durations `GoYoMotion.*`.
- **Depth only via the system:** no `BoxShadow(`, `GoYo.softShadow`, `GoYo.glassShadow` in your files.
  Art that is not interface (a map pin's drop shadow, a photo scrim, confetti, a glow on a celebration)
  may keep a shadow with a trailing `// ignore: soft-depth -- <what it is>` on the line where the
  `BoxShadow(` / `Icon(` starts. Same escape for an icon whose size is proportional to art.
- Imagery: keep `ClipRRect` around photos, but put it INSIDE a `SoftSurface` (or use
  `SoftSurface(clipChild: true)`) — never wrap a `SoftSurface` in a `ClipRRect`. Horizontal lists of
  raised items need vertical padding ≥ `GoYoSpace.lg` (shadow room) and a height that includes it.
- `BackdropFilter` glass: replace with `SoftSurface(depth: GoYoDepth.floating)` unless the blur is over
  a photo/map where it genuinely helps legibility; then keep blur but use `GoYo.floatSurface` at ≥0.82
  alpha and no hand-written shadow.
- **Never `const` a route builder** (`builder: (_) => const X()` fails route_rebuild_test).

## Tests that constrain specific files (do not break them)

- `auth_flow_test.dart` (signup_flow_page, login_page): exactly one real `FilledButton` on each signup
  step (`find.byType(FilledButton)`) — keep it a `FilledButton` (theme styles it; you may set
  `style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52))` etc.); `find.widgetWithText(
  TextField, …)` and `find.byType(TextField).last` — keep real `TextField`s (SoftField contains one);
  `Key('signup_consent_checkbox')` stays on the tappable consent control; `Icons.arrow_back_rounded` is
  tapped to go back; Apple sign-in button must stay above Google; the date picker's `OK`;
  `find.byType(LegalDocumentPage)`.
- `action_popover_test.dart` (widgets/action_popover.dart): a `Material` ancestor must remain; row
  labels keep `decoration: TextDecoration.none`; Delete colour == `GoYo.danger`; card position checks
  within ±4px (don't change card width 268, margins or anchor maths); taps at (20,20)/(10,10) must land
  outside the card.
- `trip_notes_popover_test.dart`: `find.byTooltip('Close')` must exist; `tapAt(8,8)` outside the card.
- `message_gestures_test.dart` (widgets/message_bubble.dart): `find.byType(MessageBubble)`; no
  `SelectableText`; text returns to resting offset after swipe; icons `Icons.mic_rounded`,
  `Icons.favorite_rounded` stay.
- `slide_to_complete_test.dart` (widgets/slide_to_complete.dart): discovers the track as the first
  opaque non-circle `Container`'s `BoxDecoration.color` and the thumb as the first `BoxShape.circle`
  `Container`; label `Text.style.color`, `Icon.color` and spinner colour must be explicit; track ≥3:1
  against `GoYo.card`. If you restyle it, keep `Container`+`BoxDecoration(color:)` for track and thumb
  (you may add an inset edge painter/foreground decoration around them) OR update that test
  deliberately, keeping the ≥3:1 check. You are allowed to edit that one test file if assigned.
- `theme_toggle_test.dart`, `route_rebuild_test.dart`, `palette_contrast_test.dart`,
  `nav_bar_lock_test.dart`, `design_tokens_test.dart` must stay green.

## Verify before you report

```
cd "O:\GoYo App\.worktrees\soft-depth-redesign\flutter_app"
dart analyze lib/<your files>          # must be "No issues found!"
python "C:\Users\joyel\AppData\Local\Temp\claude\O--GoYo-App\4d7b8877-82b8-450a-a3be-b743627530dd\scratchpad\soft_guard.py" lib/<your files>   # must print OK
git diff --stat -- lib/<your files>    # sanity: changes proportional to the restyle
```

## Report (your final message)

- Files changed with `git diff --stat` numbers.
- What each screen now uses (one line per screen).
- Every place you deliberately left legacy styling, and why.
- Any `// ignore: soft-depth` you added, with the reason.
- Anything that looked like a behaviour bug you noticed but did NOT fix.
- Confirmation that `dart analyze` and the guard both passed (paste the last lines).
