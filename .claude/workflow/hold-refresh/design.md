# Hold a nav tab to refresh — design

## Problem

The owner asked for this on 2026-12-05: "press and hold the navigation button to refresh the page".

Every tab already reloads when you pull down on it. Pulling down is awkward on Explore, where the list is a sheet over a map, and it is easy to miss on the other tabs. Holding the tab's button should do the same thing.

## Approach

**The bar's own code is not touched.** `_LiquidGlassNavBar` and `_GlowCapsule` are hash-locked by `nav_bar_lock_test`, which is the owner's standing rule. The bar's look, glass, droplet, haptics and taps all stay byte-for-byte the same.

Instead, a plain pointer `Listener` (`HoldToRefresh`, new file `lib/widgets/hold_to_refresh.dart`) wraps the bar at its call site in `main.dart`. That is the same place the approved width cap and text clamp live.

- A `Listener` does not join the gesture arena, so it steals nothing from the bar. A tap still switches tabs. A press-and-slide still drags the droplet.
- **Hold still for half a second.** You feel a firm tick, firmer than the light ticks the bar gives as the droplet crosses tabs. When you let go, the page refreshes.
- **Move your finger more than a small distance (18 dp) at any point, and the hold is cancelled.** The droplet drag behaves exactly as it does today.
- **It fires when you let go, not at the tick.** That is the one way to keep "hold, then slide to another tab" working. The page that refreshes is the tab you let go on. The bar's own tap has already opened that tab by then.
- Only the first finger counts. A quick tap never refreshes.

**What "refresh" means on each tab: exactly what pulling down does today, with the same spinner.**

| Tab | Refresh |
|---|---|
| Home | `fetchData(force: true)` + notifications, as the pull does |
| Explore | `_fetchPlaces(force: true)`, as the list's pull does. The spinner shows at the top of the list sheet |
| Connect, Chats | `refresh()`, as the pull does |
| Connect, Discover | `_fetch()`: a fresh deck, the same as opening Connect for the first time. Cards you have already swiped stay gone, because the server leaves them out |
| Profile | `_loadUserData`, as the pull does |
| Profile (guest sign-in screen), Connect (guest, under 18, or no traveller card yet) | Nothing |

When Connect is locked, Chats reloads exactly as its pull does, and the previews still say "Locked". This is the same reload the lock opening triggers.

Each page gets the request through one shared `TabRefresh` notifier (a tab index plus a counter). A page with a pull-to-refresh calls its `RefreshIndicator`'s `show()` through a `GlobalKey`, so the spinner and the loading are the pull's own. If the indicator is not on screen (for example, Home is still loading), the page calls the same loader directly.

**Rejected alternatives**
- Adding `onLongPress` to the bar: this edits the locked widget.
- A `LongPressGestureRecognizer` around the bar: it would win the arena after half a second and stop "hold, then slide".
- Firing at the tick: you would not yet know which tab the finger ends on.

## Scope

**In:** the hold gesture, a refresh hook on the four tabs, and tests.

**Out:**
- Any change to the bar's look or code.
- A screen-reader action. The locked bar owns its tabs' semantics, and pull-to-refresh is still there.
- Saved spots and the trip overlay. A hold closes them, as a tap does, and refreshes the tab underneath.

## Touched surfaces

flutter_app only:
- `lib/main.dart`: the bar's call site, plus `TabRefresh` passed to the tabs.
- `lib/widgets/hold_to_refresh.dart` (new).
- `lib/services/tab_refresh.dart` (new).
- `home_page.dart`, `explore_page.dart`, `connect_page.dart`, `profile_page.dart`: listen for the request and show their spinner.

## Data & API changes

None. No new endpoint, no backend change.

## Risks & unknowns

- **Discover:** a refresh re-deals the deck, so a card you were reading may move.
- **Branch:** this branches from `perf/explore-smooth`, not main, because both change `explore_page.dart`. The two will ship in the same build.
- **Phone check:** this needs checking on the OnePlus, which uses the side-by-side test copy as before.

## Outcome (2026-12-05)

- **Built as designed.** The bar's hash test (`nav_bar_lock_test`) still passes.
- **Tests:** `test/hold_to_refresh_test.dart` has 20 tests.
  - The detector: tap, still hold, wobble, drag, cancel, and a second finger.
  - The ordering after the bar's own tap.
  - That a hold-then-slide is still the droplet drag.
  - The wiring of all four pages.
  - Home end to end: the pull's spinner, a forced fetch, and the failure card.
- **The tests were written after the code, not first.** To prove they test it, two deliberately broken versions of the detector were run. Firing before the bar's tap failed 1 test. Never disarming on movement failed 4.

## Checked on the OnePlus (2026-12-05)

This used a signed-out profile build, installed as the side-by-side "GoYo speed test" copy. The Play app was not touched.

- **A quick tap on Explore:** the tab switched and nothing refreshed.
- **Holding Explore while on Explore:** the refresh fired. About 0.25 s after letting go, the pull's spinner showed over the list sheet, then finished.
- **Holding Home while on Explore:** Home opened and refreshed, with the pull's spinner at the top.
- **Holding Home for 0.9 s, then sliding to Explore:** the droplet followed the finger, Explore opened, and nothing refreshed.

**Not checked on the phone:**
- Profile and Connect. The signed-out copy shows their guest screens. The widget and source tests cover them.
- The firm tick. You can't feel it over adb. A widget test covers it.

This phone has no `screenrecord`. A loop of raw `screencap` calls in the background caught the spinner.
