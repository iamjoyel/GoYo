# QA P2 fixes — task plan

Worktree `O:/GoYo App/.worktrees/qa-p2-fixes`, branch `fix/qa-p2-fixes`, from
`758091b chore(release): 1.0.0+36`.

## Baseline (recorded 2026-09-16, before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | CI list: `pytest test_connect_limits.py … test_app_home.py itinerary/ knowledge/` | **642 passed**, 192 warnings (deprecations, pre-existing) |
| flutter_app | `flutter analyze --no-fatal-infos` | **No issues found** |
| flutter_app | `flutter test` | **481 passed** |

Python is `O:/GoYo App/backend/venv/Scripts/python.exe` (the worktree has no
venv). Nothing below adds a top-level `test_*.py`, so the CI file list needs no
edit.

---

## A-03 — trip origin

### Task 1 — RED: `_build_area` reads an optional centre
- **Files:** `backend/itinerary/test_requirements.py` (area tests, after line 137)
- **Change:** three tests.
  `test_area_centre_comes_from_lat_lon` — area with `lat: 55.9533, lon: -3.1884`
  → `area.centre == (55.9533, -3.1884)`.
  `test_area_without_lat_lon_has_no_centre` — the default `_payload()` →
  `area.centre is None`.
  `test_an_unusable_centre_is_dropped_not_raised`, parametrised over: only `lat`;
  `None`s; strings; `True`; `nan`; `inf`; `lat 91`; `lon -181` → builds, and
  `area.centre is None`.
- **Verify:** `python -m pytest itinerary/test_requirements.py -q` → new tests
  fail with `AttributeError: 'Area' object has no attribute 'centre'`
- **Done when:** the failure is pasted and is that error, not a collection error.

### Task 2 — GREEN: `Area.centre` and `_build_area`
- **Files:** `backend/itinerary/types.py:21` · `backend/itinerary/requirements.py:142`
- **Change:** `Area` gains a last field `centre: tuple[float, float] | None = None`,
  with a comment saying it is the geocoder's representative point and why the
  bbox midpoint is not one. `_build_area` passes
  `centre=_build_area_centre(raw)`, a new helper that returns `(lat, lon)` only
  when both pass the module's existing `_is_finite_number` (line 266) and sit in
  range, else `None`. It never raises.
- **Verify:** `python -m pytest itinerary/ -q` → all pass.
- **Done when:** Task 1's tests pass and nothing else in `itinerary/` changed state.

### Task 3 — RED: the day starts at the area centre
- **Files:** `backend/itinerary/test_plan.py` (after
  `test_a_round_trip_return_is_not_labelled_start`, line ~1414)
- **Change:** using `_wide_area()`-style areas, `place_rows=[]`,
  `travel_fn=_fake_travel_fn`:
  `test_a_trip_with_no_start_location_starts_and_ends_at_the_area_centre` —
  bbox `(0, 0.5, 0, 0.5)`, `centre=(0.1, 0.1)`, no start/end location → day 1's
  first and last `stay` legs at `(0.1, 0.1)`.
  `test_with_no_centre_the_day_still_starts_at_the_bbox_midpoint` — same without
  a centre → `(0.25, 0.25)`. *(Regression guard: passes before and after.)*
  `test_an_explicit_start_location_still_beats_the_area_centre` — start at
  `(0.3, 0.3)` plus `centre=(0.1, 0.1)` → `(0.3, 0.3)`. *(Guard.)*
  `test_the_area_centre_never_moves_the_filtering_centre` —
  `_area_centre_and_max_detour_km` returns the identical tuple with and without
  a centre. *(Guard.)*
- **Verify:** `python -m pytest itinerary/test_plan.py -q -k "centre or midpoint"`
  → only the first test fails, at `(0.25, 0.25) != (0.1, 0.1)`.
- **Done when:** that one red assertion is pasted.

### Task 4 — GREEN: `plan_trip` uses the area centre as its origin
- **Files:** `backend/itinerary/plan.py` lines 162–171 and 230–233
- **Change:** after line 162, `origin = requirements.area.centre if
  requirements.area.centre is not None else centre`, with a comment on why
  filtering keeps the midpoint. Pass `origin` instead of `centre` at 171 and 232.
  Line 163 is untouched.
- **Verify:** `python -m pytest itinerary/ -q` → all pass.
- **Done when:** Task 3's red test is green and the three guards still pass.

### Task 5 — API contract: the endpoint carries the centre through
- **Files:** `backend/test_itinerary_plan_api.py` (after
  `test_valid_request_returns_a_schema_version_2_plan`, line ~184)
- **Change:** `test_the_day_starts_at_the_area_centre_the_client_sent` —
  `_KYOTO_AREA` plus `lat: 35.0116, lon: 135.7681`, one seeded place, no
  `start_location` → day 1's first leg is a `stay` at that point.
