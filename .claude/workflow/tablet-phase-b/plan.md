# Tablet layout phase B — plan

Worktree `.worktrees/tablet-phase-b`, branch `feat/tablet-phase-b` from `7596b17`.
Paths relative to `flutter_app/`.

## Baseline (2026-09-17, before any change)

- `flutter analyze --no-fatal-infos` → **No issues found**
- `flutter test` → **532 passed**
- Backend not touched.

## Rules

- Surgical diffs; no `dart format`. apple-design standard (loaded this session).
- One formula for every screen; a phone gets exactly its current edge (tests).
- **Sheets keep their 20 dp.** In `saved_page.dart` only the sites listed in task 3
  change; `_showSavedSheet` (819), `_showHistorySheet` (1222), `_buildSavedGrid`
  (1595) and `_buildSavedSpotsScaffold` (3203–3253) stay as they are.
- Implementation by me; one stage-A reviewer subagent after task 5, my stage-B
  review, `/code-review`, then runtime (task 6). Emulator off during builds.

---

### Task 1 — Generalise the gutter and add the form width
- **Files:** `test/layout_tokens_test.dart` · `lib/app_theme.dart` (`GoYoLayout`)
- **Change:** red first:
  - `sideGutter(1067, maxWidth: 640)` = 20 + 213.5
  - `sideGutter(411, maxWidth: 640)` = 20
  - `sideGutter(1707, maxWidth: 640, edge: 16)` = 16 + 533.5
  - `sideGutter(360, maxWidth: 640, edge: 16)` = 16
  - the existing calls unchanged
  - `formMaxWidth` ≥ 480
  - `sideGutterOf(context, maxWidth: 640)` at 1067 dp

  Then:
  ```dart
  static const double formMaxWidth = 640;
  static double sideGutter(double screenWidth,
          {double maxWidth = contentMaxWidth, double edge = GoYoSpace.xl}) =>
      edge + (screenWidth - (screenWidth < maxWidth ? screenWidth : maxWidth)) / 2;
  static double sideGutterOf(BuildContext context,
          {double maxWidth = contentMaxWidth, double edge = GoYoSpace.xl}) =>
      sideGutter(MediaQuery.sizeOf(context).width, maxWidth: maxWidth, edge: edge);
  ```
  `contentWidth` stays (Home's Highlights/hero use it).
- **Verify:** red, then `flutter test test/layout_tokens_test.dart test/home_layout_test.dart` green; analyzer clean.
- **Done when:** committed `feat(flutter): a form width and a gutter for any column`.

### Task 2 — Wizard and Edit trip in a 640 dp column
- **Files:** `lib/itinerary_wizard.dart`
  - 580 progress bar `fromLTRB(20, 4, 20, 0)`
  - 606 step footer `fromLTRB(20, 8, 20, 16)`
  - 763 overview list `fromLTRB(20, 16, 20, 12)`
  - 812 overview footer `fromLTRB(20, 4, 20, 16)`
  - 829 `_stepShell` list `fromLTRB(20, 20, 20, 12)`
- **Change:** each `20` horizontal → `g`, where
  `final g = GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth);`
  (or a `double get _formGutter` on the State). The `PageView` stays full width, as
  does the app bar.
- **Verify:** analyzer clean; `flutter test`.
- **Done when:** committed `fix(flutter): the trip wizard keeps a form's width on tablets`.

### Task 3 — Itinerary tab in Home's 840 dp column
- **Files:** `lib/saved_page.dart`. Add `double get _gutter => GoYoLayout.sideGutterOf(context);` to `_SavedPageState` and replace the horizontal `20` at:
  - 3170 page header (`build`)
  - 1744 planner header, 1836 "Your trip" row, 1904 warning, 1917 building notice, 1942 hint caption, 2007 day theme, 2028 mark-day-complete (`_buildItineraryTab`)
  - 2376 day tabs (`_buildTimelineDayTabs`, the `Clip.none` scroller: its padding lets it scroll to the edge)
  - 2567 trip summary
  - 2629 free time, 2685 break, 2732 meal, 2789 travel badges
  - 2880 stay card
  - 3104 spot card row

  Nothing else in the file changes.
- **Verify:** analyzer clean; `flutter test`; `git diff` touches only those lines plus the getter.
- **Done when:** committed `fix(flutter): the itinerary keeps a readable column on tablets`.

### Task 4 — Route map summary panel
- **Files:** `lib/itinerary_map_page.dart:644` (`_summaryCard`)
- **Change:** `left: 16, right: 16` → both
  `GoYoLayout.sideGutterOf(context, maxWidth: GoYoLayout.formMaxWidth, edge: 16)`.
  The map, day chips and back button are unchanged.
- **Verify:** analyzer clean.
- **Done when:** committed `fix(flutter): the route summary panel keeps a sheet's width on tablets`.

### Task 5 — Sign-in panel
- **Files:** `lib/login_page.dart` (the "Sign-in panel" `Container`, ~line 400)
- **Change:** add `constraints: const BoxConstraints(maxWidth: GoYoLayout.formMaxWidth),`
  with a one-line comment (a centred sheet, like the app's real ones).
- **Verify:** analyzer clean; full `flutter test`.
- **Done when:** committed `fix(flutter): the sign-in panel is a centred sheet on tablets`.

### Task 6 — Runtime verification
- **Setup:** as in phase A: a `main` reference build (already measured for Home and
  Explore; new references needed for the itinerary, wizard, map and sign-in at 360
  and 411 dp), the branch build, the local backend, one Quick build trip
  (Edinburgh, 3 days, location denied).
- **Phones (360 and 411 dp):** dp bounds diffed against `main` for:
  - the itinerary tab with a trip;
  - wizard step 1;
  - Edit trip;
  - route map;
  - sign-in.
- **Tablets (800, 1067, 1707 and 1280 × 800):**
  - itinerary column (840) with day tabs;
  - timeline rail, dots and cards aligned;
  - wizard and Edit trip fields ≤ 600 dp;
  - map panel 608 dp centred;
  - sign-in panel 640 dp centred;
  - Saved / History sheets unchanged inside.
- **Regression:**
  - drag-reorder a stop;
  - swipe a stop away (then rebuild);
  - switch day tabs;
  - mark a day complete;
  - wizard Next / Back through all 9 steps;
  - Edit trip → an answer → back;
  - route map day chips and "Open route in Google Maps" tap target (do not complete the hand-off);
  - logcat clean.
- **Done when:** every row has bounds and a screenshot, recorded in `review.md`.
