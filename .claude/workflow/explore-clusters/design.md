# Explore map clustering — design

Status: **APPROVED by the owner 2026-12-07** ("Approve all four": D1–D4 as recommended).
Written 2026-12-07 against main f371452 and feat/explore-globe bf6fe1e.

## Decisions the owner needs to make

| # | Question | Recommended | Alternative |
|---|---|---|---|
| D1 | Which branch to build on | **On top of `feat/explore-globe`** (new branch `feat/explore-clusters` from bf6fe1e; the globe branch itself is not touched) | On `main`, staying clear of the globe's files |
| D2 | Clustering engine | **Our own, in `lib/services/place_clusters.dart`** (no new package) | The `supercluster` 3.2.0 package (pure Dart, compatible) |
| D3 | Places a filter hides | **Faded clusters underneath**, as today's dimmed pins | Hidden from the map while a filter is on |
| D4 | Places that sit on the same spot at full zoom | **One pin with a count; tap lists them in a popover** | Fanned out in a ring around the spot |

Why each is recommended is under Approach. `flutter_map_supercluster` (the package the request
names) cannot be used: its last release, 4.3.0 of July 2023, requires `flutter_map ^5.0.0`, and
the app is on flutter_map 8.3.0.

## Problem

Explore draws one 46 × 54 pin per place. The production list has 1,046 places, every one with a
valid coordinate. At Explore's opening zoom (6), England fits in about 264 × 456 px of screen.
So the opening view is a heap of overlapping pins that can't be told apart or reliably tapped.
On top of that, `topmostPins` silently leaves out any pin within 10 px of a same-looking one.
Zoomed out, nothing says how many places a spot of map holds.

The cost grows with the list. Each visible place is a widget, and above zoom 9 each one also
decodes a photo. At 5,000 or 10,000 places that work and the overlap both get proportionally
worse.

## Approach

### 1. The engine: one index of places per zoom level

`lib/services/place_clusters.dart` is pure Dart: no Flutter widgets, no flutter_map and no
network. Places reach it as `(id, lat, lon)` only. It is the same method as Mapbox's
supercluster:

1. **Project.** Each place is projected to Web Mercator, the projection the map itself uses
   (`Epsg3857`).
