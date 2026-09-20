# Explore polls only while it is on screen — plan

Design: `design.md` in this folder. Approved 2026-09-20, with the resume
handler's `_fetchSavedPlaces()` left ungated.

## Baseline (phase 2, recorded before any edit)

Branch `claude/eloquent-einstein-5434e5` in the harness worktree
`O:/GoYo App/.claude/worktrees/eloquent-einstein-5434e5`, which already
contains `main` (so `ForegroundPoller` from c551657 is present). No nested
`.worktrees/` worktree: this session is confined to the harness one.

| Command | Result |
|---|---|
| `flutter analyze --no-fatal-infos` | `No issues found!` (25.3s) |
| `flutter test` | `All tests passed!` — **593 tests** |

Zero pre-existing failures. Anything red later is a regression.

All paths below are relative to `flutter_app/`. Surgical diffs only — no
`dart format`, no reflowing of untouched lines.

---

### Task 1 — Red: a wiring test for Explore

- **Files:** `test/explore_poll_wiring_test.dart` (new). Mirror
  `test/home_poll_wiring_test.dart` — same source-reading shape, same voice.
- **Change:** two tests.
  1. *"Explore is told when it is on screen"* — read `lib/main.dart`, normalise
     `\r\n`, find `ExplorePage(`, slice to the next `'),'`, and assert the args
     contain `active:`, `_selectedIndex == 1`, `_showItinerary`,
     `_showSavedSpots`.
  2. *"Explore does not arm a refresh timer of its own"* — read
     `lib/explore_page.dart` and assert it contains `ForegroundPoller` and does
     **not** contain `Timer.periodic`.
- **Verify:** `flutter test test/explore_poll_wiring_test.dart`
- **Done when:** both tests fail, for the stated reasons — `active:` missing
  from main.dart and `Timer.periodic` still present in explore_page.dart.

### Task 2 — Give ExplorePage an `active` flag

- **Files:** `lib/explore_page.dart:168-173`
- **Change:** add to `ExplorePage`, above the constructor:

  ```dart
  /// Whether Explore is on screen. It lives in the tab stack and is never
  /// disposed, so without this its refresh ran on every other tab (QA A-09).
  final bool active;

  const ExplorePage({super.key, this.active = true});
  ```

  Default `true` so any other construction site keeps today's behaviour.
- **Verify:** `flutter analyze --no-fatal-infos lib/explore_page.dart`
- **Done when:** analyze is clean and `ExplorePage(active: false)` compiles.

### Task 3 — Swap the bare timer for ForegroundPoller

- **Files:** `lib/explore_page.dart` — import block (~line 1), field `~201`,
  `initState` `~343`, `dispose` `~411`, `didChangeAppLifecycleState` `~603`,
  `_startAutoRefresh` `~613-626`
- **Change:**
  - Add `import 'services/foreground_poller.dart';` next to the other
    `services/` imports.
  - Replace `Timer? _refreshTimer;` with, keeping the existing explanatory
    comment now attached to the poller:

    ```dart
    /// Refreshes the place list every 5 minutes while Explore is on screen and
    /// the app is in front, and at once on coming back after longer than that.
    late final ForegroundPoller _refresh;
    ```
  - In `initState`, replace the `_startAutoRefresh();` call with:

    ```dart
    _refresh = ForegroundPoller(
      period: const Duration(minutes: 5),
      onTick: () {
        if (!mounted) return;
        _fetchPlaces();
      },
    )..active = widget.active;
    ```
  - Add, directly after `initState`:

    ```dart
    @override
    void didUpdateWidget(ExplorePage oldWidget) {
      super.didUpdateWidget(oldWidget);
      _refresh.active = widget.active;
    }
    ```
  - In `dispose`, replace the two `_refreshTimer` lines with
    `_refresh.dispose();`. Leave every other line of `dispose` alone,
    `WidgetsBinding.instance.removeObserver(this)` included.
  - In `didChangeAppLifecycleState`, delete **only** the `_fetchPlaces();`
    line — the poller refreshes on return, so keeping it fetches places twice
    per resume. `_fetchSavedPlaces();` stays, and so does the observer mixin.
  - Delete `_startAutoRefresh()` entirely. Move its comment block — the one
    explaining why 5 minutes and why `_applyPlaces` churn is expensive — onto
    the poller field, keeping the prose; do not rewrite it.
- **Verify:** `flutter analyze --no-fatal-infos`
- **Done when:** analyze is clean and no `_refreshTimer` remains
  (`grep -n "_refreshTimer\|_startAutoRefresh" lib/explore_page.dart` is
  empty).

### Task 4 — Drop the now-unused `dart:async` import, if analyze says so

- **Files:** `lib/explore_page.dart:1`
- **Change:** `Timer` was the file's only `dart:async` symbol. If, and only if,
  task 3's analyze reports `unused_import` for `dart:async`, delete that one
  line. If analyze stays silent, leave it — `Future` may be reaching the file
  through it.
- **Verify:** `flutter analyze --no-fatal-infos`
- **Done when:** `No issues found!`, with the import kept or dropped per the
  analyzer rather than per assumption.

### Task 5 — MainScreen tells Explore whether it is on screen

- **Files:** `lib/main.dart:449`
- **Change:** replace `_lazyTab(1, () => ExplorePage()),` with the same shape
  Home uses three lines above, Explore's index substituted:

  ```dart
  _lazyTab(
      1,
      () => ExplorePage(
            // On screen only as the selected tab with no overlay on top: its
            // 5-minute refresh stops everywhere else (QA A-09).
            active: _selectedIndex == 1 && !_showItinerary && !_showSavedSpots,
          )),
  ```

  `_lazyTab` re-runs `build()` on every MainScreen rebuild once the tab is in
  `_builtTabs`, so the new value reaches `didUpdateWidget`.
- **Verify:** `flutter test test/explore_poll_wiring_test.dart`
- **Done when:** both task-1 tests go green.

### Task 6 — Green: the whole suite and the analyzer

- **Files:** none
- **Change:** none — verification only.
- **Verify:** `flutter analyze --no-fatal-infos` then `flutter test`
- **Done when:** `No issues found!` and **595** tests pass (593 baseline + the
  two new ones), with no test newly red.

### Task 7 — Measure it on the device — SKIPPED

**Dropped at the phase-3 gate, on the user's call.** The change is verified by
the analyzer and the suite instead. The before figure from the report stands
unmeasured against: ~13,000 packets on GoYo's uid in a 95 s window with
Explore hidden.

- **Files:** none (scratchpad only)
- **Change:** build `flutter build apk --release --target-platform android-x64`
  (~26 MB; the ~171 MB debug APK risks
  `INSTALL_FAILED_INSUFFICIENT_STORAGE`). Install on the Android 16 emulator,
  open Explore so the tab is built, open the itinerary overlay, and sample
  GoYo's uid line from `adb shell dumpsys netstats` twice, 95 s apart. Do the
  same on a build of `main` for the before figure.
- **Verify:** the two deltas, side by side, same window length, Explore hidden
  in both.
- **Done when:** the after-delta is a small fraction of the before-delta, and
  both numbers are written into `review.md`.

---

## Out of scope, restated

The 5-minute period, `_applyPlaces` replacing the whole list, the other tabs,
and `ForegroundPoller` itself. None of them are touched.
