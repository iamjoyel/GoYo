# Explore map clustering — plan

The design (D1–D4) was approved by the owner on 2026-12-07; see `design.md` beside this
file. This plan is phase 3 and **waits for the owner's approval** before any task runs.

## Where the work happens

- **Worktree:** `O:\GoYo App\.worktrees\explore-clusters`, on branch `feat/explore-clusters`.
  It was made from `feat/explore-globe` 6bb57e3, whose last commit is "1.0.5+56 for the globe's
  TestFlight build".
- **Commands:** every one runs in `flutter_app/` of that worktree.

## Baseline (phase 2), recorded 2026-12-07 at 6bb57e3

| Check | Result |
|---|---|
| `flutter pub get` | ok |
| `flutter analyze --no-fatal-infos` | **No issues found** (25.2 s) |
| `flutter test` | **1,975 passed, 0 failed** (2 min 53 s) |

Nothing fails before the change. Any failure after it is a regression.

## Conventions for every task (give these to each subagent)

**Editing files**
- Files are CRLF in the working tree (`core.autocrlf=true`). Edit existing files with the Edit
  tool only.
- **Never** use `sed -i`, PowerShell `Set-Content`, or `dart format` on an existing file. Keep
  diffs surgical.
- A new file may be formatted with `dart format <that file>`.

**Comments**
- Comments record *why*, in the surrounding voice: plain sentences, no bare "what" comments.
- Match the comment density of the file you are in.

**Style and the doctrine**
- Map art uses `// ignore: soft-depth -- map art: …` on any raw `BoxShadow`, as `_MapPin` does.
- Never invent a number.
- A failure degrades rather than throws, as `moveSafe` does.

**UI work**
- Invoke the `apple-design:apple-design` skill first.
- Use popovers (`ActionPopover`), never bottom sheets. Never touch the nav bar.

**What a task may not touch**
- Don't touch `.worktrees/explore-globe` or the branch `feat/explore-globe`.
- Commit nothing unless the task says to; the main session commits.

**Running tests**
- One file: `flutter test test/<file>_test.dart`.
- The suite: `flutter test`.
- Analyze: `flutter analyze --no-fatal-infos`, which must stay "No issues found".
- Tests that print timings use `// ignore: avoid_print`.

**Shared constants**
- `kClusterFloor = 4`: Explore's `minZoom`, which is `GlobeConfig.floorZoom`.
- `kClusterTop = 18`: Explore's `maxZoom`.
- `kClusterRadius = 80.0` px.
- `kClusterStackRadius = 46.0` px.
- `kClusterDimmedOpacity = 0.3`, today's dimmed pin.

---

## Engine — `lib/services/place_clusters.dart` (pure Dart: imports only `dart:math` and `dart:isolate`)

### Task 1 — Test fixtures and the engine's first red tests

**Files:**
- `test/cluster_fixtures.dart` (new; not a `_test` file, so it never runs by itself)
- `test/place_clusters_test.dart` (new)

**Change — `cluster_fixtures.dart`:** `List<ClusterPoint> ukPoints(int n, {int seed = 7})`.
- Make 60 seeded "towns" between lat 50.0–58.6 and lon −6.0–1.7.
- 60% of points fall near a town (Gaussian, sd 0.08° lat × 0.12° lon). The rest are uniform
  over the same box.
- Ids run 1..n.
- Also `List<Map<String, dynamic>> ukPlacesJson(int n, {int seed = 7})`, shaped like
  `/api/app/places` rows: `id`, `latitude`, `longitude`, `place_name: 'Spot <id>'`,
  `rating: 4.0`, `num_ratings: 1`, `categories: []`.

**Change — `place_clusters_test.dart` tests:**
1. For n in 1,000, 5,000 and 10,000, at every level from `kClusterFloor` to `kClusterTop`, the
   ids across `index.nodesAt(level)` are exactly the input ids: none missing, none twice. Each
   node's `count == ids.length`.
2. Skipped and clamped points:
   - NaN, ±infinity, |lat| > 90, |lon| > 180 and (0, 0) are left out, and `index.skipped`
     counts them.
   - A repeated id keeps its first point, and `skipped` counts it.
   - Lat 89.0 is kept, drawn at lat ≤ 85.0512.
