# Trailheads & hiking routes: design

## Problem

A hill spot such as Salisbury Crags or Arthur's Seat is a coordinate on a summit. Today the spot card's
only Navigate button sends the traveller to that summit pin in Google Maps, which routes them by road to
the nearest point it can reach. That might be a car park on the wrong side of the hill, or nowhere useful
at all. A traveller needs to know where the walk starts, how far it is and how long it takes, and then
follow the path. Check-in and XP stay exactly as they are: they are earned at the spot's own coordinates.

## Owner decisions (AskUserQuestion, 2026-11-11)

- **Route paths:** the admin panel gets a Hiking Routes section that imports the available OpenStreetMap
  footpaths automatically. GPX upload, pasted coordinates and drawing a line on a map are the fallbacks.
  Admin-verified paths are saved in the database, and the app draws them from the selected trailhead to
  the spot.
  - **Distance** is measured from the path's coordinates.
  - **Elevation gain** is the sum of the uphill steps, using the GPX's own heights when it has them and a
    free terrain dataset when it does not.
  - **Time** uses 4.5 km/h as the base pace, plus extra time for climbing and for difficult terrain.
- **No difficulty label on the card.** The "Easy access" text in the mock-up is dropped.
- **"See all trailheads"** opens a popover list. **"View Routes"** and the map thumbnail open a
  full-screen map page.
- **Stage 1 hands off to Google Maps** for directions to the trailhead, the way Navigate works today.
  **Stage 2** is the GoYo map page: the route line and the traveller's live position. **Stage 3** is the
  existing slide-to-complete, unchanged.

## Approach

### Data: two new tables and one new column

- `places.trailheads_enabled`: Boolean, default False. It goes in `_ADDITIVE_COLUMNS`.
- `trailheads`: `id`, `place_id` (FK, cascade), `name`, `description`, `latitude`, `longitude`,
  `is_recommended`, `sort_order`, `created_at`, `updated_at`.
- `hiking_routes`:
  - `trailhead_id` (FK, cascade), `name`, `is_primary`, `sort_order`;
  - `source`: `osm` | `gpx` | `pasted` | `drawn`;
  - `terrain`: `normal` | `rough` | `very_rough`;
  - `path`: JSON text of `[[lat, lon, ele|null], ...]`;
  - `distance_m`, `elevation_gain_m` (nullable), `duration_min` (nullable);
  - `created_at`, `updated_at`.
  - Both new tables come from `create_all` under the schema lock. Neither goes in `_ADDITIVE_COLUMNS`.

### Pure package `backend/trails/`

It follows doctrine rule 1: no FastAPI, SQLAlchemy or Pydantic, and the network arrives as an injected
`http_get`. It needs its own Dockerfile COPY.

- `geometry.py`: haversine path length, Douglas-Peucker simplification (about 3 m tolerance, at most
  2,000 stored points), resampling for elevation lookups, and elevation gain. Gain sums the positive
  deltas over a smoothed profile with a 2 m hysteresis, so DEM noise on flat ground does not add up to
  phantom climb.
- `timing.py`:
  - `minutes = (km / 4.5 × 60 + gain_m / 10) × terrain_factor`. The climb term is Naismith's rule,
    10 min per 100 m of ascent. Descent is ignored, as in Naismith.
  - The terrain factors are normal 1.0, rough 1.2 and very_rough 1.5.
  - When the gain is unknown the time is **None**, never the flat-ground figure: recurring bug shape 1.
    The card then shows only the distance.
- `elevation.py`:
  - Looks up heights in the Open-Meteo Elevation API: free, no key, Copernicus DEM 90 m, 100 points per
    call.
  - A path is sampled every ~25 m, capped at 300 samples (3 calls).
  - Any failure returns None, so the route still saves without a time and the admin sees a retry.
  - GPX heights are used when every point has one.
