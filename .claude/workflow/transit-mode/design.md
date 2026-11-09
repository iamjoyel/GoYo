# Public transit mode — design

## Problem
A traveller who picks "Public transit" in the trip wizard gets a driving
itinerary and is never told. The app sends `travel_mode: "bus"`; the planner
only knows `driving / walking / transit / cycling`, so `bus` silently becomes
`driving`. Even a correct `transit` would not help: the routing adapter
(`_fetch_route_info` in `backend/main.py`) sends every mode except
walking/cycling to OSRM's driving profile, so "transit" legs would be driving
times relabelled. GoYo tells Apple and its website visitors it gives "real
travel times", so this is a false claim, not just a bug.

## What the routing adapter can honestly do (measured 2026-11-09)
`router.project-osrm.org` (the free public demo server) **serves the car
profile only and ignores the profile in the URL**. The same Edinburgh pair:

| profile in URL | distance | duration |
|---|---|---|
| driving | 2041 m | 5.4 min |
| walking | 2041 m | 5.4 min |
| foot    | 2041 m | 5.4 min |
| cycling | 2041 m | 5.4 min |

So today **only driving times are routed**. Walking and cycling trips also get
driving minutes — the same bug shape the report describes, one level down.
What the adapter *can* honestly get from OSRM is the **road distance** of a
hop. There is no transit data anywhere in the stack (no GTFS feed, no
timetable API).

## Approach (chosen)
1. **One vocabulary.** Canonical values `driving`, `transit`, `walking`,
   `cycling`. One alias, `bus → transit`, because builds up to 1.0.1+48 send
   it. The app sends `transit` from now on.
2. **No silent fallback.** A missing or null `travel_mode` still defaults to
   `driving` (the traveller made no choice). Any other value that is not a
   canonical mode or a known alias is a **400** naming the accepted values.
   `travel_mode` leaves the "unknown enum falls back" rule on purpose: a wrong
   mode yields a plan with wrong times the traveller cannot see, which is
   worse than an error.
3. **Honest routing.** OSRM gives road distance (and the duration only for
   driving). Walking and cycling durations come from that road distance at a
   stated pace (4.5 km/h, 15 km/h). Transit has no routing: a hop the
   traveller can walk in ≤ 15 min is a walk; anything longer is a labelled
   estimate — 10 min to reach a stop and wait, then the road distance at
   18 km/h, never more than walking it would take. These numbers live in a
   new pure module, `backend/itinerary/travel_time.py`.
4. **Say so in the response.** `summary.travel_mode` echoes the mode the
   plan was built for (so `bus` visibly became `transit`), and a transit plan
   carries `summary.travel_notice`, a sentence the app shows on the trip
   summary card.
5. **Say so in the app.** The wizard's "Public transit" choice shows an info
   notice (`SoftNotice.info`) under the chips. Timeline travel badges fall back
   to the plan's mode when a leg has none (every v2 leg), so a transit or
   walking trip stops labelling every hop "drive".

Rejected:
- *Refuse transit outright (unsupported)* — the traveller loses a usable plan
  for no gain; an estimate that says it is one is more useful and honest.
- *Wire in a transit API (Google Directions transit, Navitia, OpenTripPlanner
  over GTFS)* — real times, but a new paid service or key, or a server to
  host; needs the owner's yes. Described in the PR, not built.
- *Switch walking/cycling to routing.openstreetmap.de (FOSSGIS foot/bike
  profiles)* — free, but a new external service with its own usage policy;
  also the owner's call. Described in the PR.

## Scope
In: transport-mode parsing (`requirements.py`), the routing adapter
(`main.py` `_fetch_route_info`, the plan route's summary), the new
`travel_time.py`, the wizard's mode picker, the timeline badge label and the
trip summary notice.
Out: `scheduling.py` (another session is editing it — the leg note there
already reads "… by transit (estimate)"), the map page's Google Maps
hand-off (`travelmode=driving` is hard-coded; follow-up), the map polyline
(also OSRM driving), any new external service.

## Touched surfaces
- backend: `itinerary/requirements.py` (`_TRAVEL_MODE_*`, new
  `_build_travel_mode`, one line in `build_requirements`),
  `itinerary/travel_time.py` (new), `main.py` (`_fetch_route_info`,
  `plan_itinerary` summary lines)
- flutter_app: `lib/itinerary_wizard.dart` (mode picker, summary label),
  `lib/saved_page.dart` (icon/label for `transit`, badge fallback, summary
  notice)

## Data & API changes
- `POST /api/app/itinerary/plan`: `travel_mode` accepts `driving | transit |
  walking | cycling`, plus `bus` (read as `transit`). Anything else → 400.
- Response `summary` gains `travel_mode` (always) and `travel_notice`
  (transit only). Older apps ignore both keys.

## Risks & unknowns
- Walking/cycling trips get longer, truer travel times, so a day may fit one
  fewer spot than before. That is the fix working, but it is visible.
- A future app build that sends a new mode to an old backend gets a 400 —
  intended; the app must ship the mode after the backend learns it.
- Transit constants are rough; they are labelled as such everywhere.

## Addendum: the route map follows the trip's mode (owner report, same day)

> "Walking and cycling trips open driving directions." `itinerary_map_page.dart`
> asked OSRM for a car route, showed the car's minutes, and its Google Maps
> hand-off always sent `travelmode=driving`.

- **Where the mode is stored.** The plan response's `summary.travel_mode` (see
  above) is saved with the plan everywhere the app saves one: server history
  and the local store both write `ItineraryPlan.toJson()`, which keeps
  `summary`. The request (`payload.travel_mode`) is saved beside it too.
- **Reading it back** (`tripTravelMode` in `models/place_model.dart`): the
  plan's `summary.travel_mode` first, then the saved request's `travel_mode`
  (`bus` → `transit`). If neither has one, the **stated default is
  `driving`**, what the planner assumes when no mode is sent. Every v2
  request carried a mode, so this only applies to legacy v1 trips.
- **Map minutes.** Driving uses OSRM's own time. Walking and cycling use
  OSRM's road distance at 4.5 and 15 km/h (the same paces as `travel_time.py`).
  Transit draws **no road route**: the straight-line seed stays, the minutes are
  the planner's own estimate (the sum of the day's travel legs), both figures
  get a `~`, and a caption says the times are estimates and Google Maps has live
  times.
- **Hand-off.** `travelmode` is `driving | walking | bicycling | transit`, taken
  from the trip's mode. Google's docs name no mode that drops waypoints; the
  9-waypoint cap stays.