3. `PlaceClusterIndex.levelFor`:
   - 3.2 → 4, 4.0 → 4, 6.99 → 6, 17.5 → 17, 18 → 18, 25 → 18;
   - NaN → 4.
4. Constants stay in step with the app:
   - `kClusterFloor == GlobeConfig.floorZoom`;
   - `lib/explore_page.dart` contains `maxZoom: 18.0` and `minZoom: GlobeConfig.floorZoom`.

**Verify:** `flutter test test/place_clusters_test.dart` fails to compile because
`place_clusters.dart` does not exist yet. Paste the error.

**Done when:** the tests exist and fail for that reason only.

### Task 2 — The index: levels, seeds, nodes (green for Task 1)

**Files:** `lib/services/place_clusters.dart` (new)

**Change:** the library doc says what it is: Mapbox's supercluster method, with a node drawn at
its seed so markers never overlap, and why it is our own (design D2). Then:

```dart
class ClusterPoint { const ClusterPoint(this.id, this.lat, this.lon); final int id; final double lat, lon; }

class ClusterNode {
  final int key;               // a place's id for a single place; negative, unique, for a group
  final double lat, lon;       // its seed's point (lat clamped to ±85.0511287798)
  final double x, y;           // Web Mercator in 0..1, as Epsg3857 at zoom 0 / 256
  final List<int> ids;         // its places' ids
  final int minId;             // the smallest id, for ordering
  final double south, west, north, east; // the bounds of its places
  final int splitZoom;         // first level showing it as 2+ nodes; kClusterTop + 1 for a single or a stack
  int get count => ids.length;
  bool get isSingle => ids.length == 1;
  bool get isStack => ids.length > 1 && splitZoom > kClusterTop;
}

class PlaceClusterIndex {
  static PlaceClusterIndex build(Iterable<ClusterPoint> points,
      {double radius = kClusterRadius, double stackRadius = kClusterStackRadius});
  final int skipped;
  int get placeCount;
  static int levelFor(double zoom);         // floor(zoom), clamped; NaN → kClusterFloor
  List<ClusterNode> nodesAt(int level);      // level clamped to [floor, top]
}
```

**Building the levels:**
- **Validate.** A point is kept only if it is finite, |lat| ≤ 90, |lon| ≤ 180 and not (0, 0) —
  the same rule as `_validCoords` in `place_model.dart` — and its id has not been seen yet.
- **Project.** `x = lon / 360 + 0.5`; `y = 0.5 − ln((1 + sin φ) / (1 − sin φ)) / (4π)`, using
  the clamped φ.
- **Go down the levels.** Level `kClusterTop` is built over the single places with
  `stackRadius`. Each level below it is built over the level above, with `radius`. At level z,
  r = radius ÷ (256 · 2^z) in unit coordinates.
- **Look up neighbours.** A hash grid with cells of size r, keyed `cx * 4194304 + cy`.
  Neighbours are the nodes within r, by Euclidean distance, in the 3 × 3 cells around a node.
- **Order the seeds.** Most neighbours first, ties broken by `minId` ascending.
- **Merge.** Take each node not yet used as a seed. It absorbs every unused neighbour.
  - If it absorbs none, the same object carries down to the next level.
  - Otherwise it becomes a new node at the seed's point:
    - ids = the seed's ids followed by the members' ids;
    - bounds = the union of their bounds;
    - `splitZoom` = z + 1;
    - key = the next negative number.
- Keep each level's node list.

**Verify:** `flutter test test/place_clusters_test.dart` passes.

**Done when:** all of Task 1's tests are green.

### Task 3 — Viewport queries

**Files:** `test/place_clusters_test.dart`, `lib/services/place_clusters.dart`

**Change:**
- **Red:** for 10,000 points and 50 seeded random boxes at random levels,
  `index.query(level, south:, west:, north:, east:)` returns the same set of keys as
  `nodesAt(level).where(point inside box)`, inclusive. Also check a box that covers the whole UK
  and a box with no places in it.
- **Green:** each level keeps a grid of its own nodes, with cells of that level's r. A query
  projects the box, walks the cells it covers, and filters each node by its lat/lon.
  - Boxes never cross the antimeridian: Explore's camera is contained.

