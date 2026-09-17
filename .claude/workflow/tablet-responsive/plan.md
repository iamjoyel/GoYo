# Tablet responsive layout (A-14 / A-15, phase A) — plan

Worktree `.worktrees/tablet-responsive`, branch `feat/tablet-responsive` from
`e676cbf`. All paths below are relative to `flutter_app/`.

## Baseline (2026-09-17, before any change)

- `flutter analyze --no-fatal-infos` → **No issues found**
- `flutter test` → **504 passed**, 0 failed
- Backend not touched.

## Rules for every task

- Surgical diffs; never `dart format` an existing file. Home's section wrap
  re-indents one block — review it with `git diff -w`.
- apple-design standard (loaded this session). The nav bar's design is not
  touched — its width is capped by the caller, per the user's decision.
- Every cap is wider than a phone: a 360 or 411 dp phone must render exactly as
  before. Pure helpers get red → green tests; layouts are verified on the
  emulator (task 8), because Home and Explore cannot be pumped without the map
  and network.
- Implementation by me. A-14 (landscape) is task 6; A-15 (portrait) is tasks 1–5
  and 7. They share every file, so one stage-A reviewer subagent checks both after
  task 7, then my stage-B review, then runtime (task 8).

---

### Task 1 — Layout tokens
- **Files:** `test/layout_tokens_test.dart` (new) · `lib/app_theme.dart` (new
  class after `GoYoIconSize`, ~line 529)
- **Change:** red first — tests for:
  - `spotColumns`: 320 → 1, 371 → 1, 560 → 1, 760 → 2, 1027 → 3, 1240 → 3,
    1667 → 4, 3000 → 4, 0 → 1 (available widths = screen − 40)
  - `portraitOnly`: 360 / 411 / 599.9 → true; 600 / 800 / 1067 → false
  - `contentWidth`: 360 → 360, 840 → 840, 1707 → 840
  - the caps are wider than any phone: `navBarMaxWidth`, `searchMaxWidth` and
    `contentMaxWidth` are ≥ 480
  Then add:
  ```dart
  abstract final class GoYoLayout {
    static const double tabletShortestSide = 600;
    static const double contentMaxWidth = 840;
    static const double searchMaxWidth = 560;
    static const double navBarMaxWidth = 480;
    static const double spotCardMinWidth = 320;
    static const int maxSpotColumns = 4;
    static double contentWidth(double screenWidth) =>
        screenWidth < contentMaxWidth ? screenWidth : contentMaxWidth;
    static int spotColumns(double available) =>
        ((available + GoYoSpace.lg) / (spotCardMinWidth + GoYoSpace.lg))
            .floor()
            .clamp(1, maxSpotColumns);
    static bool portraitOnly(double shortestSide) =>
        shortestSide < tabletShortestSide;
  }
  ```
  with a doc comment giving the reason for each value.
- **Verify:** `flutter test test/layout_tokens_test.dart` fails to compile
  (red), then passes; `flutter analyze --no-fatal-infos` clean.
- **Done when:** committed as `feat(flutter): layout tokens for screens wider than a phone`.

### Task 2 — Grid rows helper
- **Files:** `test/spot_grid_test.dart` (new) · `lib/explore_page.dart` (new
  top-level function at end of file)
- **Change:** red first — `spotRows([1..7], 3)` → `[[1,2,3],[4,5,6],[7]]`;
  `spotRows([], 3)` → `[]`; `spotRows([1,2], 1)` → `[[1],[2]]`; columns < 1 are
  treated as 1. Then add `List<List<T>> spotRows<T>(List<T> items, int columns)`.
- **Verify:** red, then `flutter test test/spot_grid_test.dart` passes.
- **Done when:** committed as `feat(flutter): split spot cards into grid rows`.

### Task 3 — Hero height helper
- **Files:** `test/home_layout_test.dart` (add a group) · `lib/home_page.dart`
  (new top-level function beside `destinationCardWidth`, ~line 1955)
- **Change:** red first — `heroBannerHeight(320)` → 180, `(440)` → 180,
  `(560)` → 224, `(800)` → 320, `(1667)` → 320. Then
  `double heroBannerHeight(double columnWidth) => (columnWidth / 2.5).clamp(180.0, 320.0);`
  (argument = the width inside the 20 dp gutters).
- **Verify:** red, then `flutter test test/home_layout_test.dart` passes.
- **Done when:** committed with task 5 (the helper has no caller until then) —
  or alone if task 5 slips.

### Task 4 — Nav bar width cap
- **Files:** `lib/main.dart:358` (`bottomNavigationBar:`)
- **Change:** wrap the `_LiquidGlassNavBar(...)` call:
  ```dart
  bottomNavigationBar: Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: GoYoLayout.navBarMaxWidth),
      child: _LiquidGlassNavBar(...),
    ),
  ),
  ```
  plus a two-line comment (why capped, and that the bar itself is unchanged).
  Nothing inside `_LiquidGlassNavBar` changes; its `LayoutBuilder` already derives
  the slot width from its own constraints.
- **Verify:** `flutter analyze --no-fatal-infos` clean; runtime in task 8.
- **Done when:** committed as `fix(flutter): cap the nav bar's width on tablets`.

