# Explore: every place as its own marker from zoom 12

(The plan that was in this file, the Terms refresh, is done: iamjoyel/GoYo#143, merged.)

## Context

**The request:** past the city-wide view, numbered clusters turn into individual markers for **all** GoYo places in the visible map area, with none hidden or limited. Zooming back out groups them again. It needs smooth transitions, accurate counts and good performance.

**What the app does today (1.0.5 build 57, checked on the OnePlus):**
- Clusters open one zoom level at a time, and nearby places stay grouped all the way to zoom 18. Even at 18, places within about 19 m share one pin with a count.
- The counts are right: the bubbles on the opening view added up to 3,646 of the 3,647 live places, and the last one was off screen.
- Only zooms 6 to 10 were seen on the phone. The city-level figures below are worked out from the live places list.

**The owner's choices (2026-12-23):**
- Clusters open at **zoom 12**, about 9 km across the phone. Zoom 11, a whole city, stays clustered.
- Markers are **full-size photo pins** straight away, at their true positions, even where they overlap.

**What that means on screen,** from today's live data:

| In one phone view | London | Birmingham | Oxford | Edinburgh | York |
|---|---|---|---|---|---|
| Zoom 12: pins (touching another) | 65 (51) | 76 (69) | 40 (34) | 43 (39) | 23 (22) |
| Zoom 14 | 19 (6) | 34 (28) | 32 (26) | 30 (20) | 20 (16) |
| Zoom 16 | 3 (0) | 7 (0) | 20 (3) | 11 (4) | 13 (0) |

The busiest view anywhere at zoom 12 holds 77 pins. No two live places share the same coordinates.

## What changes

### 1. Clusters stop at zoom 11 (`lib/services/place_clusters.dart`)
- New constant `kClusterReveal = 12`. Levels 12 to 18 share one list holding every place as a single, so nothing is grouped there and no place can be left out. This also makes the index cheaper to build.
- Levels 11 down to 4 gather as now, with the same 80 px radius and the same no-overlap guarantee for bubbles.
- A cluster's `splitZoom` is never above 12, so tapping any bubble always reaches the individual pins.
- Removed: the zoom-18 stack (`kClusterStackRadius`, `isStack`, `_stackMarker`, `_StackCount`), which grouped places.
- The globe reads level 4 of the same index, so the map and globe still match where they swap.

### 2. No flicker at the boundary (`lib/explore_page.dart`, `_onCameraChanged`)
- Pins open at zoom 12.0 and regroup below 11.8. A pinch hovering around 12 doesn't flip back and forth.
- From 12 to 18 the markers count as one level, so zooming in keeps the same pins and their loaded photos.

### 3. Smooth transition
- **Zooming in:** each pin moves out from its bubble's position to its own place as it fades in, over 320 ms (`GoYoMotion.settle`), with no bounce.
- **Zooming out:** the same path in reverse, back into the numbered bubble.
- It can be interrupted: reversing the pinch midway continues from where the pins are.
- With reduced motion on, it's a short fade with no movement.
- One shared animation drives it, with one fade per layer rather than one per pin.
- **If it drops frames on the phone,** I'll fall back to the plain fade and tell you. An earlier per-marker fade was dropped for this reason.

### 4. Overlapping pins stay reachable
- Pins further south are drawn in front, so the pointed tips stay visible. Saved places are drawn above the rest.
- A tap where only one pin sits opens that place, as now.
- A tap where several pin heads overlap opens the existing `ActionPopover` list ("3 spots here"), and each row opens its place. This reuses `_showStack`.
- With a filter on, the list offers the matching places first, and faded ones only when no matching pin is under the finger.

### 5. Performance
- Only pins in view plus the existing margin are built. Off-screen ones are ready before they scroll in, and are not counted as hidden.
- Pin photos are decoded at 128 px instead of 320 px. The pin head is 38 px wide, so it looks the same and uses about a sixth of the memory. `PlaceImage.decodeWidth` is extended to thumbnails; what is stored on disk doesn't change.
- Places faded by a filter are drawn as one faded layer instead of one per pin.

### Not changing
The backend, the places endpoint, the bubbles' look, the globe, the map tiles, the place sheet, and clustering at zoom 11 and below.

## How it will be built

Following /dev-workflow, in a new worktree `.worktrees/reveal-pins` on `feat/explore-reveal-pins`, from main 7afb595. Design, plan and review notes go in `.claude/workflow/explore-reveal-pins/`. The apple-design skill applies to the transition. Edits are surgical, with no `dart format` on existing files.

1. Baseline: `flutter analyze` and the full test suite.
2. Engine change, tests first.
3. Explore: boundary, marker choice, drawing order, overlap taps, tests first.
4. Transition, then the photo and faded-layer changes.
5. `/code-review high`, then update `CODEBASE_MAP.md` and the memory notes. The Play status note also needs correcting: 57 is now installed from Play.

**Tests to add:**
- At every level from 12 to 18, each valid place appears exactly once, at 1k, 5k and 10k places, including identical and 1 m apart coordinates.
- At every level below 12, the bubble counts plus singles equal the number of valid places.
- On a phone-sized map at zoom 12, every place in view has a pin and there are no bubbles.
- Zoom 11.9 keeps pins when coming from 12, and shows bubbles when coming from 11. Below 11.8 it regroups.
- Overlap taps list every pin under the finger, and a lone pin opens its sheet.
- Reversing mid-transition ends in the right state, and reduced motion has no movement.

**Tests to rewrite:** those that pin the old stack behaviour, in `place_clusters_test.dart` and the "spots on one point are a stack" group in `explore_clusters_test.dart`.

## Checking it on the phone

- I'll use the side-by-side test app (`.nearbydev`), signed out, so nothing touches your account or the Play app.
- **Why that matters:** while looking at the live app for this plan, my scripted taps saved Salisbury Crags and Fleetwith Pike by accident. I unsaved both and confirmed it. The test app avoids that risk.
- Real live places: London, Birmingham and Oxford at zooms 11, 12, 14 and 16, compared with the table above. Then back out, checking the counts add up.
- Frame times with 3,647 real places and 10,000 synthetic ones, for panning, crossing zoom 12 both ways, and bubble taps. Target: no worse than build 57's clusters when panning (about 4 to 5 ms per frame), and the transition mostly inside the phone's 11.1 ms frame budget.
- Graphics memory before and after.
- The phone was at 2% battery and charging, so this needs it charged and plugged in.
- **Not covered:** a real two-finger pinch, which needs your hand, and iOS, which needs a Codemagic run with your yes.

## Shipping

I'll stop after the checks and show you screenshots. Pushing, opening a PR, merging and building the next release each wait for your yes. This is an app-only change, so travellers get it with the next build (58 or later).

## Changed while building (2026-12-23)

Measured on the OnePlus, the transition in section 3 was too slow, and its
fallback, a plain cross-fade, needed the same full-screen layer. So instead:
- **Pins are pictures** (`lib/widgets/pin_picture.dart`): one shared picture of
  the frame, and the photo painted on it. Two draws a pin, and it fades by its
  paint. This replaces section 5's 128 px decode and its single faded layer;
  `PlaceImage` is unchanged. Photos decode at 200 px.
- **Bubbles shrink away** as the pins come out, rather than fade. With reduced
  motion they still only fade.
- **Pins are built over the first three frames** of the change, not all at once.

## Moved to zoom 11 (2026-12-23)

The owner tried zoom 12 on the phone and asked for the pins sooner, so everything above that
says 12 is now **11** (about 18 km across a phone, a whole city), and 11.8 is **10.8**. Only
the two constants changed. From 3,769 live places, one phone view at zoom 11 holds (touching
another): London 99 (89), Birmingham 84 (74), Oxford 53 (42), Edinburgh 53 (41), York 25 (22).
The busiest view anywhere holds 105 pins; at 12 it was 77.

## A tap on a pile zooms in (2026-12-23)

The owner asked for the "3 spots here" list of section 4 to go. A tap where pin heads overlap
now flies the map in with the bubble's own move (`pileFlightTarget`): far enough that the
closest two stand a pin's width apart, at least one whole zoom, and never so far that the pile
leaves the view. At zoom 18 there is no further in to go, so there the pin touched opens.