**Verify:** the file passes. Paste the red run first.

**Done when:** queries match a full filter exactly.

### Task 4 — The guarantees

**Files:** `test/place_clusters_test.dart`, then `place_clusters.dart` only if a test exposes a
bug.

**Change:** add these tests and make them pass.
- **No overlap.** For 1k, 5k and 10k, at every level z below the top, any two nodes are at least
  r(z) apart. At the top they are at least the stack radius apart. Check with the grid, not every
  pair.
- **A split really splits.** For every non-stack group at level z, the nodes at `splitZoom` that
  hold its ids number 2 or more.
- **Same spot.**
  - 100 points at one coordinate make one node at every level, and `isStack` at 18 with all 100
    ids.
  - Two points 1 m apart make a stack.
  - Two points 30 m apart are two single nodes at 18 (at lat 52).
- **Order doesn't matter.** A shuffled input gives identical `(key-free)` nodes at every level:
  compare sorted ids and points.

**Verify:** the file passes.

**Done when:** all of these are green.

### Task 5 — Timings

**Files:** `test/place_clusters_test.dart`

**Change:**
- One test builds the 1k, 5k and 10k sets and runs 200 phone-sized queries on each, across
  levels.
- It prints `clusters <n>: build X ms, query p50 Y µs, p95 Z µs`.
- It asserts only gross bounds: build < 3 s and query p95 < 20 ms, so a slow CI machine does not
  flake.

**Verify:** run the file and paste the timing lines.

**Done when:** the timings are printed and recorded in the review later.

### Task 6 — `ClusterBuilder`: rebuild only on change, off the UI thread when big

**Files:** `lib/services/place_clusters.dart`, `test/place_clusters_test.dart`

**Change:**

```dart
class ClusterPair { const ClusterPair(this.match, this.rest); final PlaceClusterIndex match; final PlaceClusterIndex? rest; }
class ClusterBuilder {
  ClusterBuilder({required this.onReady, this.offThreadAbove = 2000});
  ClusterPair? get current;
  /// Rebuilds only when [key] differs (==) from the last one; [split] runs only then.
  void update(Object? key, (List<ClusterPoint>, List<ClusterPoint>) Function() split);
  void dispose();
}
```

- With ≤ `offThreadAbove` points in total, the build is synchronous and `current` is set before
  `update` returns. `onReady` is not called.
- Above it, the build runs in `Isolate.run`. `current` keeps the last pair until the new one
  lands, then `onReady()` fires.
- A generation number drops a result that a newer `update` has overtaken, and so does
  `dispose()`.
- An empty rest list gives `rest: null`.

**Tests:**
- the same key does nothing (`split` is not called again);
- a new key rebuilds;
- the sync path;
- the async path, using `tester.runAsync` with 3,000 points;
- a stale result is dropped: two quick updates, and only the second lands.

**Verify:** the file passes.

**Done when:** all the builder tests are green.

---

## Bubble — `lib/widgets/cluster_bubble.dart` (UI: apple-design skill first)

### Task 7 — Bubble tests (red)

**Files:** `test/cluster_bubble_test.dart` (new)

**Change — tests:**
- **`clusterLabel`:** 2 → "2", 999 → "999", 1000 → "1k", 1049 → "1k", 1234 → "1.2k",
  9949 → "9.9k", 10000 → "10k", 12500 → "12k".
- **`clusterDiameter`:** 2, 9 → 36; 10, 99 → 42; 100, 999 → 48; 1000+ → 52.
- **`ClusterBubble(count: 12, semanticLabel: '12 spots, zoom in', onTap: …)`:**
  - lays out in a `kClusterMarkerBox` (56) square;
  - has that semantics label, as a button;
  - a tap calls `onTap` with the tap's global position;
  - while pressed, a `Transform`/`AnimatedScale` shows a scale of 0.94, and 1.0 after release.
- **`dimmed: true`** paints at `kClusterDimmedOpacity`. Assert it through the painter's
  `opacity` field.
- **`paintClusterBubble`** onto a `PictureRecorder` canvas, sampled:
  - the centre pixel is white text or `GoYo.abyss`, never transparent;
  - a pixel at radius + 1 is the white ring.
  - With `saved: true`, a pixel at the shoulder is the accent colour.

