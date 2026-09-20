# QA P3 fixes — plan

Worktree `.worktrees/qa-p3-fixes`, branch `fix/qa-p3-fixes` from `6bd7ebd`. Paths
relative to `flutter_app/`.

## Baseline (2026-09-17)

`flutter analyze --no-fatal-infos` → No issues found · `flutter test` → **535 passed**.

## Rules

Surgical diffs, no `dart format`; tests first; one bug fully done before the next;
stage-A reviewer per bug, stage-B by me; emulator off during builds.

---

## A-07

### Task A07-1 — Tests for the location outcomes (red)
- **File:** `test/location_access_test.dart` (new). A `_FakeGeolocator extends
  GeolocatorPlatform` (extending, not implementing, passes the platform token check)
  scripted per call: services on/off, permission, and a queue of responses for
  `getCurrentPosition` (position, throw `LocationServiceDisabledException`, throw
  `TimeoutException`), recording each call's `LocationSettings` so the tests can tell
  a device-only (`AndroidSettings.forceLocationManager`) request from a fused one.
  `debugDefaultTargetPlatformOverride = TargetPlatform.android`.
- **Cases (testWidgets, for the binding's lifecycle):**
  1. fused fix → ok, one fused call (unchanged behaviour)
  2. fused throws `LocationServiceDisabledException` with services on → a device-only
     retry that succeeds → ok; a **second** `getLocation` goes straight to
     device-only (one call)
  3. …and the device-only retry times out → `accuracyOff`, `opensLocationSettings`
  4. fused times out while the app was `inactive` during the wait → after `resumed`, a
     device-only retry → ok
  5. fused times out with the app in front throughout → `noFix`, no retry
  6. services really off → `servicesOff`, no position call
- **Verify:** `flutter test test/location_access_test.dart` fails (red).

### Task A07-2 — Implement in `lib/services/location_access.dart`
- `LocationDenial.accuracyOff` + its `message`; `bool get opensLocationSettings`.
- A session flag `_accuracyPromptDeclined` with `@visibleForTesting
  resetLocationSession()`.
- `_currentPosition({accuracy, timeLimit, deviceOnly})` builds `AndroidSettings(
  forceLocationManager: true)` on Android when `deviceOnly`, else `LocationSettings`.
- In `getLocation`: device-only when the flag is set; on
  `LocationServiceDisabledException` (services were on) set the flag and retry
  device-only; on `TimeoutException` retry device-only once after resume **if** an
  `AppLifecycleListener` saw the app leave the foreground during the wait; a failed
  device-only retry after a decline → `accuracyOff`.
- **Verify:** the new tests green; full `flutter test`; analyzer clean.

### Task A07-3 — Explore's action
- **File:** `lib/explore_page.dart` `_showLocationDenial`: when
  `result.opensLocationSettings`, the Settings action calls
  `Geolocator.openLocationSettings()`; `needsSettings` keeps `openAppSettings()`.
- **Verify:** analyzer clean; full `flutter test`.

### Task A07-4 — Runtime (emulator, Location Accuracy off — switched by the user)
- Reproduce first on the `main` build: slow decline (> 15 s) → nothing; fast decline →
  "Turn on location services".
- Branch build: fast decline → puck and map move (device-only fix), no second dialog on
  the next tap; slow decline → puck after returning; Turn on after > 15 s → puck;
  Home's locate button → same; logcat clean.
- Phones only (no layout change): 411 dp.

## A-09

### Task A09-1 — ForegroundPoller tests (red)
- **File:** `test/foreground_poller_test.dart` (new, `testWidgets` for fake time and the
  binding's lifecycle; a controllable `now`).
- **Cases:** ticks every period while active and resumed · no ticks while inactive
  tab · no ticks while `hidden`/`paused`, ticking again after `resumed` · becoming
  active after ≥ period ticks at once, after < period does not · returning to the
  foreground after ≥ period ticks at once · `inactive` (dialog) keeps ticking ·
  `dispose` stops everything.
- **Verify:** red.

### Task A09-2 — Implement `lib/services/foreground_poller.dart`
- `class ForegroundPoller with WidgetsBindingObserver` — `ForegroundPoller({required
  Duration period, required VoidCallback onTick, DateTime Function() now =
  DateTime.now})`, registers itself; `set active(bool)`; `dispose()`; the construction
  time counts as the last tick.
- **Verify:** tests green; analyzer clean.

### Task A09-3 — Home uses it; MainScreen says when Home is on screen
- `lib/home_page.dart`: `final bool active` (default `true`); `initState` builds the
  poller (`onTick` = `fetchData()` + `_fetchNotifications()`); `didUpdateWidget` sets
  `poller.active`; `dispose` disposes it; remove `_refreshTimer`,
  `_startAutoRefresh`, `didChangeAppLifecycleState` and the observer mixin/registration
  if nothing else uses them.
- `lib/main.dart:425`: `HomePage(active: _selectedIndex == 0 && !_showItinerary &&
  !_showSavedSpots, …)`.
- **Verify:** analyzer clean; full `flutter test`.

### Task A09-4 — Runtime
- Same `dumpsys netstats` 95 s windows on the branch build: Home idle (polls continue),
  Explore idle (≈ 0), backgrounded (0), itinerary overlay over Home (≈ 0); back to Home
  after > 30 s refreshes at once; logcat clean.

## A-10

### Task A10-1 — Hero tests (red)
- **File:** `test/home_hero_test.dart` (new). Pump `HomeHeroBanner(title: 'Discover
  Your Next Adventure', subtitle: 'Hand-picked places near you', imageUrl: '')` in a
  320 dp-wide column (a 360 dp phone inside its gutters) at text scale 1.0 and 2.0.
- **Cases:** at 1.0 the card is exactly `heroBannerHeight(320)` = 180 dp tall · at 2.0
  the title's top is inside the card and the card is taller than 180 · no overflow
  errors at either.
- **Verify:** red (class not public; then the clipped layout fails the 2.0 case).

### Task A10-2 — Hero layout
- **File:** `lib/home_page.dart`: rename `_HeroBanner` → `HomeHeroBanner`; photo and
  gradient `Positioned.fill`; text column in `Padding(18, 16, 18, 16)` inside
  `ConstrainedBox(minHeight: heroHeight)` + `Align(bottomLeft)`.
- **Verify:** tests green; full suite; analyzer.

### Task A10-3 — Nav bar text-scale limit at the call site
- **File:** `lib/main.dart` `bottomNavigationBar:` — wrap `_LiquidGlassNavBar(...)` in
  `MediaQuery.withClampedTextScaling(maxScaleFactor: X, child: …)`, X measured in
  A10-4 (start at 1.3). `nav_bar_lock_test` must stay green.

### Task A10-4 — Runtime
- `font_scale` 1.0 / 1.3 / 2.0 on the emulator at 360 and 411 dp (restore 1.0 after):
  hero title fully visible; each tab's capsule label unclipped; at 1.0 hero and nav
  bounds identical to `main`.

## A-11

### Task A11-1 — Header tests (red)
- **File:** `test/trip_header_test.dart` (new). Pump `TripHeaderBar` (title, four
  callbacks, `hasNotes`, `saved`) at 320 dp (a 360 dp phone inside its gutters) and
  371 dp, at text scale 1.0 and 2.0.
- **Cases:** the title renders in full at every width and scale (its rect is as wide
  as the same text laid out unconstrained) · at 371 dp the actions sit on the title's
  line · at 320 dp with notes they sit below it · every action has a semantics label,
  including Notes.
- **Verify:** red.

### Task A11-2 — Extract and wrap
- **File:** `lib/saved_page.dart`: `TripHeaderBar` (public, in this file) holding the
  accent bar + title group and the actions group inside a `Wrap`
  (`alignment: spaceBetween`, `crossAxisAlignment: center`, spacing 8, runSpacing 8);
  `_planAction` moves into it and takes `semanticLabel`; the state passes callbacks.
- **Verify:** tests green; full `flutter test`; analyzer clean; `git diff -w` shows
  only the header.

### Task A11-3 — Runtime
- 360 and 411 dp, text 1.0 and 2.0, trip built: the heading is never "Your…"; the
  actions are reachable; Save/Edit/Full still work (Save toggles to Saved, Edit opens
  the wizard, Full opens the map); logcat clean.

## A-12

### Task A12-1 — Rest-size tests (red)
- **File:** `test/explore_sheet_test.dart` (new), unit tests for
  `placesSheetRestSize({screenHeight, barClearance, textScaleFactor})`.
- **Cases:** 914 dp with an 89 dp clearance → 0.40 (today's value, tall phones do not
  move) · 640 dp → ≈ 0.57, and the first card then clears the bar · larger text
  raises it · clamped to 0.40–0.62 · a zero height falls back to 0.4.
- **Verify:** red.

### Task A12-2 — Use it in the sheet
- **File:** `lib/explore_page.dart`: `kSpotCardPhotoHeight` (190) used by the card and
  the calculation; `placesSheetRestSize` as `initialChildSize`, the single
  `snapSizes` entry and the size the header tap animates to (three literal 0.4s).
- **Verify:** tests green; full `flutter test`; analyzer clean.

### Task A12-3 — Runtime
- 360 × 640 and 411 × 914: at rest the first card's name is above the nav bar's top;
  at 411 the sheet's rest position is unchanged from `main`; drag up/down still snaps;
  "Show more" and the spot sheet still work; logcat clean.

## A-13

### Task A13-1 — Opening-size tests (red)
- **File:** `test/place_sheet_size_test.dart` (new) for `spotSheetInitialSize`.
- **Cases:** 914.3 → 0.72 exactly · 640 → 0.94, and the task row then fits above the
  bottom · a tablet's 1067 → 0.72 (clamped, unchanged) · never above 0.94 · a zero
  height falls back to 0.72 · the arithmetic of the bug itself (0.72 of 640 leaves
  the row below the fold).
- **Verify:** red.

### Task A13-2 — Use it
- **File:** `lib/widgets/place_sheet.dart`: `initialChildSize` and the single
  `snapSizes` entry come from the function.
- **Verify:** tests green; full `flutter test`; analyzer clean.

### Task A13-3 — Runtime
- 360 × 640: opening a spot shows the slide-to-complete bar and Navigate without
  scrolling; dragging and closing still work; 411 × 914 opens exactly as before;
  logcat clean.
