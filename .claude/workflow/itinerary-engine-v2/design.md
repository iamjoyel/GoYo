# Itinerary engine v2 — design

Phase 1 artifact · slug `itinerary-engine-v2` · 2026-08-21

## Problem

GoYo's itinerary builder does not plan a trip — it *sequences a list the user already made*. The
traveller hand-picks spots in wizard Q8, and `run_itinerary_engine` (backend/main.py:5050, ~300
lines) orders them with a greedy nearest-neighbour walk constrained by a daily window and a pace
limit. It never asks whether a place is worth visiting for this traveller, whether it is open when
the route arrives, whether the weather suits it, or whether a better-fitting place sits two streets
away. Its only quality signals are the star rating and a boolean interest match, and its only
real-world constraint is the touring window. There is one test.

The goal is a planning engine that answers the question the spec sets out: not "what are the best
places?" but "what are the best places **for this traveller, on this day, at these times, in this
area, under current conditions — and in what order?**"

## Approach

A deterministic multi-stage pipeline. No LLM: everything the spec describes — scoring, filtering,
routing, scheduling, validation, repair — is optimisation, and doing it in code makes it fast, free,
reproducible and unit-testable. Decided at the phase 1 gate.

### Where the engine lives

`backend/main.py` is already 8,086 lines. The new engine goes in a package, `backend/itinerary/`,
one module per stage, each a pure function over plain data structures wherever possible:

| Module | Responsibility |
|---|---|
| `requirements.py` | Wizard answers → a validated `TripRequirements` object |
| `discovery.py` | Candidate spots (GoYo) + support venues (OSM) |
| `enrichment.py` | Hours, duration, cost, category, weather suitability onto each candidate |
| `scoring.py` | Multi-factor relevance score — pure, no I/O |
| `filtering.py` | Hard exclusions (closed, unreachable, unsuitable) |
| `routing.py` | Day clustering + order optimisation (greedy seed, 2-opt improvement) |
| `scheduling.py` | Departure → travel → arrival → duration → next, with buffers |
| `validation.py` | Constraint checks against the built schedule |
| `repair.py` | Reorder / shorten / move / substitute / drop when validation fails |
| `weather.py` | Open-Meteo client + cache |
| `hours.py` | Per-weekday opening-hours model and "is it open at T" logic |

`main.py` keeps only the thin route handlers, which call `itinerary.plan(...)`.

### Discovery — the split decided at the gate

**GoYo places are the only source of sightseeing spots.** Curated, admin-reviewed content stays what
the itinerary is made of. **OSM/Overpass supplies only support venues** — restaurants and cafés for
meal legs, and accommodation where relevant. OSM never invents an attraction.

This matters for meals: today a meal is a generic 45-minute block with no location. It becomes a
real nearby venue chosen by proximity to where the traveller actually is at that hour, with its own
name and coordinates.

Overpass is rate-limited and occasionally slow, so venue lookups are cached per rounded
coordinate + radius, and a failed lookup degrades to today's generic meal block rather than failing
the build.

### Scoring — the heart of the change

`score(candidate, requirements, context) -> (float, reasons)` combining, each normalised to 0–1 and
weighted:

- **interest match** — candidate categories against the traveller's chosen interests
- **must-see** — an explicit override that pins a place in
- **quality** — the blended rating, with a confidence weight for low `num_ratings`
- **uniqueness** — favours places that are not near-duplicates of others already chosen
- **proximity / detour cost** — distance from the day's centroid and the detour it forces
- **opening-hour fit** — how much of the arrival window the place is actually open for
- **weather suitability** — outdoor categories penalised on a wet/cold forecast, indoor favoured
- **cost fit** — `is_paid` against the traveller's budget level
- **cluster fit** — how well it groups with other high scorers nearby