**Verify:** `flutter test test/cluster_bubble_test.dart` fails to compile because the file is
missing.

**Done when:** red for that reason only.

### Task 8 — Bubble implementation (green)

**Files:** `lib/widgets/cluster_bubble.dart` (new)

**Change:**
- **Labels.** `clusterLabel` and `clusterDiameter` as tested. `const double kClusterMarkerBox = 56`.
  - `TextSpan clusterLabelSpan(int count)`: style `GoYoType.strongSmall.copyWith(color:
    Colors.white, fontFeatures: [FontFeature.tabularFigures()])`.
  - `TextScaler clusterLabelScaler(TextScaler s) => s.clamp(maxScaleFactor: 1.3)`.
- **`paintClusterBubble(Canvas c, Offset centre, int count, {TextPainter? label, bool saved = false, double opacity = 1})`**,
  painting in this order:
  - **shadow:** `BoxShadow(color: GoYo.abyss.withValues(alpha: 0.35), blurRadius: 6, offset: Offset(0, 3)).toPaint()`,
    a circle at `centre + (0, 3)`;
  - **ring:** a white circle of radius d/2;
  - **fill:** a `GoYo.abyss` circle of radius d/2 − 2.5;
  - **label:** centred;
  - **saved badge:** if `saved`, a `GoYo.accent` circle of radius 8 with a white 1.5 px ring at
    `centre + (d/2·0.72, −d/2·0.72)`, and a white `Icons.bookmark_rounded` glyph at 10 px,
    drawn through a cached `TextPainter`.
  - Opacity below 1 wraps everything in one `saveLayer`.
- **`class ClusterBubble extends StatefulWidget`:** `count`, `saved`, `dimmed`,
  `semanticLabel`, `onTap(Offset)`.
  - **Press feedback.** `GestureDetector` `onTapDown` scales to 0.94 at once (feedback on
    pointer-down); `onTapUp`/`onTapCancel` go back over `GoYoMotion.press`.
  - **Paint.** A `CustomPaint` with a `_BubblePainter`: `shouldRepaint` only when the count,
    saved, opacity or label changes. Its label is laid out once per count and scaler, in a state
    cache that is disposed in `dispose`.
  - **Semantics.** `Semantics(button: true, label: semanticLabel)`.
- **Doc comments:** why it is painted rather than built from widgets (the globe draws the same
  pixels with the same function) and why the sizes step (the number must fit).

**Verify:**
- `flutter test test/cluster_bubble_test.dart` passes;
- `flutter analyze --no-fatal-infos` is clean.

**Done when:** both hold.

---

## Explore map — `lib/explore_page.dart`

### Task 9 — Explore wiring tests (red)

**Files:** `test/explore_clusters_test.dart` (new)

**Setup:** follow `test/explore_saved_store_test.dart`'s harness:
- `SharedPreferences.setMockInitialValues({})`;
- `ApiCache.instance.resetForTest()`;
- `ApiCache.instance.fetcher` answering `/api/app/places` with `jsonEncode(ukPlacesJson(n))`
  and everything else with `[]`;
- pump `MaterialApp(theme: buildGoYoTheme(...), home: Scaffold(body: ExplorePage(active: false)))`
  and settle with 5 × 50 ms pumps.
- Get the camera from `tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!.camera`.
- Find pins with `find.byWidgetPredicate((w) => w.runtimeType.toString() == '_MapPin')`.

**Tests:**
1. **Opening view.** At n = 1,000 the opening view (zoom 6) shows at least one `ClusterBubble`.
   Bubbles plus pins number at most 60. Every bubble's count added to every pin gives the number
   of places whose point is inside the markers' padded window. *(Compute that from the fixture
   with the same 25% padding.)*
2. **No place missing or doubled.** Move the camera to zoom 18 on a dense fixture town. Every
   place inside the visible bounds appears exactly once, as a pin or inside a stack.
   *(Compare the marker keys with the fixture.)*
3. **Source pins:**
   - `_onCameraChanged` contains `PlaceClusterIndex.levelFor(` and no `setState`;
   - `explore_page.dart` no longer contains `topmostPins(` or `get _visiblePlaces`.