2. **Stack level (zoom 18, the map's max).** Places whose pins would overlap at full zoom
   gather into one *stack*. That means places closer than `kStackRadius` = 46 px, about 16 m in
   the UK.
3. **Cluster levels (zoom 17 down to the floor).** At each level, the nodes of the level above
   that fall within `kClusterRadius` = 80 px of a seed merge into one cluster. That radius is
   Leaflet's default.
4. **Seed order.** Seeds are taken densest first: the most neighbours, ties broken by place id.
   A city's cluster therefore sits on the city, not on whichever spot came first in the list.
   The order is fixed, so the same places in any input order give the same clusters.
5. **Position.** A cluster is drawn at its seed. Seeds at one level are, by construction, at
   least the radius apart, which gives a guarantee (tested) that **no two markers on screen
   overlap, at any zoom**:
   - at 80 px, a 52 px bubble directly above a pin's point still clears the pin's 38 px head;
   - at zoom 18, 46 px keeps two pin heads apart.
6. **What each node holds.** Its place ids, its count, the bounds of its places, and the level
   at which it splits. A tap needs the split level.
7. **Queries.** Each level keeps a hash grid with cells one radius wide. A viewport query reads
   only the cells on screen, so its cost follows what is on screen, not the size of the list.
   About 100 cells on a phone, at every zoom.

Levels run from the map's floor (4) to 18. On D1's recommended branch they run down to 0 as
well, so the globe can use them.

Measured with a scratch Python model of exactly this rule on the real 1,046 coordinates, here is
the number of markers in the **whole** of the UK at each zoom. A screen shows a fraction of
these.

| zoom | 4 | 5 | 6 (opening) | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| markers | 1 | 3 | 6 | 11 | 22 | 61 | 165 | 299 | 478 | 607 | 729 | 854 | 956 | 1,014 | 1,046 |
| of which clusters | 1 | 2 | 5 | 10 | 20 | 56 | 120 | 165 | 161 | 134 | 116 | 107 | 61 | 25 | 0 |

So:
- **Requirement 1:** zooms 4–7 are a handful of numbered bubbles.
- **Requirement 2:** zooms 8–11 are city and area clusters.
- **Requirement 3:** single places take over from zoom 12, and by 16 nearly every place stands
  alone.
- **Requirement 5:** at 18 every place is its own pin. The real data has no two places within
  15 m (closest pairs: 18 within 50 m), so it has no stacks today.

The same model on synthetic UK sets keeps about 20 markers in a phone's view at zoom 6, and at
most about 60 at any zoom, for 1k, 5k and 10k alike.

**Why our own engine (D2).** The algorithm is about 200 lines, and the parts GoYo needs around
it would have to be written with either engine:
- the stack rule;
- the split by filter;
- the expansion zoom on tap;
- the globe hand-over.

Writing our own also means:
- the globe can share one implementation;
- tests can pin exact guarantees, such as no place missing or doubled at any zoom, and no
  overlap;
- the app gets no new dependencies. `supercluster` 3.2.0 would add `rbush`, `kdbush` and
  `freezed_annotation`, all new to the app; `uuid` is already in the lock at 4.5.3.

Its own trade-off is that we own the bugs. The invariant tests below exist for that.

Rejected:
- `flutter_map_supercluster`: needs flutter_map 5.
- `flutter_map_marker_cluster` 8.2.2: compatible, but it is fed one `Marker` widget per place (10,000 widgets at 10k), keeps its index inside the layer where the globe can't reach it, and brings `flutter_map_marker_popup` with it.

### 2. The map layer

The marker layer in `explore_page.dart` asks the index for the current level and a viewport
padded by a quarter screen, the same padding as today. It then draws:

**Clusters: a numbered bubble** (`lib/widgets/cluster_bubble.dart`).
- A navy (`GoYo.abyss`) disc with a 2.5 px white ring and the pin's own drop shadow, so it reads
  as the same family as the pins.
- A white count. The disc is 36, 42, 48 or 52 px across for 2–9, 10–99, 100–999 and 1,000+.
  Counts from 1,000 read "1.2k".
- A cluster holding a saved spot carries a small teal bookmark dot on its shoulder.
- Painted by a function both the map and the globe can call, so the two draw the same pixels.
- Semantics label: "N spots, zoom in".
- On press it scales to 0.94 at once, like the soft components. That is the feedback on
  pointer-down.

**Single places: today's `_MapPin`, unchanged** (requirement 6).
- The photo head from zoom 9, the teal bookmark when saved, brass when pending, faded when
  filtered out.
- The same `onTap` and `onLongPress` open `showPlaceSheet`, so place-detail navigation is
  untouched.

**Stacks (D4):** the lead place's pin with a count badge, where the lead is saved, then pending,
then plain. A tap opens an `ActionPopover` that lists the spots by name, and each row opens that
spot's sheet. Every place is still reachable and nothing overlaps. Fanning pins out in a ring
was the alternative. It breaks down past about 6 places and can collide with neighbouring pins.

### 3. Tapping a cluster (requirement 4)

The camera flies to frame the cluster's places:
- it uses fit-all's padding, so it stays clear of the search bar and the list;
- it zooms in at least to the level where the cluster splits, so the tap always reveals more;
- the zoom is capped at 18.

The flight:
- 400 ms (`GoYoMotion.momentum`), eased out with no overshoot, which is the critically damped
  feel of the apple-design skill;
- interruptible: a finger on the map stops it where it is, since the camera is always live;
- a jump instead under reduced motion;
- each step goes through `moveSafe`.

Clusters split level by level as the flight passes each zoom, so the reveal is progressive. A
cluster that can't split before 18 is a stack, and a tap on it opens its list straight away.

On D1's branch the flight reuses the globe branch's existing map tween (`_mapTween` /
`_mapGoing`). On main it is a small `AnimationController`, and the page moves to
`TickerProviderStateMixin`, as the globe branch already has.

### 4. Rebuilds and caching (requirements 8 and 9)

- **The index** is rebuilt only when the place list or the set of matching places changes. A
  content signature decides that, not list identity.
  - Saving, unsaving and pending status only change looks, so they redraw and never rebuild.
  - A pan or zoom never rebuilds.
- **The marker list** is chosen again only when the whole-number zoom level changes, or when the
  view leaves the padded window (`pinsNeedRefresh`, kept). Today it is re-chosen every 0.2 of
  zoom.
  - Between those moments the same `Marker` objects are handed back, so flutter_map only
    repositions them. `_onCameraChanged` keeps its no-`setState` rule, which is tested.
- Markers are keyed by node id, so a kept marker keeps its element and its decoded photo.
- Count labels are laid out once per distinct count.
- **Big lists build off the UI thread.** Above a threshold measured on the OnePlus (expected
  around 2,000 places), the build runs in `Isolate.run`.
  - The map keeps showing the previous markers until the new index is ready (degrade, never
    blank).
  - A generation number drops a result that a newer change has already overtaken. Typing in
    search changes the matching set on every key.

### 5. Filters (D3)

Matching and non-matching places go into two indexes. Matching places cluster and count as
normal. The rest form their own clusters, drawn underneath at today's 0.3 opacity, so a count
on a bright bubble always means "spots that match". With no filter there is one index.

Hiding non-matching places outright would be simpler and less busy. But it would remove the
context today's dimming deliberately keeps, so it is the owner's call.

### 6. Validation (requirement 10)

The index:
- takes only places with `hasValidLocation`, the model's existing rule (finite, in range, not
  0/0);
