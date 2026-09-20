# Explore polls only while it is on screen — design

## Problem

Explore refreshes its place list every 5 minutes from the moment it is first
opened until the OS freezes the process. `_startAutoRefresh` arms a bare
`Timer.periodic` in `initState`, and Explore lives in MainScreen's
`IndexedStack`: it is built lazily once and then never disposed. So the refresh
keeps firing while the traveller is on Home, Connect or Profile, behind the
itinerary and saved-spots overlays, and with the app in the background.

Every tick costs more than a request. `_applyPlaces` replaces `_places`
wholesale, so every marker is rebuilt and every pin image re-resolved — and
those pin bitmaps share `PaintingBinding`'s ImageCache with the map tiles, so
the churn evicts tiles that are still wanted. Measured on an Android 16
emulator, release build: **~13,000 packets on GoYo's uid in one 95 s window**
with the itinerary overlay open and Explore hidden.

This is QA finding A-09, already fixed for Home in c551657 (on main). Same
defect, same page-lifecycle cause, and the fix already exists.

## Approach

Reuse `lib/services/foreground_poller.dart` exactly as Home does. No new
mechanism, no second poller.

- `ExplorePage` gains `final bool active` (default `true`), fed from MainScreen
  as `_selectedIndex == 1 && !_showItinerary && !_showSavedSpots` — the same
  expression Home gets, with Explore's tab index.
- `_refreshTimer` / `_startAutoRefresh()` become
  `late final ForegroundPoller _refresh`, period unchanged at 5 minutes,
  `onTick` calling `_fetchPlaces()` behind the existing `mounted` guard.
- `didUpdateWidget` pushes `widget.active` into the poller; `dispose` disposes
  it instead of cancelling the timer.

Rejected: a `VisibilityDetector` around the tab (a new dependency, and it
cannot see the app lifecycle). Rejected: pausing the timer from MainScreen via
a callback (re-implements the poller, and loses the catch-up tick).

### The resume handler

Explore's `didChangeAppLifecycleState` refreshes **two** things on resume:
`_fetchPlaces()` and `_fetchSavedPlaces()`. Home's equivalent was deleted
outright because the poller covered both of its calls; here it covers only one.

- `_fetchPlaces()` **is removed** from it. The poller already refreshes on
  coming back to the front — at once if a full period has passed, otherwise
  after the remainder. Leaving the line in would fetch places twice on every
  resume, which is the double-fetch the task warns about.
- `_fetchSavedPlaces()` **stays, ungated**. It is a one-shot on resume, not a
  periodic leak, and it is the only thing that catches a spot saved on another
  device while the app was backgrounded. Folding it into the 5-minute tick
  would *add* recurring traffic; gating it on `active` would lose that catch-up
  when the traveller resumes onto Home and walks over to Explore afterwards.
  `_ExplorePageState` therefore keeps `WidgetsBindingObserver`.

## Scope

In scope: `ExplorePage`'s place refresh and its resume handler; the one line in
MainScreen that builds Explore; tests for both.

Out of scope: the 5-minute period itself (unchanged); `_applyPlaces` rebuilding
the whole list (a real cost, but a separate finding); `_fetchSavedPlaces`,
`_fetchCategories`, `_fetchUserRatings`, `_fetchProgress`; every other tab;
`ForegroundPoller` itself, which is not modified.

## Touched surfaces

flutter_app only.

- `lib/explore_page.dart` — class head (~168), state fields (~201), `initState`
  (~322), `dispose` (~410), `didChangeAppLifecycleState` (~603),
  `_startAutoRefresh` (~619)
- `lib/main.dart:449` — `_lazyTab(1, () => ExplorePage())`
- `test/explore_poll_wiring_test.dart` — new
- `lib/services/foreground_poller.dart` — read, not touched

## Data & API changes

None. No model, migration, endpoint or payload changes. The `/api/app/places`
call is unchanged; it simply stops being made for a page nobody is looking at.

## Risks & unknowns

- **Explore goes stale behind an overlay.** By design, and bounded: returning
  to Explore after more than 5 minutes refreshes immediately. Pull-to-refresh
  and `_fetchPlaces(force: true)` are unaffected.
- **`_lazyTab` must keep rebuilding.** It calls `build()` on every MainScreen
  rebuild once the tab is in `_builtTabs`, so a new `ExplorePage(active: …)`
  reaches `didUpdateWidget`. Verified by reading `_lazyTab`; a regression here
  would silently pin `active` to its first value. The wiring test guards the
  MainScreen line, not this.
- **`dart:async` may become an unused import** in explore_page.dart once
  `Timer` goes. `flutter analyze` will say; removing it is one line.
- **Measurement.** The ~171 MB debug APK can hit
  `INSTALL_FAILED_INSUFFICIENT_STORAGE`; measurements use
  `flutter build apk --release --target-platform android-x64` (~26 MB), which
  needs no local backend.
