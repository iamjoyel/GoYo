# Non-finite coordinates in check-in — review

`/code-review high`, 2026-11-09, run over the working-tree diff on dfeb003.

## Critical
None.

## Major
1. **Visits made through the hole keep their XP and coins, and on Postgres a stored NaN visit locks that user
   out** (`claim_place_visit`, speed check). SKIPPED here: this is a data decision, not code. Next step: a
   read-only production count of non-finite `place_visits.lat/lon`, `places.latitude/longitude` and
   `connect_profiles.home_lat/home_lon`, then the owner decides on a clean-up.
2. **Speed check returns a 500 when the previous visit has NULL lat/lon** (TypeError, which `except ValueError`
   doesn't catch). SKIPPED: this predates the PR; it is listed as a follow-up.

## Minor
3. **`/api/connect/nearby` and `/api/connect/discover` query coordinates still accept NaN** (500 for the caller,
   no gate bypassed). SKIPPED: listed in the PR as checked and left alone.
4. **A schema 422's `detail` is a list, which the app's `detailFrom()` shows raw** (only reachable with a
   negative accuracy). SKIPPED: app-side follow-up.
5. **"Try again later" was wrong for a spot with no valid location.** FIXED: it now says the spot has no
   valid location.

## Nit
6. **The speed fail-closed test depended on haversine call order.** FIXED: it now keys on the leg's start point.

Tests after the fixes: `test_coordinate_guards.py` 69 passed.