**Verify:** `flutter test test/explore_clusters_test.dart` fails: no bubbles, and the source pins
fail.

**Done when:** red for those reasons.

### Task 10 — The marker layer (green for Task 9)

**Files:** `lib/explore_page.dart`

**Change:**
- **Imports.** Add `services/place_clusters.dart` and `widgets/cluster_bubble.dart`. Drop
  `services/pin_overlap.dart` if nothing else in the file uses it; the globe keeps using it in
  `earth_pins.dart`.
- **Fields:**
  - `final ValueNotifier<int> _clustersReady = ValueNotifier(0);`
  - `late final ClusterBuilder _clusters = ClusterBuilder(onReady: () => _clustersReady.value++);`
  - `_placesById`, memoised on `identical(_places)`.
  - Dispose both notifiers and the builder.
- **`_pinView`** becomes `ValueNotifier<({LatLngBounds? bounds, int level})>` with initial
  `(bounds: null, level: 6)`.
- **`_onCameraChanged`:**
  - `final level = PlaceClusterIndex.levelFor(camera.zoom);`
  - return if `level == drawn.level && !pinsNeedRefresh(drawn.bounds, bounds)`;
  - else set the new record;
  - rewrite the floor comment: at the floor both the map and the globe use level 4 of one
    index.
- **In `build`**, before the `return`, call
  `_clusters.update((_places, _nearbyActive, _searchQuery, _searchRanks, _selectedCategory?.id, _minRating, _costFilter, _nearbyDistancesMi), _splitForClusters)`.
  - `_splitForClusters` walks `_places` once.
  - It keeps `hasValidLocation` places as `ClusterPoint(p.id, p.latitude, p.longitude)` and
    sorts them by `_matchesFilters` into match and rest.
- **Replace `_visiblePlaces` and the `ValueListenableBuilder`/`MarkerLayer`** with
  `ListenableBuilder(listenable: Listenable.merge([_pinView, _clustersReady]), builder: (_, _) => MarkerLayer(markers: _spotMarkers()))`.
- **`_spotMarkers()`:**
  - **Memo.** It returns the same `List<Marker>` while all of these hold:
    - `identical(pair, last)`;
    - `identical(_pinView.value, lastView)`;
    - `(Object.hashAllUnordered(_savedPlaceIds), _savedPlaceIds.length)` is unchanged.
  - **What it queries.** The rest index, if any, then the match index, at `view.level`, in the
    padded box. That is today's 25% padding; with no bounds yet it takes the whole level.
  - **A single** gives `_pinMarker(place, dimmed:, photos: level >= _photoPinMinZoom)`. This is
    today's `Marker` code moved verbatim: 46 × 54, `topCenter`, `GestureDetector` tap and long
    press → `_showPlaceSheet`, `_MapPin(...)`. Add `key: ValueKey(place.id)` and
    `point: LatLng(node.lat, node.lon)`.
  - **A stack at `kClusterTop`** gives `_stackMarker` (Task 12; until then, a bubble).
  - **Anything else** gives a bubble `Marker`:
    - `key: ValueKey(node.key)`, `point: LatLng(node.lat, node.lon)`;
    - a 56 × 56 box, `Alignment.center`;
    - child `ClusterBubble(count:, saved: node.ids.any(_savedPlaceIds.contains), dimmed:, semanticLabel: '${node.count} spots, zoom in', onTap: (at) => _onClusterTap(node, at))`.
    - Until Task 11, `_onClusterTap` is an empty stub.

**Verify:**
- Task 9's tests pass;
- `flutter test test/explore_smooth_test.dart test/explore_globe_wiring_test.dart` — note which
  fail; only the floor-rule test should, and Task 16 fixes it;
- analyze is clean.

**Done when:** Task 9 is green and nothing else regressed except that one known test.

### Task 11 — A cluster tap flies in

**Files:** `test/explore_clusters_test.dart`, `lib/explore_page.dart`

**Change:**
- **Red, three tests:**
  - tap the largest bubble at zoom 6, and after the flight (pump 600 ms in 16 ms steps) the
    camera zoom is at least that node's `splitZoom` and at most 18;
  - every one of its ids now lies inside the camera's visible bounds;
  - with `MediaQuery(disableAnimations: true)` the first pump after the tap already shows the
    final camera.
  - Use `ExplorePage(active: true)` for the animated case, and pump an empty `SizedBox` at the
    end so the poller is disposed.