### Task 5 — Home content column
- **Files:** `lib/home_page.dart`
  - `_buildTop` (~line 553): wrap the inner `Padding` in
    `Center(heightFactor: 1, child: ConstrainedBox(maxWidth: GoYoLayout.contentMaxWidth, ...))`;
    the `HomeMapBackdrop` stays full-bleed.
  - `build` (~line 463): the outer `Column` keeps `_buildTop(context)` as its
    first child; everything after it moves into
    `Center(heightFactor: 1, child: ConstrainedBox(maxWidth: contentMaxWidth, child: Column(stretch, children: [...])))`.
  - `_HighlightsCarousel.build` (~line 1338) and `_DestinationsRow.build`
    (~line 1709): `MediaQuery.sizeOf(context).width` →
    `GoYoLayout.contentWidth(MediaQuery.sizeOf(context).width)`.
  - `_HeroBanner.build` (~line 1145): `height: 180` →
    `heroBannerHeight(GoYoLayout.contentWidth(MediaQuery.sizeOf(context).width) - GoYoSpace.xl * 2)`.
- **Verify:** `flutter analyze --no-fatal-infos` clean; `flutter test` 504 + new
  tests pass; `git diff -w` shows only the wrap and the three width reads.
- **Done when:** committed as `fix(flutter): Home keeps a readable column on tablets`.

### Task 6 — Orientation rule (A-14)
- **Files:** `lib/main.dart:46-58`
- **Change:** replace the unconditional lock:
  ```dart
  final display = PlatformDispatcher.instance.implicitView?.display;
  final shortestSide = display == null
      ? 0.0
      : display.size.shortestSide / display.devicePixelRatio;
  if (GoYoLayout.portraitOnly(shortestSide)) {
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  }
  ```
  An unknown display (size zero) keeps the lock — today's behaviour. Rewrite the
  comment: phones keep the lock for the Connect-card reason; a tablet's short side
  is as tall as a phone's long one, and Android 16 ignores the lock there anyway.
- **Verify:** analyzer clean; runtime in task 8 via
  `adb shell dumpsys activity activities | grep -i "requestedOrientation\|mOrientation"`
  (or `dumpsys window` `mLastOrientationSource`) on phone and tablet geometry.
- **Done when:** committed as `fix(flutter): let tablets rotate; phones stay portrait`.

### Task 7 — Explore search cap and spot grid
- **Files:** `lib/explore_page.dart`
  - ~line 1595: `child: _buildSearchBar()` →
    `Align(alignment: Alignment.centerLeft, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: GoYoLayout.searchMaxWidth), child: _buildSearchBar()))`.
    Chips stay full width.
  - ~line 1774: inside the sheet builder compute
    `final columns = GoYoLayout.spotColumns(MediaQuery.sizeOf(context).width - GoYoSpace.xl * 2);`
    and replace `...displayPlaces.take(_listVisible).map(_buildPlaceCard)` with:
    one column → the existing call, unchanged; more → for each
    `spotRows(visible, columns)` a
    `Row(crossAxisAlignment: start, children: [Expanded card, SizedBox(width: lg), …])`,
    padding a short last row with empty `Expanded` cells.
- **Verify:** analyzer clean; full `flutter test`.
- **Done when:** committed as `fix(flutter): Explore lays spots out in a grid on tablets`.

### Task 8 — Runtime verification (emulator, local backend)
- **Setup:** `backend/dev_sqlite.py` on :8000 (kill stray python first);
  `flutter build apk --debug --dart-define=GOYO_API_BASE=http://127.0.0.1:8000`
  from the worktree; uninstall, install, `adb reverse tcp:8000 tcp:8000`.
- **Geometries** (`adb shell wm size WxH; wm density D`, relaunch the app after each):
  | Geometry | dp | Checks |
  |---|---|---|
  | 1080x1920 @480 | 360 × 640 | phone unchanged: nav bar, Home, Explore card bounds match the pre-change build; portrait lock requested |
  | 1080x2400 @420 | 411 × 914 | the same |
  | 1200x1920 @240 | 800 × 1280 | 2 columns; nav bar 452 dp centred; Home column full width (< 840) |
  | 1600x2560 @240 | 1067 × 1707 | 3 columns; Home column 840 centred; search 560; no lock requested |
  | 2560x1600 @240 | 1707 × 1067 | 4 columns; hero 320 tall; nav bar centred; spot sheet ≤ 640 |
  | 1920x1200 @240 | 1280 × 800 | 3 columns; landscape reads |
- **Bounds:** `uiautomator dump` → nav bar, search field, first cards, hero,
  Highlights; screenshots at every geometry.
- **Regression:** tap each nav slot and drag the droplet (tablet + phone); search
  field opens the keyboard; sheet drag + snap; "Show more"; spot sheet open/close;
  save a spot; Home pull-to-refresh; offline banner still pushes Explore's search
  bar down (A-08); logcat free of `RenderFlex overflowed` and exceptions.
- **Pre-change reference:** the phone bounds are taken from a build of `main`
  (`e676cbf`) before installing the branch build.
- **Cleanup:** `wm size reset; wm density reset`.
- **Done when:** every row above has a screenshot and bounds, recorded in
  `review.md`.