- `osm_path.py`, the automatic import:
  - Fetches the walkable OSM ways in a box around the trailhead and the spot from Overpass, using the
    same mirrors as the planner.
  - Ways counted: footway, path, track, steps, bridleway, pedestrian, living_street, residential, service
    and unclassified. Anything tagged `foot=no` or `access=private` is skipped.
  - Builds a node graph and runs Dijkstra between the nodes nearest the two ends.
  - Edge cost is the length times a preference weight: footpaths 1.0, minor roads 1.3. Each segment's
    terrain is derived from `sac_scale`, `highway=steps` and `surface`. The route's terrain is the
    roughest stretch longer than 100 m.
  - If no connected path exists, or either end is more than 150 m from the network, it returns a named
    reason ("No mapped footpath reaches the spot"), not a guess. The admin then uses a fallback.
- Import is **preview only**: nothing is stored until the admin presses Save. That press is the
  "verified" step.

### Backend routes in `main.py`

- **App:** `GET /api/app/places/{id}/trailheads`.
  - Visibility follows the hours route: approved spots for everyone, a pending spot only for whoever
    submitted it.
  - The response is `{trailheads: [{id, name, description, latitude, longitude, is_recommended,
    routes: [{id, name, is_primary, distance_m, elevation_gain_m, duration_min, path: [[lat, lon], ...]}]}]}`.
  - The list is empty when the spot has trailheads switched off.
- `PlaceSchema` gains `trailheads_enabled`. The app asks for trailheads only when it is true, so spots
  without trailheads make no extra request. The places ETag is a hash of the body, so a toggle reaches
  clients on their next revalidation.
- **Admin, all behind the existing admin guard:**
  - `GET`/`POST /api/admin/places/{id}/trailheads`
  - `PUT`/`DELETE /api/admin/trailheads/{tid}`
  - `POST /api/admin/trailheads/{tid}/routes`
  - `PUT`/`DELETE /api/admin/routes/{rid}`
  - `POST /api/admin/trailheads/{tid}/routes/osm-preview`, which returns the path and its stats
  - `POST /api/admin/routes/preview`, which takes points from GPX, a paste or a drawing and returns the
    simplified path plus distance, gain and time.
  - Making one trailhead recommended un-marks the others. The same goes for a route's `is_primary`
    within its trailhead.
- Request points use the `Latitude`/`Longitude` types, so NaN is refused (bug shape 9). Each request is
  capped at 20,000 points, inside the 2 MB JSON limit.
- **GPX is parsed in the admin's browser** with `DOMParser` into a point list. The server never parses
  uploaded XML, so there is no XXE or entity-expansion surface.
- `trailheads_enabled` travels with the existing place create/update. The update keeps
  `exclude_unset`, so an older dashboard that doesn't send the field changes nothing.
- **No trailhead or route route ever writes `places.latitude`/`longitude`.** A test pins this. Check-in
  (`claim_place_visit`) is untouched. A test proves that a claim made at a trailhead is refused as too
  far, and one made at the spot still passes.

### Admin, on the Locations page's place modal

- An "Enable trailheads" checkbox, saved with the spot.
- A **Trailheads** panel that appears when editing a saved spot. A new spot shows "Save the spot first
  to add trailheads", the same rule as weekly hours.
  - Each trailhead can be added, edited and deleted, with a name, a description, a latitude and a
    longitude.
  - A radio button picks the recommended trailhead.
  - Delete asks first, through `ConfirmDialog`.
  - The panel uses the hours panel's load-sequence guard and `LoadError` retry.
- Each trailhead lists its routes: name, distance, climb, time and a main-route star. "Add route" opens a
  **route editor** modal with a Leaflet map (`leaflet` + `react-leaflet`, new dependencies, loaded lazily
  so the rest of the panel stays light). It has four tabs:
  - **Import from OpenStreetMap**
  - **Upload GPX**
  - **Paste coordinates**: one `lat, lon` per line, or a GeoJSON LineString.
  - **Draw**: click to add points, and undo.

  Every tab shows a preview on the map (trailhead marker, spot marker, line) with its stats and a
  terrain picker before Save. An existing route can be renamed, have its terrain changed, or be
  replaced with a new path.
