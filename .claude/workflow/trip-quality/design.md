# Trip quality — design

## Problem

Four things a traveller sees today are wrong or missing.

1. **Every travel card says "walkable."** It is a hardcoded word shown whenever a travel leg
   carries any note, and the note it ignores is the actual distance — `"5.5 km by driving
   (estimate)"`. So the card reads `10 min drive · walkable` for a 5.5 km drive, and the
   distance the traveller wanted is thrown away.

2. **Days finish hours early.** A 09:00–18:00 window ended at 1:06pm with two stops. And when
   an area has too few places for the dates chosen, nothing says so — the trip just looks thin.

3. **Quick build is not its own algorithm.** It sends the same request shape as the guided
   questionnaire, so for a traveller who has answered nothing, `interests` and `must_see_ids`
   are both empty — **43% of the scoring weight is inert** — and `free_time_ratio` is 0, so the
   day has no give in it. "One tap" produces a worse plan than the wizard for no reason
   intrinsic to the mode.

4. **Preferences are asked every time.** Interests and dietary needs are collected in the
   wizard and forgotten. There is nowhere to say "I am vegetarian and I like museums" once.

## Approach

### 1 · Travel cards show real distance

`distance_km` exists on a v1 travel leg and was dropped from v2's `Leg`; the distance survives
only as prose inside `note`. Put the field back, render `5.5 km · 10 min drive` from real
fields, and make the chip mean something: show **walkable** only when the leg is short enough to
walk (≤ 1.2 km) and is not already a walking leg. That is what the hardcoded word was reaching
for before v2 changed what `note` contains.

### 2 · Surplus time is absorbed, never backfilled — *the rule this design is built on*

> Available time − required activity time = surplus time.
> Distribute surplus across existing locations, breaks, and flexible time.
> **Never add another location solely to fill unused time.**

A new **expansion stage** runs after a day's stops are chosen and routed, and before validation:

1. Compute `surplus = window − (visits + travel + buffers + meals)`.
2. Spend it, in this order, until it is gone:
   - **Longer visits** — stretch each stop from its category baseline toward a per-category
     *reasonable maximum* (a 45-minute default becoming 1.5–2 hours where the place supports
     it: exploring the wider site, viewpoints, photography, a slower walk round).
   - **Breaks at the places already chosen** — coffee, rest, scenic sitting — attached to a
     stop, not routed to a new one.
   - **Meal time** — a real sit-down rather than the minimum that fits.
   - **Travel buffers** — parking, the walk from the car, finding the entrance, queueing.
     The engine already has named buffers; this sizes them honestly instead of minimally.
   - **Flex time** — an explicit closing block: *"stay longer wherever you liked most, or head
     back early."* The plan does not pretend to know how it will be used.
3. **Opening hours are used intelligently** — a stop is placed when it makes sense, not as early
   as the clock allows, now that there is slack to place it with.
4. Only if the chosen stops **cannot reasonably occupy the window even fully expanded** may a
   location be added, and only when the request opts in.

Controlled by `fill_strategy` on the request: `"expand"` (default, the rule above) or
`"add_places"` (explicit opt-in).

**One thing that is NOT backfilling, and needs your confirmation.** Days are handed places by
geographic clustering, which is unbalanced: it gave 2 / 5 / 2 against a chosen pace of 5 a day.
That is an *allocation* fault — the traveller asked for 5 stops a day and one day silently got
2 — not a time-filling one, and the total set of places the trip visits does not change when it
is fixed. I propose balancing the clusters so each day gets up to the pace the traveller chose,
*then* expanding whatever time is left over per the rule above. If you would rather a starved
day simply stay small and be stretched, say so and I will drop the balancing.

### 3 · Short trips say so

When the area cannot fill the dates, the dates are **kept** — never silently trimmed — and the
plan carries a plain notice: *"Edinburgh has enough for 2 days; day 3 is left open."* Surfaced
as a plan-level notice card, reusing `_buildPlanNoticeCard`.

### 4 · Quick build becomes a mode, not a copy

`mode: "quick"` on the existing `/api/app/itinerary/plan`. The v2 pipeline already performs
eight of the ten steps; the mode changes only what is genuinely different when the traveller has
told us nothing:

| Step | Today | Under `mode: "quick"` |
|---|---|---|
| 2 Discover | GoYo places in area | unchanged |
| 3 Filter | closed / far / avoided removed | unchanged |
| 4 **Rank** | 43% of weight inert with no interests | **prominence-weighted profile**: the weight freed by empty `interest`/`must_see` moves to a *prominence* factor — how significant a place is (rating confidence, category standing, uniqueness) — rather than collapsing onto raw rating |
| 5 **Group** | unbalanced clusters | balanced clusters (above) |
| 6 Date | hours + weather | unchanged |
| 7–8 Order & time | routing + scheduling | unchanged |
| 9 **Flexibility** | `free_time_ratio: 0` | expansion stage + real buffers |
| 10 Plan | day-by-day | unchanged |

Rejected: a separate quick-build pipeline — it would duplicate ~90% of discovery, filtering,
routing and scheduling, and the two would drift. That divergence is exactly why the v2 rewrite
happened.

### 5 · Saved preferences on the profile

Device-local (`SharedPreferences`), pushed to the account on sign-in — so a **guest gets
personalisation too**, which matters because the profile tab is a sign-in gate today and a guest
quick build would otherwise stay at zero interests forever.

- New profile row **"Travel preferences"** → a page with interests (the existing category chips)
  and food choices (the wizard's `_dietaryNeedOptions`, extended).
- Both quick build and the wizard **pre-fill** from it; the wizard's own chips remain editable
  per trip, so a saved preference is a starting point, never a cage.
- Mirrors the notification-prefs shape server-side for the signed-in copy.

## Scope

**In:** travel-card distance + honest walkable chip; expansion stage; balanced day allocation;
short-trip notice; `mode: "quick"` ranking profile; travel-preferences page + storage + pre-fill.

**Out:** changing which places exist or their categories; the admin dashboard; the website;
events/seasonal feeds (step 6 stays hours + weather — GoYo has no events source); paid-tier
anything.

## Touched surfaces

| Component | Files |
|---|---|
| backend | `itinerary/types.py` (Leg.distance_km, TripRequirements.mode/fill_strategy), `itinerary/expansion.py` **(new)**, `itinerary/plan.py` (balanced buckets, expansion call, short-trip notice), `itinerary/scoring.py` (prominence profile), `itinerary/routing.py` (balanced clustering), `main.py` (prefs endpoint, request passthrough) |
| flutter_app | `saved_page.dart` (travel badge, notice card, quick-build payload), `models/place_model.dart` (distanceKm on v2), `travel_preferences_page.dart` **(new)**, `profile_page.dart` (row), `services/settings_service.dart` (prefs), `itinerary_wizard.dart` (pre-fill), `models/itinerary_state.dart` |

## Data & API changes

- `Leg.distance_km: float | None` on travel legs (additive; v1 already had it).
- `TripRequirements.mode: "guided" | "quick"`, `fill_strategy: "expand" | "add_places"`.
- New leg kinds for expansion output: `break` (rest/coffee at a stop) and existing `free` reused
  for flex time.
- Plan gains a short-trip notice — carried in the existing `repairs`/warning channel, no new
  top-level key, so old clients ignore it safely.
- `User` gains `pref_interests` / `pref_dietary` (JSON text), plus
  `GET|PUT /api/app/user/{email}/travel-prefs`, mirroring notification-prefs exactly.
- **All backend work needs a redeploy**, which also ships the undeployed `unscheduled` dedupe
  from `dca13a2`.

## Risks & unknowns

- **The expansion stage can create invalid schedules** — stretching a visit can push a later stop
  past closing. Expansion must run *before* `validation.validate_day`, so repair still gets the
  last word. This is the single biggest correctness risk.
- **"Reasonable maximum" per category is a judgement call** with no data behind it. It will be a
  tuned table next to the existing `category_minutes`, and the tests will assert ordering
  properties, never exact minutes — the convention `scoring.py` already follows.
- **Prominence has no dedicated signal.** GoYo places carry rating, rating count, categories and
  a seed rating; prominence must be synthesised from those. It is a better ranking than inert
  weights, but it is not a real popularity index.
- Balanced clustering trades geographic tightness for fairness, so some days travel slightly
  further. Bounded by the existing max-detour check.
- Guest→account preference sync needs a merge rule on sign-in; proposed: union of both sets, so
  nothing a traveller chose is ever silently dropped.