- **Green — `_onClusterTap(ClusterNode node, Offset at)`:**
  - if `node.splitZoom > kClusterTop`, call `_showStack(node, at)` and return (Task 12);
  - else compute
    `CameraFit.bounds(bounds: LatLngBounds(LatLng(node.south, node.west), LatLng(node.north, node.east)), padding: _fitPadding, maxZoom: 18).fit(_mapController.camera)`;
  - `zoom = max(fit.zoom, node.splitZoom)`, clamped to ≤ 18;
  - centre is `fit.center` if `fit.zoom >= node.splitZoom`, else the bounds' centre;
  - if anything is non-finite, centre is the node's point at `node.splitZoom`;
  - then `_mapGoOn((centre: c, zoom: z))`. That is the globe branch's existing map tween
    (320 ms, eased), which already jumps under reduced motion or when Explore is inactive, and
    which a finger on the map stops (`_onMapPointerDown` → `_stopMapGoOn`).
- **Also:**
  - lift `EdgeInsets.fromLTRB(60, 160, 60, 320)` into `static const _fitPadding`, used by
    `_fitPlaces` too;
  - extend `_mapGoOn`'s doc to say cluster taps use it.

**Verify:** the file passes; analyze is clean.

**Done when:** a tap reliably reveals the cluster's places.

### Task 12 — Stacks: a pin with a count, and a list popover

**Files:** `test/explore_clusters_test.dart`, `lib/explore_page.dart`

**Change:**
- **Red:** the fixture plus 3 places at one coordinate, named "Stack A/B/C".
  - At zoom 18 on that point there is one pin with a count badge reading "3", and no three
    separate pins.
  - Tapping it shows an `ActionPopover` with all three names. Tapping "Stack B" opens its place
    sheet; find the name in the sheet.
  - At zoom 12 the same stack is a bubble "3", and a tap opens the same list with no flight.
- **Green:**
  - **`_stackMarker(node, dimmed)`:**
    - key `ValueKey('stack${node.key}')`;
    - 46 × 54, `topCenter`;
    - `GestureDetector(onTapUp: (d) => _showStack(node, d.globalPosition))`;
    - a `Stack(clipBehavior: Clip.none)` of the lead's `_MapPin` (lead = saved first, then
      pending, then smallest id; photo at ≥ 9) and, at `top: -4, right: -6`, a 20 px
      `GoYo.accent` count circle with a white 1.5 ring and white `GoYoType.caption` w700 text;
    - `Semantics(button: true, label: '${node.count} spots here')`.
  - **`_showStack(node, at)`:**
    - `ActionPopover.show(context:, anchorPoint: at, header: Text('${node.count} spots here', style: GoYoType.strongSmall), actions: …)`;
    - one `PopoverAction(icon: Icons.place_rounded, label: place.placeName, onSelected: () => _showPlaceSheet(place))` per place, sorted by name;
    - the popover scrolls by itself when long.

**Verify:** the file passes; analyze is clean.

**Done when:** every place in a stack is reachable from the list.

### Task 13 — Filters: matching places bright, the rest faded underneath (D3)

**Files:** `test/explore_clusters_test.dart`, `lib/explore_page.dart` (only if a test fails)

**Change:**
- **Red:** give half the fixture places a category, `{id: 1, name: 'Castle'}`. Select that chip
  and pump. Then check:
  - non-dimmed bubbles plus pins count exactly the Castle places in the window;
  - dimmed ones count exactly the rest;
  - every dimmed marker comes before every bright one in `MarkerLayer.markers`;
  - with no chip, no dimmed marker exists.
- **Green:** should already hold from Task 10. Fix only what fails.

**Verify:** the file passes.

**Done when:** green.

### Task 14 — Panning within a level rebuilds nothing

**Files:** `test/explore_clusters_test.dart`, `lib/explore_page.dart` (only if a test fails)

