# Trailheads & hiking routes: plan

Branch `feat/trailheads` in `O:/GoYo App/.worktrees/trailheads`, cut from `origin/main` at 0fd0974.
Design: `design.md` (approved 2026-11-11).

## Baseline (phase 2)

Filled in from the runs started at worktree creation; see "Baseline results" at the end.

## Conventions every task follows

- **Editing:**
  - `main.py` is CRLF, so edit it with the Edit tool. Never use PowerShell Set-Content, and never run
    `dart format` on an existing file.
  - Commits go through `git commit -F`. Before staging, `git restore` the generated plugin files
    (`flutter_app/linux/...`, `macos/.../GeneratedPluginRegistrant.swift`).
- **Backend tests:**
  - Each test file uses its own scratch SQLite database and helpers copied from
    `test_place_hours_api.py`/`test_app_place_hours.py`: `_admin_headers()`, a unique lat/lon per
    place, and `teardown_module` disposing the engine.
  - Every new file is added to the `pytest` line in `.github/workflows/ci-backend.yml`.
  - `trails/` tests live in `backend/trails/test_*.py` and the whole folder is added to that line.
- **`trails/` stays pure:**
  - No FastAPI, SQLAlchemy or Pydantic, and it never imports `main`.
  - The network arrives as `http_get(url, *, params=None, data=None, timeout) -> dict|None`.
  - Copies of haversine and `OVERPASS_URLS` carry the "documented copy, keep in sync by hand" comment
    (doctrine rule 1).
- **Flutter:**
  - The apple-design skill is read before UI tasks.
  - Use `soft.dart` components and the `GoYoType`/`GoYoRadius`/`GoYoSpace`/`GoYoIconSize` tokens, with
    no bare literals, because `design_tokens_test` is enforced.
  - Selections are popovers, not bottom sheets.
- **Admin:**
  - The Locations tests use `strictApi`, so every new api method needs a mock wherever it can be
    called.
  - The panel loads trailheads only when `trailheads_enabled` is true, so the existing fixtures need no
    change.

---

## A · Backend: pure `trails/` package

### Task A1: geometry
- **Files:** `backend/trails/__init__.py`, `backend/trails/geometry.py`, `backend/trails/test_geometry.py`
- **Change:**
  - `haversine_m(a, b)`
  - `path_length_m(points)`: points are `(lat, lon[, ele])`
  - `simplify(points, tolerance_m=3.0, max_points=2000)`: Douglas-Peucker on a local equirectangular
    projection. It keeps the endpoints, and raises the tolerance until the result fits `max_points`.
  - `resample(points, every_m=25.0, max_samples=300)`
  - `elevation_gain_m(elevations, hysteresis_m=2.0)`: counts a climb only once the rise from the last
    low passes the hysteresis. Returns None if any value is None or non-finite.
- **Tests (RED first):**
  - The length of a known 1° meridian segment is about 111.2 km, within 0.5%.
  - `simplify` keeps the endpoints and drops collinear points, and its result is ≤ `max_points`.
  - The gain of `[10, 11, 10, 11, 10]` is 0 (noise). The gain of `[0, 50, 20, 80]` is 110.
  - None appears → None.
- **Verify:** `pytest trails/test_geometry.py -q` → all pass.

### Task A2: timing
- **Files:** `backend/trails/timing.py`, `backend/trails/test_timing.py`
- **Change:**
  - Constants `WALKING_KMH = 4.5` (a documented copy of `itinerary/travel_time.py`),
    `CLIMB_MIN_PER_100M = 10` and `TERRAIN_FACTORS = {"normal": 1.0, "rough": 1.2, "very_rough": 1.5}`.
  - `hike_minutes(distance_m, gain_m, terrain) -> int | None`
    - It returns None when `gain_m` is None or any input is non-finite.
    - An unknown terrain falls back to `normal` (doctrine rule 2).
    - The result is rounded up and is at least 1.
  - `normalise_terrain(value) -> str`.
- **Tests:**
  - 4500 m with 0 gain on normal terrain → 60.
  - 4500 m with 600 m gain → 120.
  - The same on rough terrain → 144.
  - A gain of None → None, and NaN → None.
  - "lava" → normal.
- **Verify:** `pytest trails/test_timing.py -q`.

