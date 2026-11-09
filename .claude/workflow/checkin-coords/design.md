# Non-finite coordinates in check-in — design

Design approved by the session that started this one (its task brief is the design); no separate owner gate.

## Problem
A check-in (`POST /api/app/places/{id}/visit`) proves that a traveller was at a spot, and it pays XP and coins.
`VisitClaimSchema` took `lat`, `lon` and `accuracy_m` as bare `float`. Pydantic accepts `NaN`, `"NaN"` and
`Infinity` for a bare float. With NaN, the haversine distance is NaN, and so is the travel speed. Every
`NaN > limit` check is False, so the accuracy, distance and speed rejections all pass. Anyone could complete
any spot from anywhere.

## Approach
1. Add shared annotated types: `Latitude` = finite, in [-90, 90]; `Longitude` = finite, in [-180, 180];
   `AccuracyM` = finite, >= 0 (`Field(allow_inf_nan=False, ge=, le=)`). Pydantic refuses bad values with a 422
   before the route body runs.
2. Rewrite the three check-in rejections as `not (value <= limit)`. A NaN that still reaches them (from a stored
   place or a stored earlier visit) counts as a refusal, not a pass.
3. Use the same types on the other request schemas where a non-finite or out-of-range coordinate feeds a
   distance check: `PlaceCreateSchema` (the 100 m spacing rule; also the admin create/update routes) and
   `ConnectProfileSchema` (the stored home feeds every other traveller's Discover/Nearby distance;
   `_snap_home(NaN)` raises, so one NaN home would return a 500 on those pages for everyone).

Rejected: a `field_validator` per schema (repeats the same code three times); `math.isfinite` checks inside
each route (comes after parsing, so it is easy to miss on the next route).

## Scope
In scope: the three schemas above, and the check-in comparisons failing closed.
Out of scope (checked, left alone, reasons in the PR): `LoginEventCreateSchema` (already range-checks with a
chained comparison that NaN fails); the `/api/connect/nearby`, `/api/connect/discover` and `/api/app/home`
query params (they filter only the caller's own results; no gate to bypass); response schemas such as
`PlaceSchema` (adding constraints there would turn one bad stored row into a 500 on the list).
The spacing comparison is not flipped to fail closed. Its neighbour coordinates come from the database, and
one non-finite stored row would then block every submission in the app.

## Touched surfaces
backend only: `backend/main.py`, new `backend/test_coordinate_guards.py`, `.github/workflows/ci-backend.yml`.

## Data & API changes
No model or migration changes. These requests now get a 422 instead of being accepted: non-finite or
out-of-range coordinates, and non-finite or negative accuracy.

## Risks & unknowns
- Production may already hold NaN rows written through this hole (`place_visits.lat/lon`,
  `places.latitude/longitude`, `connect_profiles.home_lat/home_lon`). With the fix, a user whose last visit has
  NaN coordinates is refused on later claims (fail closed). Someone should check production read-only before
  or after deploy.
- An app build that sent a legitimately negative accuracy would now get a 422. Geolocator reports >= 0, so
  none should.
