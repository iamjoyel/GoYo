# Explore clusters: review

Branch `feat/explore-clusters`, stacked on `feat/explore-globe` (6bb57e3), 2026-12-07. Not pushed.

## Result

- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: **2,055 passed, 0 failed.** The baseline at 6bb57e3 was 1,975 passed; the 80
  new tests are the only difference.
- `/code-review high` over `6bb57e3..HEAD`: 3 important findings, all fixed; 2 nits, one fixed,
  one deferred (below).
- On the OnePlus Nord (90 Hz, an 11.1 ms frame budget), panning at 10,000 places went from
  97 ms to 4 ms raster p50, and from every frame over budget to 6 of 148.
- **iOS: not verified.** Nothing here was run on an iPhone or iPad; that needs a Codemagic run,
  which needs the owner's yes.

## The owner's twelve points

| # | Asked for | Where it stands |
|---|---|---|
| 1 | Numbered circular clusters zoomed out | `ClusterBubble`, painted by `paintClusterBubble`; labels "12", "1.2k", "12k" |
| 2 | City and area clusters at regional zoom | One level per whole zoom, 4 to 18, 80 px radius, densest seed first, so a cluster sits on its busiest place |
| 3 | Individual places revealed as you zoom | Each level splits what the one below gathered; a single place is its pin from the level where it stands alone |
| 4 | A cluster tap zooms smoothly into its area | `clusterFlightTarget` frames the cluster's bounds in the padded view, never short of the zoom where it splits, through the map's eased `_mapGoOn` (a finger stops it; reduced motion jumps) |
| 5 | No overlapping markers at the top zoom | Places within 54 px at zoom 18 (about 19 m) become one stack pin with a count; its tap lists them in an `ActionPopover` |
| 6 | Icons, categories, tap actions, place sheets kept | Pins are the same `_MapPin` (saved, pending, photo from zoom 9); a pin tap opens the same sheet; filters fade, as before |
| 7 | Every UK place, every category | The index takes every drawable place; nothing is filtered by category |
| 8 | Efficient markers, few rebuilds | Markers are chosen again only at a new level or after a pan past an eighth of the view; a pan within a level keeps the same list (tested at 10k) |
| 9 | Cached clustering | Built once per list and filter set; above 2,000 places on another isolate, so the UI thread never waits |
| 10 | Bad and near-identical coordinates | Non-finite, out-of-range and (0, 0) are skipped; a repeated id keeps its first row; same-point places stack |
| 11 | Tiles, styling, globe unchanged | Tiles and map style untouched; the globe draws the map's own floor-level clusters, so the hand-over at zoom 4 still can't be seen |
| 12 | No images or descriptions for markers | Markers read id, point, saved, pending and the stored photo path only; photos only from zoom 9, as before |

## Code review (`/code-review high`, `6bb57e3..HEAD`)

| Severity | Finding | Outcome |
|---|---|---|
| Important | Above 2,000 places a cluster build landing from the isolate rebuilt only the map's marker layer; the globe reads its pins in the page's build, so it kept the old filters, or showed nothing on a cold start | Fixed in 167d59e: a landing builds the page while the globe is up. Pinned by a wiring test |
| Important | A bubble is drawn at its seed, but its places can lie up to twice the radius from it. The markers were chosen for the view plus a quarter screen, less than that on a phone's width, so a place near the side could have no marker | Fixed in 167d59e: the margin is at least that reach. Widget test on a phone-sized screen, red before |
| Important | At zoom 18 places stacked only within 46 px, a pin's width; a pin is 54 px tall, so two places 47–53 px apart north–south overlapped | Fixed in 8647440: stack within 54 px. Engine test, red before |
| Nit | Each search keystroke rebuilds both indexes on the UI thread (up to 2,000 places) | **Deferred.** Not measured on the phone. Production has 1,046 places. Measure a keystroke frame before raising the place count much; the fix is a lower `offThreadAbove` or a debounced search key |
| Nit | The "a save builds no index" test inferred it from the markers list only | Fixed in 167d59e: a `@visibleForTesting` getter for the pair |

Each task also had a stage A review (a separate reviewer against the task text) and my own stage B
read. All passed, some with notes; the notes either became changes in the same task or are below.

## On the phone

OnePlus Nord (serial 0ae32350), 90 Hz. Two profile builds of a throwaway bench entry, never
committed: base at 6bb57e3, new at 167d59e. Each run: a cold start that loads 1k, 5k or 10k
synthetic UK places, 5 swipes, 3 taps on "Zoom in", 3 on "Zoom out", then (new only) 3 bubble taps
found by their screen-reader label. Frame times come from Flutter's `FrameTiming` (build and raster
per frame), memory from `dumpsys meminfo` after the run.

The base build drew far fewer frames in the same gestures because each one took so long; the new
build drew two to four times as many.

**1,000 places**