### Task A3: elevation lookup
- **Files:** `backend/trails/elevation.py`, `backend/trails/test_elevation.py`
- **Change:**
  - `OPEN_METEO_ELEVATION_URL = "https://api.open-meteo.com/v1/elevation"`
  - `lookup_elevations(points, http_get) -> list[float] | None`
    - It sends batches of 100 as `latitude=..&longitude=..` (comma-joined, rounded to 5 dp).
    - Any exception, non-dict, missing `elevation` or length mismatch returns None.
  - `profile_for(points, http_get) -> list[float] | None`
    - It uses the points' own `ele` when every point has a finite one.
    - Otherwise it calls `lookup_elevations(resample(points))`.
- **Tests:**
  - A fake `http_get` records its calls: 250 points are sent in 3 batches and return the concatenated
    list.
  - One batch failing → None.
  - Points that carry their own elevation → no call at all.
- **Verify:** `pytest trails/test_elevation.py -q`.

### Task A4: OSM foot graph
- **Files:** `backend/trails/osm_path.py`, `backend/trails/test_osm_path.py`
- **Change:**
  - `OVERPASS_URLS`, a documented copy of the list in `itinerary/osm_venues.py`.
  - `WALKABLE = {"footway", "path", "track", "steps", "bridleway", "pedestrian", "living_street",
    "residential", "service", "unclassified"}`
  - `build_query(a, b, pad_m=600)`: a bbox around both points,
    `way["highway"~...]["foot"!="no"]["access"!="private"](bbox); out body; >; out skel qt;`
  - `parse_graph(osm_json) -> (nodes: dict[id, (lat, lon)], edges: dict[id, list[(id, cost, terrain)]])`
  - `segment_terrain(tags)`:
    - `sac_scale` of `demanding_mountain_hiking` or above → `very_rough`;
    - `mountain_hiking`, `highway=steps`, or `surface` in {rock, scree, gravel, ground, mud} on a path or
      track → `rough`;
    - otherwise → `normal`.
  - Edge cost is the metres times 1.0 for footpaths or 1.3 for roads.
- **Tests:** a hand-written Overpass JSON fixture with 6 nodes and 3 ways:
  - edges exist in both directions;
  - a `foot=no` way is excluded;
  - a steps way gets `rough`.
- **Verify:** `pytest trails/test_osm_path.py -q`.

### Task A5: OSM shortest path and outcome
- **Files:** `backend/trails/osm_path.py`, `backend/trails/test_osm_path.py`
- **Change:**
  - `find_path(osm_json, start, end, snap_m=150) -> PathResult`, a dataclass of `points`, `terrain`,
    `reason`. It uses Dijkstra with heapq.
  - The route's terrain is the roughest class whose stretches sum to more than 100 m; otherwise it is
    `normal`.
  - The reasons, in plain English, are:
    - "The trailhead is more than 150 m from any mapped footpath"
    - the same for "the spot"
    - "No mapped footpath connects the trailhead to the spot"
  - The returned points run start → nodes → end. The real trailhead and spot coordinates are prepended
    and appended.
  - `fetch_osm(a, b, http_get)` tries each mirror and returns the first dict, else None.
  - `osm_route(a, b, http_get) -> PathResult`. If every mirror fails, the reason is "OpenStreetMap
    could not be reached. Try again, or use GPX, paste or draw."
- **Tests:**
  - On the fixture, the path takes the shorter footway, not the longer road.
  - A disconnected end gives the connect reason, and a far start gives the snap reason.
  - The route is `rough` when over 100 m of it is steps.
  - A fake `http_get` that fails on the first mirror and succeeds on the second is tried in that order.
- **Verify:** `pytest trails/ -q`.

### Task A6: route summary used by every path source
- **Files:** `backend/trails/summary.py`, `backend/trails/test_summary.py`
- **Change:**
  - `summarise(points, terrain, http_get) -> dict` with keys `path` (simplified,
    `[[lat, lon, ele|None]]`), `distance_m` (int, measured on the **unsimplified** points),
    `elevation_gain_m` (int|None), `duration_min` (int|None), `terrain` and `elevation_source`
    (`"gpx"` | `"dem"` | `None`).
  - It raises `ValueError("A route needs at least 2 points")` when given fewer than 2 points.