- **Verify:** `python -m pytest test_itinerary_plan_api.py -q` → all pass.
  Temporarily reverting Task 4's two call sites must make it fail — run that
  check, then restore.
- **Done when:** it passes with the fix and was seen to fail without it.

### Task 6 — RED: Flutter sends and restores the centre
- **Files:** `flutter_app/test/itinerary_plan_payload_test.dart` ·
  `flutter_app/test/base_location_test.dart` (the `areaFromPayload` group)
- **Change:** payload test `sends the area's own coordinates` — `areaLat:
  55.9533, areaLon: -3.1884` → `payload['area']['lat'/'lon']` match; `omits them
  when the area has none` → no `lat`/`lon` keys. Restore test `prefers the
  coordinates the payload carries` — payload area with `lat`/`lon` and a bbox →
  `area.lat/lon` equal the payload's, not the midpoint. The existing midpoint
  test stays, because it still describes payloads saved before this change.
- **Verify:** `flutter test test/itinerary_plan_payload_test.dart
  test/base_location_test.dart` → fails (unknown named parameter `areaLat`, and
  a midpoint mismatch).
- **Done when:** both failures are pasted.

### Task 7 — GREEN: payload builder, restore, Quick Build
- **Files:** `flutter_app/lib/itinerary_wizard.dart` (`buildItineraryPlanPayload`
  line 2042, its call at ~415) · `flutter_app/lib/models/itinerary_state.dart`
  (`areaFromPayload`, line 258) · `flutter_app/lib/saved_page.dart` (Quick Build
  payload, line 372)
- **Change:** `buildItineraryPlanPayload` takes optional `double? areaLat,
  double? areaLon` and writes `'lat': ?areaLat, 'lon': ?areaLon` into `area` —
  the null-aware entry syntax this file already uses for `day_locations`. The
  wizard call passes `s.areaLat` / `s.areaLon`. `areaFromPayload` reads
  `raw['lat']`/`raw['lon']` when both are finite numbers in range, else derives
  the midpoint exactly as now. Quick Build adds `'lat': ?(area['lat'] as num?)
  ?.toDouble()` and the same for `lon`. No `dart format`.
- **Verify:** `flutter analyze --no-fatal-infos` → no issues; the Task 6 command
  → all pass.
- **Done when:** analyzer is clean and Task 6 is green.

### Task 8 — Full suites against the baseline
- **Verify:** the backend CI command, `flutter analyze --no-fatal-infos`,
  `flutter test`.
- **Done when:** backend ≥ 642 + new tests, all passing; Flutter 481 + new tests,
  all passing; analyzer clean. Anything newly red stops here.

### Task 9 — Runtime reproduction, before and after
- **Setup:** copy `O:/GoYo App/backend/dev_local.db` (25 Edinburgh places,
  gitignored) into the worktree's `backend/`; run `dev_sqlite.py` there on
  port 8000. For **before**, run the same script from the main checkout on
  port 8001.
- **API proof:** POST one identical Quick-Build-shaped payload — the real
  `/api/app/areas/search?q=Edinburgh` result, lat/lon included — to both. Before:
  day 1 starts at the bbox midpoint (≈55.9114, −3.2622). After: at 55.9533,
  −3.1884. Repeat for **Glasgow** and **Manchester**.
- **Device proof:** debug APK built from the worktree with
  `--dart-define=GOYO_API_BASE=http://127.0.0.1:8000`, `adb reverse tcp:8000
  tcp:8000`, one emulator. Quick Build "Edinburgh" 3 days → first leg is short,
  and **Full** shows the start pin in the city centre. Then the wizard with the
  area as base, a **typed address** as base, and **Pick on the map** as base —
  each must start where chosen.
- **Logs:** logcat for Flutter exceptions and HTTP failures; backend console for
  tracebacks.
- **Done when:** before/after coordinates and screenshots are captured.

### Task 10 — Commit
- Backend (Tasks 1–5): `fix(itinerary): start trips at the area's own centre, not its bbox midpoint`
- Flutter (Tasks 6–7): `fix(flutter): send and restore the area's geocode point`
- Remove the copied `dev_local.db` and any scratch files before committing.
- **Done when:** `git status` is clean apart from the two commits.

---

A-06, A-01, A-08 and B-03 get their own sections here when A-03 is documented.

---

## A-06 — editing a trip deletes spots

Before-evidence (current app payload, local backend, 15-spot Edinburgh trip at
`balanced`): four single removals give 15 → 12 → 9 → 7 → 5, for every choice of
spot (first, a day-2 spot, a day-3 spot, the last); themes `None` after the
first edit. Removing the last spot with buffer 15 loses 2; with buffer 0, none.

