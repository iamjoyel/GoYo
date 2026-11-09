# Travel needs — plan

Baseline: see "Baseline" at the end (recorded before any change).

The tasks are tightly coupled: one vocabulary module, read by two stages. So
they were built in this session in order, red then green, and not fanned out
to per-task subagents. Review is the `/code-review high` pass in phase 6.

### Task 1 — `itinerary/needs.py`: vocabulary and verdicts (red: `itinerary/test_needs.py`)
- **Files:** `backend/itinerary/needs.py` (new), `backend/itinerary/test_needs.py` (new)
- **Change:** `venue_verdict(venue, needs) -> (confirmed, unknown, refused)`;
  `rank_venues(venues, needs, lat, lon)`; `spot_unverified(candidate, req)`;
  `summarise(req, days) -> list[{need,status,note}]`; constants
  `MAX_WALK_LEG_KM`, `MAX_WALK_DAY_KM`.
- **Verify:** `pytest itinerary/test_needs.py`
- **Done when:** `limited` and a missing tag never count as yes, and `no` always refuses.

### Task 2 — `osm_venues._to_venue` keeps the tags
- **Files:** `backend/itinerary/osm_venues.py`, `backend/itinerary/test_osm_venues.py`
- **Change:** the venue dict gains `wheelchair` and `diet` (a dict of the
  `diet:*` tags), raw values only.
- **Verify:** `pytest itinerary/test_osm_venues.py`

### Task 3 — `scheduling.build_day` applies needs (red: `itinerary/test_scheduling.py`)
- **Files:** `backend/itinerary/scheduling.py`, `backend/itinerary/types.py` (`Leg.mode`, `Leg.unverified_needs`)
- **Change:** walking cap with a transit switch and a day warning; the meal
  venue chosen by `rank_venues`, with the leg note and `unverified_needs`;
  spot legs flagged; one day warning for meals left unconfirmed.
- **Verify:** `pytest itinerary/test_scheduling.py`

### Task 4 — `plan.py` summary (red: `itinerary/test_plan.py`)
- **Files:** `backend/itinerary/plan.py`
- **Change:** `summary["needs"] = needs.summarise(...)` when any need is set.
  Each need's plan differs from the no-need plan where data allows.
- **Verify:** `pytest itinerary/`

### Task 5 — main.py venue limit (red: `test_itinerary_plan_api.py`)
- **Files:** `backend/main.py` (`plan_itinerary` venue_fn, CRLF preserved)
- **Change:** when a diet or wheelchair need is set, take the whole cached result, not five.
- **Verify:** `pytest test_itinerary_plan_api.py`

### Task 6 — app notes popover (apple-design skill first)
- **Files:** `flutter_app/lib/saved_page.dart` (`_tripNotes`, `getTravelIcon`/`formatTravelMode` add `transit`)
- **Verify:** `flutter analyze --no-fatal-infos`, `flutter test`

### Task 7 — docs
- `backend/itinerary/__init__.py` docstring, `CODEBASE_MAP.md` package line.

## Baseline (cac565f, before any change)

The whole `ci-backend.yml` pytest list (SQLite, `GOYO_SEED_SAMPLE=0`, R2 and
Resend blanked): **1699 passed, 9 skipped, 0 failed** in 21 min. The two
expected R2 failures did not appear on this machine.