- **Tests:**
  - GPX elevations → `elevation_source` "gpx" and no http call.
  - DEM failure → gain None and duration None, with the distance still set.
  - 2,500 points → path length ≤ 2,000.
- **Verify:** `pytest trails/ -q` → all green. Then commit `feat(backend): pure trails package`.

## B · Backend: schema and routes in `main.py`

### Task B1: models and additive column
- **Files:** `backend/main.py`, which holds `Place` (~1213), `PlaceHours` and `_ADDITIVE_COLUMNS` (~1551).
  `backend/test_trailheads_api.py` is the new test file.
- **Change:**
  - `Place.trailheads_enabled = Column(Boolean, default=False)`
  - In `_ADDITIVE_COLUMNS`: `("places", "trailheads_enabled", "BOOLEAN", "BOOLEAN")`. Check how existing
    Boolean additions spell their default, and match it.
  - The `Trailhead` and `HikingRoute` classes from design.md, with FK `ondelete="CASCADE"` and
    `path = Column(Text)`.
  - `PlaceSchema.trailheads_enabled: Optional[bool] = False`
  - `PlaceCreateSchema.trailheads_enabled: Optional[bool] = None`
    - Only what is sent gets written (`exclude_unset`).
    - An explicit null must not write NULL: the create path coerces it to False, and the update skips
      None for this key.
  - If `_PLACE_FIELDS` is the audit list, add the field there.
- **Tests (RED):**
  - Both tables exist after startup.
  - `_ADDITIVE_COLUMNS` contains the column. Also run `test_schema_migrations.py`.
  - An admin PUT without the field leaves `trailheads_enabled` True. A PUT with False sets it False.
  - `/api/app/places` carries `trailheads_enabled`.
- **Verify:** `pytest test_trailheads_api.py test_schema_migrations.py test_place_hours_api.py -q`.

### Task B2: schemas for trailheads and routes
- **Files:** `backend/main.py`, near `PlaceHoursSchema` (~2913).
- **Change:**
  - `TrailheadIn`: `name` (str, 1–120 characters after strip), `description` (Optional str ≤ 600),
    `latitude: Latitude`, `longitude: Longitude`, `is_recommended: bool = False`.
  - `RoutePoint = conlist`-style `List[Tuple[Latitude, Longitude, Optional[float]]]`. The elevation must
    be finite when present, checked by a validator. The list has at least 2 items and at most 20,000.
  - `RouteIn`: `name` (1–120), `source` (literal osm|gpx|pasted|drawn), `terrain` (str, normalised),
    `points: RoutePoint`, `is_primary: bool = False`.
  - `RouteUpdate`: `name`, `terrain`, `points` and `is_primary`, all optional.
  - The response models use plain floats, since bug shape 9 says never to put the guards on responses.
  - `trailhead_out(th, routes, with_path_ele=False)` is the serialiser.
- **Tests:**
  - A NaN latitude in a trailhead POST → 422 that names the field, not a 500.
  - 1 point → 422.
  - An empty name → 422.
- **Verify:** pytest on the file.

### Task B3: admin trailhead CRUD
- **Files:** `backend/main.py`, after the hours admin routes (~9338).
- **Change:**
  - `GET /api/admin/places/{id}/trailheads` lists trailheads by `sort_order`, then id, each with its
    routes and a path that includes elevation.
  - `POST` creates a trailhead. The first trailhead on a spot is recommended automatically.
  - `PUT /api/admin/trailheads/{tid}` and `DELETE /api/admin/trailheads/{tid}`.
  - Setting `is_recommended` true clears it on the spot's other trailheads in the same transaction.
  - Deleting the recommended trailhead promotes the next by `sort_order`.
  - Each route runs `_audit(actor, "trailhead_create"|"trailhead_update"|"trailhead_delete", ...)`.
  - A non-existent place or trailhead → 404.
  - No route here touches `Place.latitude`/`longitude`.
- **Tests:**
  - Create, list, edit, then delete.
  - Recommending a trailhead is exclusive.
  - Deleting the recommended trailhead promotes the next one.
  - A non-admin gets 401/403.
  - The place's lat/lon is byte-identical before and after every operation.
- **Verify:** pytest on the file.