**Change:**
- **Red, three tests:**
  - At n = 10,000, read `MarkerLayer.markers` (the list instance).
  - Pan by 10 px three times and pump; the list is `identical` to before.
  - Zoom from 6.2 to 6.8 (same level); still identical.
  - Zoom to 7.1; a new list.
  - Save a spot (toggle `SavedSpotsStore` through the card's bookmark, as
    `explore_saved_store_test` does); a new list, and `ClusterPair` is still `identical`. So no
    index was rebuilt.
- **Green:** fix only what fails.

**Verify:** the file passes.

**Done when:** green.

---

## The globe hand-over — `lib/widgets/earth_pins.dart`, `lib/widgets/globe_view.dart`

### Task 15 — The globe draws the map's bubbles (red, then green)

**Files:** `test/earth_pins_test.dart`, `lib/widgets/earth_pins.dart`

**Change — red tests (add; keep all existing ones):**
- An `EarthPin(id: -5, lat:, lon:, count: 40, members: [...40 ids])` is a bubble. At zoom 4–3
  it is drawn at its point and is never dropped by `topmostPins`, even under a heap of same-look
  pins.
- A tap inside its 56 px box returns `PinHit(members, cluster: true)`.
- At zoom 2.5, a merged cluster of two bubbles (40 + 7) and a pin:
  - has `total == 48`;
  - a tap on its centre returns all 48 ids as a cluster.
- Painting a lone bubble, with `badge: (n) => null`, colours its centre `GoYo.abyss` and its
  rim white (sample pixels).
- At merge 1 a merged cluster's member pictures are not painted (the pin picture's colour is
  absent at its head) and the merged bubble is.

**Change — green:**
- **`EarthPin`:**
  - gains `final int count` (default 1) and `final List<int> members` (default `const []`);
  - `List<int> get ids => members.isEmpty ? [id] : members`;
  - `bool get bubble => count > 1`.
- **Boxes.** A `_boxFor(EarthPin, Offset)` helper: a bubble gets a 56 × 56 box centred on its
  point, and a pin keeps its current box. Use it for culling and hit tests.
- **`layoutPins`:**
  - `topmostPins` takes `look: (p) => p.pin.bubble ? p : p.pin.look`, so a bubble is never
    dropped;
  - `PinCluster` gains `int get total`, the sum of its members' counts.
- **`PinLayout.hit`:**
  - first check merged clusters (merge ≥ 0.5 and two or more members): a 56 px box at the
    cluster's centre gives a cluster hit with all members' `ids`;
  - then drawn pins: a bubble gives a cluster hit with its `ids`, and a pin gives a single hit.
- **`paintPins`:**
  - a member of a gathered cluster is drawn at opacity `1 − cluster.badge`;
  - a bubble goes through `paintClusterBubble`, with opacity × `kClusterDimmedOpacity` when it
    is dimmed;
  - a pin is drawn as its image, with `Paint()..color` alpha for the opacity;
  - the merged clusters' verdigris badge is replaced by `paintClusterBubble(c.centre, c.total, …, opacity: c.badge)`;
  - you (the puck) are still drawn last.
- Update the library doc: below 3, bubbles gather into bigger bubbles.

**Verify:** `flutter test test/earth_pins_test.dart` passes, the old tests included.

**Done when:** all are green.

### Task 16 — Wire the hand-over into Explore and the globe

**Files:**
- `lib/widgets/globe_view.dart` (`_label`)
- `lib/explore_page.dart` (`_globePins`)
- `test/explore_globe_wiring_test.dart` (the floor-rule test)

**Change:**
- **`globe_view.dart`.** `_label(count)` builds
  `TextPainter(text: clusterLabelSpan(count), textDirection: ltr, textScaler: clusterLabelScaler(scaler))..layout()`.
  - It is cached per count as now.
  - Drop the `99+` cap.
  - Remove the old caption style. Keep the 1.3 clamp, now through `clusterLabelScaler`.
- **`explore_page.dart`.** `_globePins()` reads `_clusters.current`: the rest index, then the
  match index, at `nodesAt(kClusterFloor)`.
  - A single becomes today's `EarthPin` for that place, at the node's point.
  - A group becomes `EarthPin(id: node.key, lat: node.lat, lon: node.lon, saved: node.ids.any(_savedPlaceIds.contains), dimmed: <rest?>, count: node.count, members: node.ids)`.
  - With no pair yet: `const []`.
