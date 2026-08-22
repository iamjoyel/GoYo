# Itinerary engine v2 — plan

Phase 3 artifact · branch `feat/itinerary-engine-v2` · worktree `.worktrees/itinerary-engine-v2`

## Phase 2 baseline — recorded 2026-08-21, GREEN

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | `pytest test_itinerary_engine.py test_connect_limits.py -q` | **59 passed**, 78 warnings |
| flutter_app | `flutter analyze --no-fatal-infos` | No issues found |
| flutter_app | `flutter test` | **178 passed** |
| admin_dashboard | `npm run lint` / `npm run build` | clean / built in 773ms |

Pre-existing and **not regressions**: `datetime.utcnow()` deprecation warnings across the backend
suite, and 59 outdated-but-pinned Flutter packages.

**Backend deps live in the main checkout's venv.** The worktree has no venv of its own; run backend
commands as:

```bash
"O:/GoYo App/backend/venv/Scripts/python.exe" -m pytest -q
```

## Standing rules

- Surgical diffs; never reformat a file.
- **The engine goes in `backend/itinerary/`, never into `main.py`** — that file is 8,086 lines and
  this feature must not make it worse. `main.py` gets thin route handlers only.
- Every pipeline stage that can be a pure function must be one, and must be unit-tested. Network I/O
  lives only in `weather.py`, `osm_venues.py` and the existing OSRM/Nominatim helpers.
- **Every external call degrades, never fails the build.** No weather → score weather-neutral. No
  Overpass → generic meal block. No OSRM → haversine estimate. A traveller must always get a plan.
- Any UI work invokes the `anthropic-skills:apple-design` skill first; popovers, not bottom sheets.
- Plans carry `schema_version`. v1 plans already in `saved_itineraries` must keep rendering.

---

# Stage A — foundation and data model

Mergeable on its own. No behaviour change to the existing engine.

### A1 — Package skeleton and shared types
- **Files:** `backend/itinerary/__init__.py`, `backend/itinerary/types.py` (both new)
- **Change:** dataclasses for `TripRequirements`, `Area`, `Candidate`, `ScoredCandidate`, `Leg`,
  `Day`, `Plan`. `Plan.schema_version = 2`. No logic, no imports from `main.py` (the package must be
  importable without booting the app — that is what makes it testable).
- **Verify:** `python -c "import itinerary; print(itinerary.__name__)"` from `backend/`.
- **Done when:** the package imports standalone.

### A2 — RED: weekly opening-hours spec
- **Files:** `backend/itinerary/test_hours.py` (new)
- **Change:** spec `WeeklyHours` against a module that does not exist. Cover: a place open
  09:00–17:00 Mon–Fri and closed at weekends; `is_open_at(weekday, minute)` on both sides of every
  boundary; a place spanning midnight (22:00–02:00); `is_24_hours`; **legacy fallback** — a place
  with no weekly rows uses the old `opening_time`/`closing_time` for every day; a place with neither
  is treated as unknown (not as closed — refusing to schedule everything with missing data would
  empty most plans); `last_admission_minutes` shifting the effective close.
- **Verify:** pytest fails on the missing import.
- **Done when:** red, captured.

### A3 — GREEN: `hours.py`
- **Files:** `backend/itinerary/hours.py` (new)
- **Change:** implement to satisfy A2. Pure — takes plain rows, no DB session.
- **Verify:** the A2 spec passes; existing 59 still pass.

### A4 — `place_hours` table and migration
- **Files:** `backend/main.py` (models section near `Place`, ~line 645; migration block)
- **Change:** `PlaceHours` model (`place_id` FK, `weekday` 0–6, `opens`, `closes`, `closed` bool) and
  `last_admission_minutes` on `places`. Add the idempotent `ALTER`/create following the existing
  migration pattern in this file — find it and copy it exactly rather than inventing one. Legacy
  `opening_time`/`closing_time` stay untouched as the fallback.
- **Verify:** boot the app against a copy of `goyo.db`; confirm the table exists and existing place
  reads are unaffected. Re-run the backend suite.
- **Done when:** migration is idempotent (run twice, no error).

### A5 — Admin API for weekly hours
- **Files:** `backend/main.py` (admin routes near the existing place admin endpoints)
- **Change:** `GET /api/admin/places/{id}/hours` and `PUT /api/admin/places/{id}/hours` taking seven
  rows. Validate `HH:MM` and that `closes > opens` unless the row spans midnight.
- **Verify:** round-trip a save and re-read via the running app.

### A6 — Admin weekly-hours editor
- **Files:** `admin_dashboard/src/` — the place edit form (locate it; do not restructure the page)
- **Change:** a seven-row editor (day, open, close, closed toggle) wired to A5, shown alongside the
  existing single-window fields with a note that weekly hours take precedence.
- **Verify:** `npm run lint`, `npm run build`; save and reload a place's hours in the browser pane.

### A7 — Area search endpoint
- **Files:** `backend/main.py` (near `/api/app/geocode`, ~line 6435)
- **Change:** `GET /api/app/areas/search?q=` returning up to 8 candidates, each
  `{name, osm_type, osm_id, bbox, spot_count}`. Reuse `geocode_area_candidates`,
  `_places_in_bbox`, `fetch_area_polygon` and `point_in_area` — they already exist for country
  filtering; do not write a second geocoder. `spot_count` = approved GoYo places inside the boundary.
- **Why `spot_count` matters:** production has zero approved places, so the picker must show how many
  spots an area actually has instead of letting someone plan a trip to an empty area.
- **Verify:** `curl "…/api/app/areas/search?q=Edinburgh"` returns candidates with counts; a nonsense
  query returns an empty list, not a 500.

---

# Stage B — external data