### Task B4: admin route CRUD and previews
- **Files:** `backend/main.py`
- **Change:**
  - `_trails_http_get` is a thin requests wrapper. It reuses the module's outbound `requests` session
    and User-Agent pattern if one exists (check how `osm_venues` is called from main), with a 20 s
    timeout, and returns None on error.
  - `POST /api/admin/trailheads/{tid}/routes`: runs `trails.summary.summarise` on the points and stores
    `path` as JSON. The first route on a trailhead is primary.
  - `PUT /api/admin/routes/{rid}`: new points are re-summarised. A terrain-only change re-times the
    route from the stored distance and gain.
  - `DELETE /api/admin/routes/{rid}`: deleting the primary route promotes the next.
  - `POST /api/admin/routes/preview` takes `{points, terrain}` and returns the summary without saving.
  - `POST /api/admin/trailheads/{tid}/routes/osm-preview` takes no body. It runs `osm_route(trailhead,
    place)` and then `summarise`, and returns `{reason}` with 200 when no path is found, so the admin
    shows the sentence.
  - Making a route primary is exclusive within its trailhead.
- **Tests:** these monkeypatch `main._trails_http_get` to a fake:
  - A route is stored with its distance, gain and time.
  - The DEM down → stored with gain and time None.
  - A terrain change re-times the route.
  - Preview writes no row.
  - The OSM preview returns the path from a fixture, and returns the reason when nothing connects.
  - Primary is exclusive.
- **Verify:** pytest on the file.

### Task B5: app read route
- **Files:** `backend/main.py`, beside `get_place_week_hours` (~8797).
- **Change:**
  - `GET /api/app/places/{id}/trailheads` uses the same visibility block as the hours route.
  - It returns `{"trailheads": []}` when `trailheads_enabled` is false.
  - Otherwise the recommended trailhead comes first, then the rest by `sort_order`. Each route's `path`
    is `[[lat, lon]]` with no elevation, rounded to 6 dp. Primary routes come first.
  - Elevation and time stay null when null.
- **Tests:**
  - Disabled → an empty list even with rows present.
  - A pending spot: the owner sees it and another user gets 404.
  - The recommended trailhead comes first.
  - The path has no third element.
  - A spot without trailheads still serves `/hours`, `/photos` and `/places` unchanged (a smoke test).
- **Verify:** pytest on the file.

### Task B6: check-in is untouched
- **Files:** `backend/test_trailheads_api.py`
- **Change:** tests only.
  - With trailheads enabled and a trailhead 1 km away, a `/visit` claim at the trailhead's coordinates
    → 422 "get within".
  - A claim at the spot's coordinates → 200 with points awarded.
- **Verify:** pytest on the file.

### Task B7: wiring
- **Files:** `backend/Dockerfile`, `.github/workflows/ci-backend.yml`, `CODEBASE_MAP.md` (new rows)
- **Change:**
  - Add `COPY --chown=goyo:goyo trails/ ./trails/` beside the `knowledge/` COPY.
  - Add `test_trailheads_api.py trails/` to the CI pytest line.
- **Verify:**
  - `python -m py_compile main.py`
  - the full CI pytest list, compared against the baseline
  - Then commit `feat(backend): trailheads and hiking routes`.

## C · Admin dashboard

### Task C1: api client and types
- **Files:** `admin_dashboard/src/api.ts`
- **Change:**
  - Types `Trailhead`, `HikingRoute`, `RouteSummary` (`{path, distance_m, elevation_gain_m,
    duration_min, terrain, elevation_source}`) and `OsmPreview = RouteSummary | {reason: string}`.
  - `Place` gains `trailheads_enabled?: boolean`.
  - Methods: `getTrailheads`, `createTrailhead`, `updateTrailhead`, `deleteTrailhead`, `createRoute`,
    `updateRoute`, `deleteRoute`, `previewRoute`, `previewOsmRoute`.
- **Verify:** `npm run build` passes.

### Task C2: path parsers
- **Files:** `admin_dashboard/src/lib/trailPoints.ts`, `trailPoints.test.ts`
- **Change:**
  - `parseGpx(text): Point[]` uses `DOMParser`. It reads `trkpt` first, then `rtept`, taking `lat`,
    `lon` and the optional `ele`. It throws a readable `Error` for no points or bad XML.
  - `parsePasted(text): Point[]` accepts:
    - lines of `lat, lon` or `lat lon`;
    - a GeoJSON LineString or Feature, where `[lon, lat]` is swapped.

    It rejects out-of-range or non-finite values and names the line.
  - `formatDistance(m)` gives "850 m" or "1.1 km". `formatDuration(min)` gives "18 min" or "1 h 05 min".