It returns **reasons alongside the number**, because the app needs to explain a choice ("open when
you arrive · matches your interest in nature · 6 min detour") and because an unexplainable score is
untestable in review.

### Routing and scheduling

Days are formed by geographic clustering rather than by walking greedily from the base; within a day
the order is a nearest-neighbour seed improved by 2-opt, keeping must-sees and time-window
feasibility. Scheduling then walks the ordered day computing departure → travel → arrival →
duration → next departure, adding explicit buffers: a time-of-day traffic factor, plus parking,
walking-from-parking, queueing (scaled by popularity), and meals. Buffers are named in the output so
the timeline can show *why* a gap exists.

### Validation and repair

Every scheduled item is checked against per-weekday opening hours, last admission, the day window,
and the traveller's constraints. On failure the repair ladder runs in order — reorder within the day,
shorten the visit to its minimum, move to another day, substitute the nearest comparable candidate,
drop with a stated reason — stopping at the first repair that validates. Anything dropped is
reported, never silently discarded.

## Data model changes

**Per-weekday opening hours.** The current single `opening_time`/`closing_time` pair cannot express
"closed Mondays", which makes hour-aware planning impossible. New `place_hours` table: one row per
place per weekday (`weekday` 0–6, `opens`, `closes`, `closed` flag), plus `last_admission_minutes` on
`places`. The existing columns stay and are treated as a fallback for places with no rows, so nothing
breaks during the transition, and admin gains a weekly-hours editor.

**No other schema change in phase 1.** Ticketing, accessibility, seasonality and crowd data have no
source; the scoring interface leaves named slots for them so they can be filled later without
reshaping the pipeline.

## External data

- **Open-Meteo** — free, keyless, 16-day forecast. Daily and hourly precipitation, temperature and
  wind by coordinate. Cached per (rounded coord, date); a failed call degrades to weather-neutral
  scoring rather than failing the build.
- **OSM/Overpass** — support venues only, as above. Already used for offline routing.
- **OSRM** — kept for travel times, as today. No live traffic; the traffic buffer is a static
  time-of-day factor and is labelled as an estimate, not presented as live.

## App changes (phase 1)

- **`itinerary_wizard.dart`** — Q8 stops being "pick your spots". The engine discovers and scores, so
  the step becomes *must-see* and *avoid* hints over a suggested set, with the auto-pick path
  removed. Existing inputs (pace, budget, interests, party, mobility/dietary, environments,
  structured/flexible, per-day windows) already map onto `TripRequirements` and stay.
- **`saved_page.dart`** — the day timeline gains per-stop *why chosen* reasons, named buffers,
  weather context for the day, and a visible list of anything the engine could not fit and why.
- **`itinerary_map_page.dart`** — meal legs become real venues with coordinates, so they get markers
  and appear in the route.

## Scope

**In scope (phase 1):** the pipeline through Itinerary Generation, the `place_hours` model and admin
editor, Open-Meteo, OSM meal venues, the three app pages above, and a real test suite.

**Out of scope (phase 2, agreed at the gate):** Plan A/B/C alternates, pre-trip verification
checklist, live monitoring during the trip, change detection and automatic re-optimisation. The
phase 1 output is shaped to accept them — plans carry a `schema_version` and each stage is callable
independently, so re-planning is a re-entry into the same pipeline rather than a second engine.

## Risks & unknowns

- **Old saved itineraries.** `SavedItinerary` stores plan JSON in the current shape. A new shape
  breaks history rendering. Mitigation: `schema_version` on every plan, the app renders v1 and v2,
  and no migration of stored trips.
- **An empty place table.** Production has zero approved places. The engine will correctly produce
  an empty plan with a clear reason; it cannot invent spots, by decision. This needs saying plainly
  in the UI rather than looking broken, and it means end-to-end testing needs seeded data.
- **Overpass rate limits and latency.** Meal-venue lookups can be slow or refused. Cached, and
  degrading to a generic meal block.
- **Build latency.** The pipeline does more work than the old greedy walk. Target: under ~2s for a
  5-day trip. Scoring is pure and cheap; the risk is network I/O (OSRM, Overpass, Open-Meteo), so
  those are batched and cached, and the budget is measured before the app pages are touched.
- **`main.py` at 8,086 lines** is a factor in every backend change here; the package split is partly
  to stop making that worse.
- **Weather accuracy beyond ~7 days** is poor. Trips planned further out score weather-neutral
  rather than pretending confidence.