- **`explore_globe_wiring_test.dart`.** The test "at the floor the map chooses its pins at the
  floor, as the surface does" becomes a test that both read level 4 of one index:
  - `_onCameraChanged` contains `PlaceClusterIndex.levelFor(`;
  - `_globePins` contains `nodesAt(kClusterFloor)`;
  - `earth_pins.dart` still contains `topmostPins(drawn,`.
  - Keep the other expectations, e.g. `pins: _globeVisible ? _globePins()`.

**Verify:**
- `flutter test test/explore_globe_wiring_test.dart test/earth_pins_test.dart test/globe_view_test.dart test/earth_handover_pixels_test.dart`
  passes;
- analyze is clean.

**Done when:** green.

---

## Finish

### Task 17 — Polish (droppable): split markers fade in

Only if Task 19 shows frame-time headroom.

- **Change:** markers that appear on a level change fade in over `GoYoMotion.quick`. One shared
  `AnimationController` drives a `FadeTransition` on markers whose key was not in the last list.
  It is skipped under reduced motion.
- **Test:** after a level change, a new key's marker has opacity < 1 on the first frame and 1
  after 200 ms; a kept key is never faded.

### Task 18 — The whole suite against the baseline

**Run:**
- `flutter analyze --no-fatal-infos`, expecting "No issues found";
- `flutter test`, expecting 1,975 + the new tests, 0 failed.

**Done when:** both match. Any red is a regression and is fixed before Task 19.

### Task 19 — On the OnePlus: today's Explore against the clusters (main session, not a subagent)

**The bench entry.** A throwaway `lib/dev/cluster_bench_main.dart`, **never committed**. It
copies the fixture generator, and a first screen offers 1k / 5k / 10k. Picking one:
- sets `ApiCache.instance.fetcher` to answer the places list with that set;
- uses `SharedPreferences.setMockInitialValues({})`;
- does not call `app.main` (no Firebase);
- pushes `Scaffold(body: ExplorePage())`.

**The builds.** Two profile builds beside the Play app (`.nearbydev` suffix on the profile
build type, google-services commented out, both reverted straight after), with
`--dart-define=GOYO_API_BASE=https://127.0.0.1:9`:
- **base:** a temporary detached worktree at 6bb57e3;
- **new:** this branch.

**The runs.** For each build and each set:
- **Steps:** a cold start, then pan 5 swipes; double-tap zoom ×3 and − button ×3; and (new only)
  tap 3 bubbles, found through `uiautomator` content-desc "N spots, zoom in".
- **Frame data:** `dumpsys SurfaceFlinger --latency` on the BLAST layer every 250 ms, plus
  `getevent -lt` on the touch panel.
- **Reported:** frames per second while moving, frames over 16.7 ms and 33 ms, and the longest
  gap with a finger moving; graphics and Java memory after each run.
- Pinch only if the owner pinches; otherwise reported as not measured.

**Cleanup:** remove the bench entry and the base worktree.

**Done when:** the table is in `review.md`.

### Task 20 — Phase 6 review

- Run `/code-review high`, since this touches the globe and the map.
- Write `review.md` by severity, fix Critical and Major, and re-run Task 18.
- Then phase 7: the report, and ask the owner before pushing or opening a PR.
- iOS is reported as not verified unless the owner says yes to a Codemagic run.

---

## Commits (phase 5, one per red→green cycle)

| Task(s) | Commit message |
|---|---|
| 1–2 | `feat(app): place cluster index for the Explore map` |
| 3 | `feat(app): cluster viewport queries` |
| 4–5 | `test(app): cluster guarantees and timings` |
| 6 | `feat(app): cluster builder off the UI thread for big lists` |
| 7–8 | `feat(app): numbered cluster bubble` |
| 9–10 | `feat(app): Explore draws clusters instead of every pin` |
| 11 | `feat(app): a cluster tap flies in` |
| 12 | `feat(app): same-spot places open as a list` |
| 13–14 | `test(app): cluster filters and rebuild counts` |
| 15–16 | `feat(app): the globe takes the map's clusters at the floor` |
| 17 | (if done) `feat(app): split clusters fade in` |
| last | `docs: explore clusters design, plan and review` |

Every commit message goes through `git commit -F` and ends with the Co-Authored-By line.