- **Tests:**
  - A GPX with 3 trkpts and elevations.
  - A GPX with rtept only.
  - Bad XML → error.
  - A paste with a bad line 2 names "line 2".
  - The GeoJSON order is swapped.
- **Verify:** `npx vitest run src/lib/trailPoints.test.ts`.

### Task C3: "Enable trailheads" on the place form
- **Files:** `admin_dashboard/src/pages/Locations.tsx`, `Locations.test.tsx`
- **Change:**
  - `PlaceForm` gains `trailheads_enabled`, filled from the place on edit and False on create.
  - A checkbox labelled "Enable trailheads", with a hint: "Show a Trailhead card with starting points
    and hiking routes on this spot. The spot's own location and check-in don't change."
  - The checkbox is sent with save.
- **Tests:**
  - Ticking it and saving sends `trailheads_enabled: true` in `updatePlace`.
  - Editing a place without the field does not render the panel or call `getTrailheads`.
- **Verify:** `npx vitest run src/pages/Locations.test.tsx`.

### Task C4: TrailheadsPanel
- **Files:** `admin_dashboard/src/components/TrailheadsPanel.tsx`, `TrailheadsPanel.test.tsx`; rendered from
  `Locations.tsx` when editing a saved place with the box ticked. A new spot gets the "Save the spot
  first" hint instead.
- **Change:**
  - It loads with a sequence guard (the `hoursSeq` pattern), so a late response for another place is
    dropped, and a failed load shows `LoadError` with a retry.
  - It lists trailheads with a recommended radio, Edit and Delete. Delete goes through `ConfirmDialog`
    and names the trailhead and its route count.
  - An inline form with name, description, latitude and longitude, validated as finite and in range.
  - Under each trailhead, its routes: name, `formatDistance`, climb, `formatDuration` or "time unknown,
    no elevation data", a primary star, Edit and Delete. An "Add route" button opens the RouteEditor.
- **Tests:**
  - Adding a trailhead calls `createTrailhead` with numbers.
  - A bad latitude shows an error and makes no call.
  - Picking the radio calls `updateTrailhead({is_recommended: true})`.
  - Delete confirms, then calls.
  - A load for place A that resolves after switching to B is ignored.
  - A failed load shows the retry.
- **Verify:** `npx vitest run src/components/TrailheadsPanel.test.tsx`.

### Task C5: RouteEditor modal and map
- **Files:** `admin_dashboard/src/components/RouteEditor.tsx`, `RouteMap.tsx` (lazy), `RouteEditor.test.tsx`,
  `package.json` (`leaflet`, `react-leaflet`, `@types/leaflet`), `public/_headers`
- **Change:**
  - **Tabs:** OpenStreetMap | GPX | Paste | Draw.
    - The OSM tab calls `previewOsmRoute` and shows its reason sentence when one comes back.
    - The GPX and Paste tabs parse, then call `previewRoute`.
    - The Draw tab collects clicks on the map, with undo and clear, and previews from 2 or more points.
  - **Preview:** a polyline, the trailhead and spot markers, and stats (distance, climb, time, and
    "Elevation from GPX" or "from terrain data", or "unavailable, retry"), plus a terrain select
    (Normal / Rough / Very rough) and a name field.
  - **Save** sends `createRoute`, or `updateRoute` when editing, with the points the admin saw. Changing
    the terrain re-previews.
  - `RouteMap` is `React.lazy`, so Leaflet loads only here. It imports the Leaflet CSS, and its markers
    are `circleMarker`, which avoids the default icon-image URL bundling trap.
  - `_headers` `img-src` gains `https://tile.openstreetmap.org`.
- **Tests:** these mock `RouteMap` to a stub, since jsdom has no Leaflet.
  - The OSM reason renders.
  - GPX upload → `previewRoute` gets the parsed points.
  - Save sends `createRoute` with the name, terrain, source and points.
  - Save is disabled until there is a preview.