- clamps latitude to Mercator's ±85.05°, so a valid far-north place is drawn at the map's edge
  rather than lost;
- keeps the first of any repeated place id, so a doubled row can't make a doubled marker;
- reports how many it skipped in a debug log only, with no new telemetry.

Identical and near-identical coordinates become stacks at 18 and clusters below, as above.

### 7. What markers load (requirement 12)

- The index holds ids and coordinates only.
- Bubbles and stacks draw no photo.
- Single pins load today's 38 px thumbnail from zoom 9, as now, and only for the places actually
  drawn. Today it was every unhidden place on screen, so clustering cuts photo decodes at
  regional zooms.
- No description is read for a marker.
- The places endpoint is not changed: it carries descriptions on purpose, for offline reading.

### 8. The globe (requirement 11, D1)

On `feat/explore-globe`, the globe takes over below zoom 4. From 4 to 3 it draws "the map's own
pins, unchanged", so the swap can't be seen. With clusters, the map at zoom 4 shows a few
bubbles. So on D1's recommended branch:
- the globe draws the index's floor-level clusters with the same bubble painter, so the swap
  still can't be seen;
- below zoom 3 its existing merge gathers bubbles into bigger ones, summing their counts. It no
  longer draws pins with a teal count badge, because the owner asked for numbered circles.

Everything else on the globe is untouched: the curl, flights, tiles, the credit, and the
pinch-past-floor. A cluster tap on the globe keeps using `_flyToCluster`. The tiles and the
map's styling are untouched on both branches.

If the build happens on main instead (D1 alternative):
- the globe's later merge conflicts with this change in `_visiblePlaces`, `_onCameraChanged`
  and the marker layer;
- the floor swap jumps from a few bubbles to hundreds of pins until `earth_pins.dart` is
  reworked then;
- in exchange, this change ships without waiting for the globe.

## Scope

**In scope:**
- the cluster engine;
- the Explore marker layer;
- cluster bubbles;
- cluster-tap flights;
- stack popovers;
- the filter split;
- validation;
- (D1) the globe's floor hand-over;
- tests;
- a throwaway on-phone benchmark entry, deleted before commit.
- Polish, droppable: markers that appear when a cluster splits fade in over 200 ms with one
  shared ticker, off under reduced motion.

**Out of scope:**
- any backend, endpoint, migration or package change (on the recommended D2);
- slimming the places list;
- clustering on the itinerary, trailhead or route maps, which each have a few markers;
- long-press on a cluster to list its spots (a possible follow-up);
- category icons in pins (pins have none today);
- bubbles sliding out of their parent as they split;
- the map's attribution placement (the owner chose on 2026-12-07 to leave it).