### Task 11 — RED: requirements parse `day_place_ids` and `day_themes`
- **Files:** `backend/itinerary/test_requirements.py` (new `TestDayPlaceIds`
  after `TestDayLocations`)
- **Change:** absent → `[[]]*num_days` / `[None]*num_days`; round-trips ints per
  day; fewer lists than days are padded; a non-list raises `RequirementsError`;
  bools and non-ints inside are dropped; an id repeated across days keeps its
  first day only; themes: strings kept (stripped, capped at 80 chars), anything
  else → `None`, padded.
- **Verify:** `pytest itinerary/test_requirements.py -k DayPlaceIds` → fails with
  `AttributeError` on `day_place_ids`.

### Task 12 — GREEN: `TripRequirements` fields + parsers
- **Files:** `backend/itinerary/types.py` (`TripRequirements`, beside
  `day_locations`) · `backend/itinerary/requirements.py` (`_build_day_place_ids`,
  `_build_day_themes`, wired into `build_requirements`)
- **Verify:** `pytest itinerary/ -q` → all pass.

### Task 13 — RED: bucketing keeps each spot on its day
- **Files:** `backend/itinerary/test_plan.py` (after
  `test_respect_order_repair_reorder_is_logged_as_an_order_change`)
- **Change:** a 3-day `respect_order` trip with `day_place_ids` of 2/2/1 places
  schedules each place on the day it was sent for, all 5 kept; removing one id
  keeps the other 4 on their own days; a day sent with more ids than
  `pace_limit` keeps the first `pace_limit` and lists the rest in `unscheduled`
  with the existing pace-limit reason; `day_themes` sent are the plan's
  `day.theme`s. (No tail-truncation test: that case is already reported by
  `plan.py:378` — see the design correction.)
- **Verify:** `pytest itinerary/test_plan.py -k "day_place_ids or day_themes"`
  → the new tests fail; the four existing `respect_order` tests still pass.

### Task 14 — GREEN: `_order_preserving_day_buckets` and theme carry-over
- **Files:** `backend/itinerary/plan.py` (`_order_preserving_day_buckets`, and
  the `respect_order` branch of `plan_trip` that sets `day_themes`)
- **Verify:** `pytest itinerary/ -q` → all pass.

### Task 15 — API contract: a rebuild keeps every untouched spot
- **Files:** `backend/test_itinerary_plan_api.py`
- **Change:** seed places in two clusters; build a 2-day plan; rebuild with
  `respect_order`, `day_place_ids` from that plan minus one spot → every other
  spot is scheduled on its original day. Seen to fail with `day_place_ids`
  removed from the request.
- **Verify:** `pytest test_itinerary_plan_api.py -q`.

### Task 16 — RED: the rebuild helper replays the trip
- **Files:** `flutter_app/test/rebuild_base_test.dart` (new group)
- **Change:** a pure `rebuildTripFields(plan, stored, excludeSpotId)` returns
  `day_place_ids` grouped by day minus the excluded spot, `day_themes` from the
  plan, `must_see_ids` flattened in order, `extra_buffer_minutes` and `mode`
  copied from `stored` when present and **absent** when not, and `15` for the
  buffer only when there is no stored payload at all (legacy trips).
- **Verify:** `flutter test test/rebuild_base_test.dart` → fails (undefined).

### Task 17 — GREEN: helper + `_buildV2RebuildPayload` uses it
- **Files:** `flutter_app/lib/saved_page.dart` (new top-level helper beside
  `rebuildStartLocation` at ~3647; `_buildV2RebuildPayload` at ~2186)
- **Change:** `_buildV2RebuildPayload` spreads the helper's map in place of its
  own `orderedIds` walk, its `must_see_ids` and `extra_buffer_minutes` lines. No
  other field changes. No `dart format`.
- **Verify:** `flutter analyze --no-fatal-infos`; the Task 16 command passes.

### Task 18 — Full suites
- Backend CI list, `flutter analyze`, `flutter test`. Nothing newly red.

### Task 19 — Runtime: the chain again, with the fix
- `scratchpad/a06_chain.py balanced {first,day2,day3,last} send_day_ids` against
  the worktree backend → every round `OK`, themes kept.
- Device: rebuild the debug APK, Quick Build Edinburgh 3 days, then swipe-remove
  the first spot, a day-2 spot, a day-3 spot and the last spot in turn → the
  summary drops by exactly one each time, other spots stay on their days, themes
  stay, route times recalculate. Logcat and backend console clean.

### Task 20 — Commits
- `fix(itinerary): keep an edited trip's spots on the days they were on`
- `fix(flutter): rebuild an edited trip from its own days, themes and settings`