- **Verify:**
  - `npx vitest run`
  - `npm run lint`
  - `npm run build`, where Leaflet must land in a separate chunk (check the build output)
  - Then commit `feat(admin): trailheads and hiking routes editor`.

## D · Flutter app

### Task D1: model and fetch
- **Files:** `flutter_app/lib/models/trailhead.dart`, `flutter_app/lib/models/place_model.dart`
  (`trailheadsEnabled` from `trailheads_enabled`, default false), `flutter_app/test/trailhead_model_test.dart`
- **Change:**
  - `Trailhead {id, name, description?, lat, lon, isRecommended, routes}`
  - `HikingRoute {id, name, isPrimary, distanceM, elevationGainM?, durationMin?, path: List<LatLng>}`
  - `TrailheadList.tryParse(String body)` skips malformed entries, and routes with fewer than 2 points.
  - `Trailhead.primaryRoute`
  - `straightLineMetres(to)`, a haversine copy with a comment.
  - `trailheadDistanceLine(th, spot)`:
    - "1.1 km to spot · 18 min walk";
    - "1.1 km to spot" when the time is null;
    - "1.1 km straight line" when there is no route.
  - `fetchTrailheads(placeId)` in `place_sheet.dart`'s neighbour file `services/trailheads_source.dart`,
    a memory `ApiCache` with a 1 h TTL. Null means it failed, which hides the section.
- **Tests:**
  - Parsing a sample.
  - A malformed route is skipped.
  - All three distance-line variants.
  - `PlaceModel.fromJson` with and without the field.
- **Verify:** `flutter test test/trailhead_model_test.dart`.

### Task D2: route thumbnail painter
- **Files:** `flutter_app/lib/widgets/trailhead_section.dart` (`TrailThumbnail`), `test/trailhead_section_test.dart`
- **Change:**
  - A `CustomPaint` that fits the path's bounds into the box with padding, keeping the aspect ratio
    (the cos-latitude scaling).
  - It draws a dashed accent line, a small start dot and an end pin, on a `GoYo.accent`-tinted fill.
  - A trailhead with no route draws a straight dashed line between the trailhead and the spot.
  - `semanticLabel` reads "Route map".
- **Tests:** the widget pumps and paints; a golden is not needed. The painter's `fit()` maps the corners
  of the bounds to the padded box (a unit test on the pure function).
- **Verify:** flutter test on the file.

### Task D3: TrailheadSection card (apple-design skill)
- **Files:** `flutter_app/lib/widgets/trailhead_section.dart`, `test/trailhead_section_test.dart`
- **Change:**
  - `TrailheadSection({place, trailheads, selected, onSelect, onNavigate, onViewRoutes})`
  - A heading row with `Icons.hiking_rounded` and "Trailhead" in `GoYoType.heading`.
  - A `SoftSurface` card holding:
    - a "Recommended Trailhead" `SoftPill` when the selected trailhead is the recommended one;
    - the name (`GoYoType.strong`) and the description (`GoYoType.subtle`, 2 lines);
    - the `TrailThumbnail`, 96×80, tappable, which leads to `onViewRoutes`;
    - the distance line with its icons;
    - a Row of `SoftButton.primary("Navigate to Trailhead", Icons.near_me_rounded)` and
      `SoftButton.secondary("View Routes", Icons.route_rounded)`. Below 360 dp of width the two buttons
      stack.
  - When there are 2 or more trailheads, a pressable row reads "N trailheads available" and "See all
    trailheads ›". It opens `ActionPopover` with one action per trailhead (check icon on the selected
    one, place icon otherwise) and `anchorKey` on the row.
- **Tests:**
  - It renders the name, the pill and the distance line.
  - The pill is hidden when the selection is not the recommended one.
  - The "See all" row is hidden for 1 trailhead.
  - Tapping "See all" shows the popover, and picking one calls `onSelect`.
  - The buttons fire their callbacks.
  - At 320 dp there is no overflow.
- **Verify:** flutter test on the file and `test/design_tokens_test.dart`.