| Phase | Raster p50 (ms) | Raster p95 (ms) | Build p95 (ms) | Frames over 11.1 ms |
|---|---|---|---|---|
| Load | 33.9 → 8.1 | 41.1 → 29.5 | 25.6 → 21.7 | 19 of 19 → 7 of 27 |
| Pan | 38.1 → 4.7 | 80.1 → 10.6 | 22.6 → 1.8 | 68 of 68 → 6 of 149 |
| Zoom in | 15.5 → 7.3 | 33.5 → 14.8 | 19.6 → 9.0 | 38 of 58 → 9 of 57 |
| Zoom out | 17.4 → 8.8 | 39.2 → 11.2 | 35.2 → 8.9 | 32 of 37 → 7 of 56 |
| Bubble taps | — → 7.2 | — → 10.0 | — → 8.4 | — → 5 of 103 |
| Memory after the run | graphics 123 → 147 MB | total PSS 290 → 324 MB | | |

**5,000 places**

| Phase | Raster p50 (ms) | Raster p95 (ms) | Build p95 (ms) | Frames over 11.1 ms |
|---|---|---|---|---|
| Load | 70.7 → 8.1 | 191.2 → 23.2 | 180.2 → 17.3 | 7 of 7 → 8 of 27 |
| Pan | 78.0 → 5.2 | 119.8 → 14.3 | 43.6 → 1.8 | 40 of 40 → 12 of 148 |
| Zoom in | 23.5 → 7.9 | 65.7 → 12.8 | 36.0 → 4.5 | 44 of 46 → 5 of 59 |
| Zoom out | 38.4 → 9.0 | 102.0 → 12.0 | 113.2 → 4.9 | 22 of 22 → 6 of 60 |
| Bubble taps | — → 8.0 | — → 13.9 | — → 8.7 | — → 8 of 87 |
| Memory after the run | graphics 140 → 138 MB | total PSS 330 → 312 MB | | |

**10,000 places**

| Phase | Raster p50 (ms) | Raster p95 (ms) | Build p95 (ms) | Frames over 11.1 ms |
|---|---|---|---|---|
| Load | 84.8 → 7.4 | 173.8 → 31.0 | 213.4 → 17.5 | 11 of 11 → 11 of 24 |
| Pan | 97.2 → 4.2 | 143.7 → 10.2 | 64.3 → 1.7 | 36 of 36 → 6 of 148 |
| Zoom in | 38.2 → 7.2 | 86.3 → 13.8 | 47.0 → 10.0 | 36 of 36 → 8 of 58 |
| Zoom out | 68.1 → 7.9 | 132.0 → 10.7 | 88.0 → 9.7 | 18 of 18 → 5 of 57 |
| Bubble taps | — → 7.1 | — → 10.4 | — → 9.1 | — → 6 of 97 |
| Memory after the run | graphics 145 → 133 MB | total PSS 348 → 324 MB | | |

Notes on the numbers:
- The 1k row is a second run. The first run after installing the build loaded at 16.7 ms raster
  p50, with 21 of 23 frames over budget; the re-run loaded at 8.1 ms. The first launch after an
  install does one-off work, so the re-run is the one shown.
- **1k graphics memory is higher than base (147 against 123 MB) and not explained.** It read 147 on
  both runs of the final build, and 117 on the branch's earlier build (6f1d6a7, before the review
  fixes). At 5k and 10k the final build uses less than base. Worth one more look on the phone
  before release; tile caching between runs is the likeliest cause, not established.
- The frames still over budget are mostly the level changes during zoom, where a new set of
  markers is built and laid out.
- **Not measured:** pinch zoom (it needs a person's fingers), typing in search (see the deferred
  nit), and real production places (the bench uses synthetic ones, some of which sit in the sea).

## Changes from the plan

- **Frame data** came from Flutter's `FrameTiming` in the bench entry rather than SurfaceFlinger
  latency and `getevent`. It gives build and raster per frame, which is what this change moves.
- **Zoom** used Explore's "Zoom in" and "Zoom out" buttons, not double taps: a double tap lands on a
  pin and opens its sheet.
- **Task 17 (split markers fade in) was dropped.** The frames still over budget are the level
  changes during zoom, and a fade would add per-marker layers to exactly those frames.
- **The globe's floor rule** is pinned by source tests in `explore_globe_wiring_test`, as the plan
  asked. A widget test can't raise the globe without its controller's own state.

## Known behaviour, not bugs

- A cluster is drawn at its seed, its busiest place, not at the average of its places. That is
  what keeps markers from overlapping. Near the edge of the screen the query now reaches far
  enough that every place on screen has a marker (tested).
- Places on one point never come apart; their stack lists them by name.
- Above 2,000 places the first clusters take a moment to land, from another isolate; until then
  the map shows none, and after a filter change it shows the old ones briefly.
- 80 px may feel coarse at zoom 6 (the design's open question). It is one constant.

## Device state

The OnePlus's `com.goyonders.goyo.nearbydev` test build (versionCode 2055, the globe session's) was
replaced by the bench builds, now at 3058. Its data was kept (`install -r`). The Play app is
untouched.
