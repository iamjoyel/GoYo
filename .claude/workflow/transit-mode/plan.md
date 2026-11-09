# Public transit mode — plan

Baseline (2026-11-09, origin/main cac565f): see the bottom of this file.

Backend first, then the app. Each task is red → green.

### Task 1 — mode vocabulary and refusal (pytest, red first)
- **Files:** `backend/itinerary/test_requirements.py` (TestEnumFallbacks + the
  contract test), `backend/itinerary/requirements.py` (`_TRAVEL_MODE_VALUES`
  block, new `_build_travel_mode`, the `travel_mode=` line of `build_requirements`)
- **Change:** canonical `("driving","transit","walking","cycling")`, alias
  `{"bus": "transit"}`; missing/None → `driving`; anything else →
  `RequirementsError` naming the accepted values. Replace
  `test_unknown_travel_mode_falls_back_to_default` (it pinned the bug).
- **Verify:** `pytest itinerary/test_requirements.py -q`
- **Done when:** bus → transit, "teleport" / 7 / "" raise, None → driving.

### Task 2 — honest travel times (pytest, red first)
- **Files:** new `backend/itinerary/travel_time.py`, new
  `backend/itinerary/test_travel_time.py`
- **Change:** `minutes_for(mode, road_km, routed_driving_minutes=None)`;
  driving uses OSRM's minutes when given else 45 km/h; walking 4.5 km/h;
  cycling 15 km/h; transit `min(walk, 10 + km/18 h)`; unknown mode raises
  `ValueError`. `TRANSIT_NOTICE` constant.
- **Verify:** `pytest itinerary/test_travel_time.py -q`

### Task 3 — routing adapter + response (pytest, red first)
- **Files:** new `backend/test_travel_modes_api.py` (+ CI list in
  `.github/workflows/ci-backend.yml`), `backend/main.py` `_fetch_route_info`
  and `plan_itinerary` (CRLF — edit with the Edit tool only)
- **Change:** OSRM always asked for the `driving` profile (the only one it
  serves); its distance used for every mode, its duration only for driving;
  everything else from `travel_time.minutes_for`. Plan summary gains
  `travel_mode`, and `travel_notice` for transit. A bad mode → 400.
- **Verify:** `pytest test_travel_modes_api.py test_itinerary_plan_api.py -q`

### Task 4 — wizard sends `transit` and says it is an estimate (flutter, red first)
- **Skill:** `anthropic-skills:apple-design` (loaded). No sheets; `SoftChip`,
  `SoftNotice.info`.
- **Files:** new `flutter_app/test/travel_mode_choice_test.dart`,
  `flutter_app/lib/itinerary_wizard.dart` (the "Getting around" Wrap at
  ~1726 → public `TravelModeChoice`; `_budgetSummary` label map)
- **Verify:** `flutter test test/travel_mode_choice_test.dart`

### Task 5 — timeline and summary stop saying "drive" (flutter, red first)
- **Files:** same test file, `flutter_app/lib/saved_page.dart`
  (`getTravelIcon`, `formatTravelMode`, `_buildTimelineTravelBadge`,
  `_buildTripSummaryCard`)
- **Change:** top-level `legTravelMode(leg, summary)`: the leg's own mode, else
  the plan's `summary.travel_mode`. `transit` → bus icon, "transit". Summary
  card shows `summary.travel_notice` when present.
- **Verify:** `flutter test test/travel_mode_choice_test.dart`

### Task 6 — full checks, review, PR
- backend CI list, `flutter analyze --no-fatal-infos`, `flutter test`,
  `/code-review high`, `git restore` generated plugin files, commit via
  `git commit -F`, PR against main. No merge, no deploy.