### Task D4: TrailheadMapPage
- **Files:** `flutter_app/lib/trailhead_map_page.dart`, `test/trailhead_map_page_test.dart`
- **Change:**
  - A full-screen `Scaffold` with a `FlutterMap` (OSM tile template plus the user agent package name,
    as in `itinerary_map_page.dart`).
  - A `PolylineLayer` draws the selected route, solid accent. With no route, the straight line is
    dotted (`StrokePattern.dotted()`).
  - The markers are the trailhead (start flag), the spot (pin) and "You" (blue dot).
  - The initial camera fits the route's bounds through `safe_map_camera.dart`, if it helps with
    degenerate bounds.
  - It has a `SoftIconButton.back`.
  - The bottom `SoftSurface` holds the trailhead name, `SoftChip`s for routes when there is more than
    one, the distance line, and "Navigate to Trailhead".
  - **Live position:**
    - one `getLocation()`, so the permission flow stays the app's own;
    - then `Geolocator.getPositionStream(distanceFilter: 10)`, cancelled in `dispose`;
    - the position is shown only once it is known (bug shape 1);
    - a denied permission shows nothing and makes no snack loop.
  - It takes `positionStream` and `tileProvider` injection seams so tests don't need a platform.
- **Tests:**
  - It renders the route chips, and picking one updates the distance line.
  - There is no "You" marker without a position, and one appears after the injected stream emits.
  - `dispose` cancels the subscription.
  - The no-route case renders the dotted polyline.
- **Verify:** flutter test on the file.

### Task D5: wire into place_sheet.dart
- **Files:** `flutter_app/lib/widgets/place_sheet.dart`, `test/place_sheet_trailheads_test.dart`
- **Change:**
  - `PlaceSheetDeps` gains `fetchTrailheads`, defaulting to `fetchTrailheadsFor`, in the same way as
    `fetchHours`.
  - Sheet state: `List<Trailhead>? trailheads`, `bool trailheadsRequested`, `int? selectedTrailheadId`.
    The request is sent only when `place.trailheadsEnabled`.
  - After `_Description`, and only when `trailheads` is non-empty, add `SizedBox(18)` and then
    `TrailheadSection`.
    - Navigate pops the sheet and hands off with `openInMaps(mapsSearchUri(th.lat, th.lon))`, with the
      same honest snack as `_navigateTo`. That needs a small `_navigateToPoint(ctx, deps, lat, lon)`
      that `_navigateTo` calls in turn.
    - View Routes pushes `TrailheadMapPage` on the root navigator **without** closing the sheet, so
      Back returns to the card.
  - Nothing else in the sheet changes.
- **Tests:**
  - With trailheads disabled, `fetchTrailheads` is never called and the "Trailhead" text is absent.
  - Enabled with 2 trailheads, the section shows the recommended one first.
  - Enabled but the fetch fails → no section and no error text.
  - Slide to complete and the round Navigate button are still present and unchanged. The existing
    `place_sheet` tests stay green.
- **Verify:**
  - `flutter analyze --no-fatal-infos`
  - `flutter test`, compared against the baseline
  - `git restore` the generated files
  - Then commit `feat(app): trailhead card and hiking route map on the spot sheet`.

## E · Review and finish

### Task E1: full verification
- Re-run all three baselines and the design-token test.
- Delete the scratch databases and dev entries.
- Update `CODEBASE_MAP.md` with the new files and routes.

### Task E2: `/code-review high`
- Write `review.md`. Critical findings block.
- Fix the Major findings in place.

### Task E3: PR
- Push `feat/trailheads` and open a PR against `main` covering backend, admin and app. The body lists:
  - the owner's open items: the Open-Meteo commercial-use question; device testing if they want it;
    deploying the backend before the build so `/trailheads` exists;
  - app build 49+.
- Do not merge or deploy.

## Baseline results

Recorded 2026-11-11 on `feat/trailheads` at 0fd0974.

- **backend:** `py_compile` is clean. The CI pytest list gives **1884 passed, 10 skipped, 2 failed**. Both
  failures are pre-existing and expected locally: `test_r2_client.py::test_config_checksums_only_when_required`
  and `test_r2_client.py::test_put_object_is_a_plain_put_with_no_crc_trailer`, the 2 R2 failures. The run
  used blank R2/Resend variables and no `GOYO_NEARBY_DEV_CA`.
- **admin_dashboard:** `npm run lint` is clean, `npm run build` passes, and Vitest gives **13 files and 102
  tests passed**.
- **flutter_app:** `flutter analyze --no-fatal-infos` finds no issues, and `flutter test` gives **1444
  passed**. The generated plugin files were restored afterwards.