### B1 — Weather client and suitability
- **Files:** `backend/itinerary/weather.py`, `backend/itinerary/test_weather.py` (new)
- **Change:** Open-Meteo daily+hourly forecast by coordinate and date range (free, keyless), cached
  per (rounded coord, date), with a hard timeout. Pure `suitability(category_names, day_weather)`
  returning 0–1 — outdoor categories penalised by precipitation and wind, indoor favoured. Tests
  cover the pure function and the degrade path with a stubbed fetcher; **no live network in tests**.
- **Verify:** tests pass offline.
- **Done when:** a failed/timed-out fetch yields weather-neutral scoring, never an exception.

### B2 — OSM support venues
- **Files:** `backend/itinerary/osm_venues.py`, `backend/itinerary/test_osm_venues.py` (new)
- **Change:** Overpass query for `amenity=restaurant|cafe|fast_food` within a radius of a point,
  returning name/coords/cuisine. Reuse the existing `OVERPASS_URLS` fallback list and its politeness
  headers (~`main.py:3050`). Cached per rounded coord+radius. Tests parse a captured fixture
  response — no live calls.
- **Done when:** an Overpass failure returns `[]` and callers fall back to a generic meal block.

---

# Stage C — the pipeline

Each task is TDD: spec first, then implement. All pure unless noted.

### C1 — `requirements.py`
Wizard payload → `TripRequirements` (area, dates, per-day windows, start/end locations, pace,
travel mode, budget, interests, party, mobility/dietary, must-see, avoid, meals, free-time ratio).
Validates and normalises; rejects impossible input (end before start) with a clear message.

### C2 — `discovery.py`
Approved GoYo places inside the area polygon (bbox prefilter, then `point_in_area`), minus `avoid`,
always including `must_see`. Returns `Candidate`s. Takes places as an argument — no DB session — so
it is testable.

### C3 — `enrichment.py`
Attach to each candidate: weekly hours (A3), visit duration from category
`default_spending_minutes`, cost from `is_paid` + budget, category names, rating with a confidence
weight for low `num_ratings`, and the day's weather suitability (B1).

### C4 — `filtering.py`
Hard exclusions with a recorded reason each: closed for the whole reachable window, outside the
area, beyond a max detour from the day's centre, cost above budget, conflicting with a stated
mobility/dietary constraint. Must-sees are exempt from soft exclusions but still reported if
genuinely impossible.

### C5 — `scoring.py`
`score(candidate, requirements, context) -> (float, reasons)` over the weighted factors in the design
doc. Tests assert **ordering properties**, not magic numbers: an interest match outranks an equal
place without one; a closed-on-arrival place scores below an open one; a wet forecast reorders
outdoor below indoor; a near-duplicate scores below the first of its kind. Weights live in one
documented constant block.

### C6 — `routing.py`
Cluster candidates into days by geography, then order each day: nearest-neighbour seed improved by
2-opt, preserving must-sees and time-window feasibility. Deterministic for a given input.

### C7 — `scheduling.py`
Walk each ordered day: departure → travel → arrival → duration → next departure. Buffers are
**named and itemised** in the output — `traffic` (time-of-day factor, labelled an estimate),
`parking`, `walk`, `queue` (scaled by popularity), `meal`. Meal legs resolve to a B2 venue near the
traveller's position at that hour, falling back to a generic block.

### C8 — `validation.py`
Check the built schedule: opening hours per weekday, last admission, day window, pace limit, travel
feasibility. Returns structured violations, never throws.

### C9 — `repair.py`
The ladder, in order, stopping at the first repair that validates: reorder within day → shorten to
the category minimum → move to another day → substitute the nearest comparable candidate → drop with
a reason. Every repair is recorded so the UI can show what changed and why.

### C10 — `plan.py`
Orchestrates C1→C9 and returns a `Plan` with `schema_version: 2`, the days, the itemised buffers,
per-stop reasons, the unfitted list with reasons, and the repair log. Integration tests over a
fixture set of places assert end-to-end properties (every stop open on arrival; no day exceeds its
window; must-sees present or explicitly explained).

### C11 — API wiring
`POST /api/app/itinerary/plan` in `main.py` calling `itinerary.plan(...)` — a thin handler that
loads places and delegates. **`/itinerary/build` keeps working unchanged** so the shipped app is not
broken mid-rebuild.

### C12 — Latency budget
Measure a 5-day plan end to end. Target < 2s warm. If exceeded, batch/cache the network stages before
any app work starts — do not push the cost onto the UI.

---

# Stage D — the app

### D1 — Area selector
New wizard step: type a place, pick from `/api/app/areas/search` results showing **name + spot
count**. Stores `area` in `itinerary_state`. Replaces the app's direct Nominatim call in
`itinerary_wizard.dart:207` — the request goes through GoYo's backend and therefore the pinned
client.

### D2 — Q8 becomes must-see / avoid
The spot picker stops being "choose everything". It shows engine suggestions for the chosen area;
the traveller may pin must-sees and exclude places. `autoPickSpots` / `_bestRandomPicks` are removed
— the engine does that job now.

### D3 — `itinerary_state.dart`
Add `area`, `mustSee`, `avoid`; keep existing fields. Parse plan v2.

### D4 — Timeline
`saved_page.dart` day timeline shows per-stop reasons, itemised buffers, a day weather line, and a
visible "couldn't fit" section with reasons.

### D5 — Map
`itinerary_map_page.dart` renders meal venues as their own markers now that they have coordinates.

### D6 — v1/v2 compatibility
Stored v1 plans keep rendering. A test opens a v1 fixture and asserts the timeline builds.

---

## Merge points

Stages A, B, C and D are each independently mergeable and verifiable. A and B change nothing a
traveller sees; C adds an endpoint nothing calls yet; D switches the app over. If the work is
interrupted, `main` is never left half-rebuilt.
