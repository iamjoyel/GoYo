# Trip quality — plan (Phase A)

Baseline recorded on `feat/trip-quality` @ 9738877, before any edit:

| Check | Result |
|---|---|
| `python -m py_compile main.py` | OK |
| `pytest test_connect_limits.py test_place_hours_api.py test_itinerary_plan_api.py itinerary/ -q` | **346 passed** |
| `flutter analyze --no-fatal-infos` | **No issues found** |
| `flutter test` | **220 passed** |

No pre-existing failures. Anything red later is a regression.

Backend first throughout, so the tree compiles after every task.

---

### Task 1 — Travel legs carry a real distance
- **Files:** `backend/itinerary/types.py`, `backend/itinerary/scheduling.py`, `backend/itinerary/test_scheduling.py`
- **Change:** add `distance_km: float | None = None` to `Leg`; set it where the travel leg and its
  `"N km by X (estimate)"` note are built, from the same figure the note already prints.
- **Verify:** `pytest itinerary/test_scheduling.py -q`
- **Done when:** a travel leg exposes the distance as a number, not only inside prose.

### Task 2 — The travel card shows distance, and "walkable" means walkable
- **Files:** `flutter_app/lib/saved_page.dart:2823`, `flutter_app/test/travel_badge_test.dart` (new)
- **Change:** render `5.5 km · 10 min drive` from real fields. Replace the hardcoded `'walkable'`
  at :2878 with a chip shown only when `distanceKm != null && distanceKm <= 1.2` and the mode is
  not already walking.
- **Verify:** `flutter test test/travel_badge_test.dart`
- **Done when:** the chip is absent on a 5.5 km drive and present on a 300 m hop.

### Task 3 — Days are allocated fairly
- **Files:** `backend/itinerary/plan.py:368` `_cluster_into_days`, `backend/itinerary/test_plan.py`
- **Change:** after clustering, move candidates from oversubscribed buckets to starved ones,
  nearest-bucket-first, until no day sits below `pace_limit` while another has spares.
- **Verify:** `pytest itinerary/test_plan.py -q`
- **Done when:** 9 places over 3 days at pace 5 no longer yield 2 / 5 / 2.

### Task 4 — Surplus time: longer visits
- **Files:** `backend/itinerary/expansion.py` (new), `backend/itinerary/test_expansion.py` (new)
- **Change:** `surplus_minutes()` and `stretch_visits()` — pure functions. Stretch each stop from
  its category baseline toward a per-category reasonable maximum, proportionally, never past it.
- **Verify:** `pytest itinerary/test_expansion.py -q`
- **Done when:** three 60-minute stops in a 9-hour window come back longer, and capped.

### Task 5 — Surplus time: breaks, meals, flex
- **Files:** `backend/itinerary/expansion.py`, `types.py` (`Leg.kind == "break"`), `test_expansion.py`
- **Change:** after stretching, add a break attached to a stop, then meal time, then a closing
  flex block. **Never adds a place.**
- **Verify:** `pytest itinerary/test_expansion.py -q`
- **Done when:** leftover time becomes breaks and flex, and the spot list is byte-identical.

### Task 6 — Wire expansion into the pipeline
- **Files:** `backend/itinerary/plan.py`, `types.py` (`TripRequirements.fill_strategy`), `test_plan.py`
- **Change:** call expansion after routing and **before** `validation.validate_day`, so repair
  still has the last word. Default `fill_strategy="expand"`.
- **Verify:** `pytest itinerary/ -q`
- **Done when:** a day ends near its window close, with the same places it started with.

### Task 7 — Short-trip notice
- **Files:** `backend/itinerary/plan.py`, `backend/itinerary/test_plan.py`
- **Change:** when fewer days have content than were requested, append a plain sentence to
  `repairs` naming how many days the area fills. Dates are never trimmed.
- **Verify:** `pytest itinerary/test_plan.py -q`
- **Done when:** a 5-day request over a 2-day area keeps 5 days and says so.

### Task 8 — Quick build ranks on prominence
- **Files:** `backend/itinerary/types.py` (`TripRequirements.mode`), `scoring.py`, `test_scoring.py`
- **Change:** under `mode="quick"`, redistribute the inert `interest` + `must_see` weight to a
  `prominence` factor built from rating confidence, volume, category standing and uniqueness.
  Tests assert ordering only, never floats.
- **Verify:** `pytest itinerary/test_scoring.py -q`
- **Done when:** a well-established landmark outranks a thinly-rated 5.0 under `quick`.

### Task 9 — The app asks for quick mode
- **Files:** `flutter_app/lib/saved_page.dart` `_quickBuildItinerary`
- **Change:** send `'mode': 'quick'`.
- **Verify:** `flutter analyze --no-fatal-infos`
- **Done when:** the quick-build payload carries the mode; the wizard's does not.

### Task 10 — Travel preferences: storage
- **Files:** `backend/main.py` (`User.pref_interests` / `pref_dietary`, travel-prefs GET/PUT),
  `backend/test_travel_prefs.py` (new)
- **Change:** copy the `_prefs_payload` + notification-prefs shape at :2721 exactly.
- **Verify:** `pytest test_travel_prefs.py -q`
- **Done when:** preferences round-trip for a signed-in user.

### Task 11 — Travel preferences: client
- **Files:** `flutter_app/lib/services/settings_service.dart`,
  `flutter_app/test/travel_prefs_test.dart` (new)
- **Change:** device-local load/save via `SharedPreferences`, pushed to the account when signed
  in. Sign-in merge rule is **union** — nothing a traveller chose is silently dropped.
- **Verify:** `flutter test test/travel_prefs_test.dart`
- **Done when:** a guest's choices survive a restart and merge on sign-in.

### Task 12 — Travel preferences: screen + pre-fill
- **Files:** `flutter_app/lib/travel_preferences_page.dart` (new), `profile_page.dart:448`,
  `itinerary_wizard.dart`, `saved_page.dart`
- **Change:** interest and food chips; a Profile row; both builders pre-fill from saved values and
  stay editable per trip. **Invoke `anthropic-skills:apple-design`. Popovers, not bottom sheets.**
- **Verify:** `flutter analyze --no-fatal-infos && flutter test`
- **Done when:** setting a preference once changes the next quick build without being asked again.