- **CSP:** `admin_dashboard/public/_headers` `img-src` gains `https://tile.openstreetmap.org` for the map
  tiles. Nothing else is widened; the OSM and elevation calls go through the backend.

### App, in `place_sheet.dart`

The sheet gets a few lines of wiring, with the UI in new files, following the apple-design skill and
`soft.dart`.

- `models/trailhead.dart`: `Trailhead` and `HikingRoute` with a defensive `tryParse`.
- `fetchTrailheads(placeId)`: memory-only `ApiCache` with a 1 h TTL, the same as hours.
- `widgets/trailhead_section.dart`, the section from the mock-up:
  - the "Trailhead" heading with a hiking icon;
  - a `SoftSurface` card holding the "Recommended Trailhead" pill, the name and the description;
  - a thumbnail that paints the **real** path shape with `CustomPaint`: no tiles and no network;
  - "1.1 km to spot · 18 min walk", or only "1.1 km straight line" when there is no route or no time;
  - **Navigate to Trailhead**, which uses `openInMaps(mapsSearchUri(...))`, the existing launcher;
  - **View Routes**;
  - a "N trailheads available · See all trailheads ›" row when there is more than one, which opens an
    `ActionPopover` list with a check mark on the selected one.

  The section sits below the description and above the slide-to-complete bar. The card shows the chosen
  trailhead (the recommended one at first) and its primary route.
- `trailhead_map_page.dart`, the full screen:
  - a `FlutterMap` with OSM tiles, as the itinerary map uses;
  - the route polyline, or a dotted straight line when the trailhead has no route;
  - a start marker, the spot pin, and the traveller's live position, using `location_access`, which
    stops when the page is popped;
  - route chips when the trailhead has several routes;
  - a Navigate-to-Trailhead button;
  - fit to bounds.
- A spot with trailheads off, or with none, looks and behaves exactly as today. The round Navigate
  button, the slide-to-complete bar and the "Get within 150 m" line do not change.

## Scope

**In:** everything above, in one PR against `main`.

**Out:**
- in-app turn-by-turn directions;
- offline caching of routes;
- trailheads on the itinerary planner;
- user-submitted trailheads;
- a difficulty label on the card;
- updating the Play/App Store listing copy.

## Touched surfaces

- **backend:** `main.py` (models, `_ADDITIVE_COLUMNS`, schemas, routes), the new `trails/`, the
  `Dockerfile`, the new tests, `ci-backend.yml`.
- **admin_dashboard:** `Locations.tsx`, a new `components/TrailheadsPanel.tsx`,
  `components/RouteEditor.tsx`, `lib/gpx.ts` (the parser), `api` client methods, Vitest tests,
  `package.json`, `public/_headers`.
- **flutter_app:** `place_model.dart` (`trailheadsEnabled`), the new model, section, map page and fetch;
  a few lines in `place_sheet.dart`; tests.

## Risks and unknowns

- **Overpass and Open-Meteo are admin-time only.** The app never waits on them. If they are down the
  admin falls back to GPX, a paste or a drawing, and a route without a time is still useful.
- **Open-Meteo's terms:** free for non-commercial use. GoYo's few hundred calls a month are tiny, but if
  GoYo counts as commercial it may need their paid tier or a self-hosted DEM. I'll flag this, not decide
  it.
- **Path size:** at most 2,000 points (~40 KB) per route. Trailheads load only when a sheet opens for a
  spot that has them switched on.
- **Leaflet adds ~150 KB** (about 40 KB gzipped) to the admin, loaded only when the route editor opens.
- **OSM graph quality:** a mapped path that is really closed, or a gap in the network, gives a wrong or
  missing route. That is why the admin previews every route before saving.
- **Ships to travellers in build 1.0.1+49 or later.** The backend and admin go out when the owner deploys.
