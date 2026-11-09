# Travel needs actually change the plan — design

## Problem

The trip wizard asks "Anything we should know?" and offers Wheelchair accessible,
No long walks, Vegetarian, Vegan and Halal. Travel preferences add Kosher,
Gluten-free and No seafood for food. The app sends these as `mobility_needs` and
`dietary_needs`, `requirements.py:124` parses them into `TripRequirements`, and
then nothing reads them. A traveller who said "no long walks" still gets a
2 km walk, and a vegan still gets sent to the nearest burger bar. The plan
gives no sign that the selection was ignored, so a traveller would reasonably
assume it was honoured. That is the dangerous part.

## Where each need comes from and where it is lost

| Need (normalised) | Collected | Sent as | Dropped |
|---|---|---|---|
| `wheelchair accessible`, `no long walks`, `traveling with kids` | `itinerary_wizard.dart` `_needOptions` / `_mobilityNeedOptions` | `mobility_needs` | after `requirements.py:124`, nothing reads `TripRequirements.mobility_needs` |
| `vegetarian`, `vegan`, `halal` (wizard) + `kosher`, `gluten-free`, `no seafood` (travel prefs) | wizard chips; `travel_preferences_page.dart`; Quick Build sends saved prefs (`saved_page.dart:577`) | `dietary_needs` | after `requirements.py:125`; `scheduling._insert_meal` (around :451) picks the nearest venue regardless |

`itinerary/__init__.py` says filtering drops on "mobility, dietary". It doesn't.

## What venue data exists

- **GoYo `places`**: no accessibility, step-free or diet column at all
  (`main.py` `class Place`). Spots can never be checked for wheelchair access,
  and a spot that is itself a restaurant or cafe can never be checked for diet.
- **OSM meal venues** (`osm_venues.find_food_venues`): the Overpass query
  already returns every tag (`out center`), and `_to_venue` keeps only name,
  amenity and cuisine. The tags we need are in the same response, so reading
  them costs no extra request: `wheelchair=yes|designated|limited|no`,
  `diet:vegan|vegetarian|halal|kosher|gluten_free=yes|only|limited|no`, and
  `cuisine=vegan|vegetarian`. Coverage is partial: most venues have no
  `diet:*` tag at all.
- **Routing**: `travel_fn` returns `(km, minutes)` per hop, by mode. OSRM's
  foot profile knows nothing about steps or kerbs.
- `main.py` asks for `limit=5` venues, cut from the full cached result in
  Overpass order (not nearest). With a need set, five arbitrary venues would
  rarely include one that matches, even when the full result has several.

## Approach

One new pure module, `itinerary/needs.py`, owns the vocabulary and the
verdicts, so `scheduling.py` and `plan.py` gain only a few call sites.

1. **No long walks** (data exists, applied). On a walking trip, a hop longer
   than `MAX_WALK_LEG_KM = 1.0`, or one that would take the day's walking past
   `MAX_WALK_DAY_KM = 3.0`, is timed by `transit` instead (same `travel_fn`,
   the mode the app already offers). The leg says so: `mode="transit"`, a note,
   and one line in `Day.warnings` saying how many hops changed and that GoYo
   can't confirm a bus runs there. Stops are kept, not dropped: the traveller
   chose them, and dropping them is the worse surprise. On driving, transit and
   cycling trips the only walking is the fixed parking-to-door buffer, so
   nothing changes.
2. **Diet and wheelchair at meals** (some data, applied with an honest
   label). Venues whose OSM tag says `no` for a need are never chosen. Among
   the rest, prefer the one confirming the most needs, then the nearest.
   Confirmed means `yes`, `only` or `designated` (and `cuisine=vegan` /
   `vegetarian`; a vegan option is also a vegetarian one). `limited` and a
   missing tag are **unknown**, never yes. The meal leg's note says what OSM
   confirmed. Each need it couldn't confirm goes in `Leg.unverified_needs`,
   with one `Day.warnings` line per day, so every app build shows it today.
   If every nearby venue is tagged `no`, the meal becomes the generic break,
   and the note says why.
3. **Wheelchair at spots, and diet at food spots** (no data, so flagged).
   Every spot leg gets `unverified_needs=["wheelchair accessible"]`. A spot
   whose category is Restaurant, Cafe, Bar or Fast Food also gets the diet
   needs. Spots are **not** filtered: GoYo has no data, so a filter would
   empty every plan, which is no more honest than a label.
4. **Plan-level verdict**: `summary["needs"]` is a list of
   `{need, status, note}` where `status` is one of:
   - `applied`: the plan was changed by it.
   - `partly_verified`: some items confirmed, the rest flagged.
   - `not_verified`: GoYo has no data for it.

   `traveling with kids` and `no seafood` are always `not_verified`, as is any
   need this build doesn't know. Nothing the traveller asked for disappears
   silently.
5. **App** (small): one more `TripNote` in the existing notes popover,
   "Your travel needs", listing `summary["needs"][*].note`. Popover, existing
   component, no new surface. Older builds still see the per-day warnings and
   the meal notes on the map.
6. **main.py** (two lines): when the trip has a diet or wheelchair need, pass a
   larger venue limit, so the selection sees the whole cached result. It's the
   same Overpass call and the same cache.

Rejected:
- Dropping stops that break the walk limit. It loses places the traveller
  picked, and switching mode keeps them.
- A second Overpass query to match GoYo spots to OSM `wheelchair` tags. It
  means name and distance matching per spot, a new network cost on a budget
  already tight at 6 s, and a wrong match would invent an accessibility fact.
- Filtering spots on wheelchair. There's no data, so it would empty the plan.

## Scope

In: `needs.py`, `osm_venues._to_venue` tags, `scheduling.build_day` (walking
cap, venue choice, leg flags), `plan._summary` needs verdict, `types.Leg` two
optional fields (`mode`, `unverified_needs`), main.py venue limit, the app
notes popover line, the `__init__.py` docstring, tests.

Out:
- Step-free routing (OSRM can't do it; flagged instead).
- Accessibility columns on `places` and an admin editor (an owner call; it
  needs data entry).
- Using `traveling with kids`.
- Counting the walk to a meal venue against the day's walking total (meal
  legs have no travel leg today, which is pre-existing).

## Touched surfaces

backend: `itinerary/needs.py` (new), `itinerary/osm_venues.py`,
`itinerary/scheduling.py`, `itinerary/plan.py`, `itinerary/types.py`,
`itinerary/__init__.py`, `main.py` (venue limit only, nowhere near check-in or
place coordinates), tests in `itinerary/` (CI already runs the directory).
flutter_app: `saved_page.dart` `_tripNotes` only.

## Data & API changes

No DB change. Response additions, all optional:
- `Leg.mode` on travel legs.
- `Leg.unverified_needs: list[str]`, empty when no need is set.
- `summary.needs: list[{need, status, note}]`, absent when no need is set.

## Risks & unknowns

- The 1.0 km and 3.0 km thresholds are product choices, not standards. They
  are named constants, and the owner may want other numbers.
- The `transit` timing is OSRM's driving time, the planner's existing transit
  model. It's labelled an estimate.
- OSM diet tagging in Edinburgh is sparse, so most meals will read "not
  confirmed". That's the honest result.
- `Leg.mode` now appears on v2 travel legs. The app's `getTravelIcon` already
  reads it. Walking trips will start showing the walk icon instead of the
  car, which corrects an existing mislabel.
