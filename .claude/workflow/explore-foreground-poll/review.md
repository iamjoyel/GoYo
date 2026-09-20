# Explore polls only while it is on screen — review

`/code-review`, level medium, over `git diff main...HEAD`
(`flutter_app/lib/explore_page.dart`, `flutter_app/lib/main.dart`,
`flutter_app/test/explore_poll_wiring_test.dart` — 96 insertions, 25
deletions).

## Findings

| Severity | Where | Finding | Outcome |
|---|---|---|---|
| Critical | — | none | — |
| Major | — | none | — |
| Minor | `test/explore_poll_wiring_test.dart:17` | The argument slice ended at the first `'),'`, and the comment above `active:` now sits inside that region | **Fixed** |
| Nit | `lib/explore_page.dart:25` | `services/foreground_poller.dart` is out of alphabetical order in the services block | Left: c551657 placed it the same way in home_page.dart |

### Minor — the wiring test could fail on a comment edit

`s.substring(explore, s.indexOf('),', explore))` was safe only because the new
comment happens to end `(QA A-09).` rather than `(QA A-09),`. Rewording it to
cite a second finding would have ended the slice inside the comment, dropping
`active:` out of it, and the test would have gone red claiming the wiring was
missing while it was intact.

Fixed by slicing to the paren that closes `ExplorePage(`, counting depth.
Verified rather than assumed: the comment was temporarily rewritten to
`(QA A-09, A-12),`, the test still passed, and `lib/main.dart` was restored
(`git diff --quiet` clean).

## Checks made and passed

- **Explore's tab index is unconditional.** `_connectTab` is `static const 2`;
  Explore is a literal `1` at its `_lazyTab` site and at every
  `_selectedIndex = 1`. So `_selectedIndex == 1` cannot drift.
- **Both overlay exits clear their flag.** `onBrowseMap` on the saved-spots and
  itinerary overlays each set their own flag false *and* `_selectedIndex = 1`,
  so `active` turns true as Explore comes forward. Two flags true at once would
  read as inactive, which is the safe direction.
- **`late final _refresh` is always assigned.** Everything `initState` calls
  before it (`_fetchCategories`, `_fetchPlaces`, `_loadUserData`) is `async`,
  so none can throw synchronously and strand `dispose` on an unassigned late
  field.
- **The catch-up tick does not `setState` during build.** `didUpdateWidget` →
  `active = true` → `_sync()` → `_tick()` → `_fetchPlaces()`, which awaits
  `ApiCache.get` before `_applyPlaces`. The `setState` therefore lands in a
  microtask after the frame, not inside the build phase.
- **`_lazyTab` really re-runs.** It calls `build()` on every MainScreen rebuild
  once the tab is in `_builtTabs`, and `IndexedStack` keeps hidden children in
  the element tree, so `didUpdateWidget` fires for Explore while it is hidden —
  which is what lets it be switched off.
- **No other construction site.** `ExplorePage` is built only at
  `lib/main.dart:449`; `active` defaults to `true` regardless.
- **`route_rebuild_test.dart` still resolves.** Its doc refers to "the comment
  above `ExplorePage()` in main.dart"; both the comment and the call site
  survive, and its const-page regex does not match this diff.
- **`dart:async` removal is empirical, not assumed.** `Timer` was the file's
  only symbol from it; the import was removed and `flutter analyze` confirmed
  the file still resolves (`Future` reaches it via `package:flutter/material`).

## Known limits, accepted

- Explore keeps polling behind a full-screen route pushed over MainScreen (the
  `active` flags only describe tab and overlay state). Home shipped with the
  same limit in c551657; out of scope here.
- The `didUpdateWidget → _refresh.active` hop has no behavioural test. No test
  in the repo builds `ExplorePage` — the Explore tests exercise pure functions
  lifted out of it — and standing up a harness (map, prefs, http) is well
  beyond this change. The source-text wiring test is the house standard, set by
  `home_poll_wiring_test.dart`.
- Task 7, the on-device `dumpsys netstats` comparison, was dropped at the
  phase-3 gate on the user's call. The before figure stands unmeasured
  against: ~13,000 packets on GoYo's uid in a 95 s window, Explore hidden.

## Verification

Same commands as the phase-2 baseline, re-run after the fix.

| Command | Baseline | After |
|---|---|---|
| `flutter analyze --no-fatal-infos` | `No issues found!` | `No issues found!` |
| `flutter test` | 593 passed | **595 passed** (593 + 2 new) |

No test newly red. Zero critical findings — phase 7 unblocked.