## Touched surfaces

flutter_app only.

- `lib/services/place_clusters.dart` (new): the engine.
- `lib/widgets/cluster_bubble.dart` (new): the bubble widget and the shared painter.
- `lib/explore_page.dart`:
  - `_pinView`, `_onCameraChanged` (level-based), `_visiblePlaces` → index query;
  - the MarkerLayer builder;
  - cluster-tap flight, stack popover, index rebuild hook in `_applyPlaces` and on filter
    changes;
  - on main also the ticker mixin.
- `topmostPins` stops being used by the map:
  - on main it and its test group in `explore_smooth_test.dart` are deleted as dead code;
  - on the globe branch it stays in `pin_overlap.dart` for the globe.
- (D1) `lib/widgets/earth_pins.dart` and `_globePins()` in `explore_page.dart`: floor clusters.
- Tests:
  - `test/place_clusters_test.dart` (engine);
  - `test/explore_clusters_test.dart` (layer, taps, flights, popover, rebuild counts);
  - (D1) an `earth_pins_test.dart` case for the floor hand-over.

## Data & API changes

None: no model field, no endpoint, no migration, no new package (on D2's recommendation).

## Tests and measurement

**Engine tests.** These run on seeded synthetic UK sets of 1,000, 5,000 and 10,000 places
(dense towns plus open country), and on hand-made edge cases.

At every level from the floor to 18:
- **No place missing or doubled.** Every valid place appears in exactly one node, and the counts
  sum to the number of valid places.
- **No overlap.** Displayed markers are at least the radius apart.
- **Viewport queries are exact.** A query returns exactly what filtering the whole level would.
- **Splits.** A cluster's expansion level really shows two or more nodes.
- **Deterministic.** Shuffled input gives the same clusters.

Edge cases:
- 100 places on one point make one bubble down to the floor and one stack listing all 100;
- 1 m apart → a stack; 30 m apart → two pins at 18;
- NaN, infinity, out of range and 0/0 are skipped;
- latitude 89° is clamped and shown;
- a repeated id gives one marker.

Build and query times are printed for 1k, 5k and 10k. A loose bound catches only gross
regressions; the phone is the real gate.

**Widget tests.** A real `FlutterMap` with 10,000 places:
- bubbles only at zoom 6;
- every place in view as a pin at 18;
- a bubble tap flies and the cluster's places then show separately;
- a pin tap opens that place;
- a stack tap lists every member;
- panning within a level rebuilds no markers (a build counter).

**On the OnePlus** (0ae32350):
- **The build.** A profile build beside the Play app (`.nearbydev`), using a throwaway
  `-t lib/dev/` entry. It seeds Explore's cached place list with the 1k, 5k and 10k sets and
  points the API at an unreachable host, so nothing touches production.
- **Today's baseline.** The same sets on main's Explore.
- **What is measured.** SurfaceFlinger frame times, with touch logging, for pans (scripted
  swipes), zooms (double-tap and the buttons) and cluster-tap flights. Pinch needs two real
  fingers: measured only if the owner does it, otherwise reported as not measured.
- **Memory.** Graphics memory, read with `dumpsys meminfo` before and after.

**iOS.** Nothing here can run it. The change is pure Dart on widgets the app already ships, with
no platform code. It will be reported as **not verified** unless the owner says yes to a
Codemagic run.

## Risks & unknowns

- **The 10k build time on the phone.** The Python model takes 0.44 s. Dart AOT should be about
  20–50× faster, but that is unmeasured. The isolate path covers it either way.
- **80 px may feel coarse at zoom 6** (6 markers for the UK). It is one constant, and zooms 7–8
  already split to city level. It can be tuned on the phone before merge.
- **Stacking on the globe branch means this PR waits for the globe's.** If the globe is held
  back, the branch can be rebased onto main by dropping the hand-over task.
- **The globe branch's session is idle, but it may still add commits.** Rebasing onto a newer
  tip is expected.
- **A seed-placed cluster sits on one of its places, not at their average.** At low zoom that is
  the busiest spot of the group, which is usually what "the city" means, but it is a choice.
- **Pinch frame timings depend on the owner's hands.**
