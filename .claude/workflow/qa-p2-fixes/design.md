# QA P2 fixes (1.0.0+36) — design

Source: `QA_REPORT_1.0.0+36.md`. Approved plan:
`C:\Users\joyel\.claude\plans\goyo-professional-purring-coral.md`.
Worked one bug at a time, in this order: **A-03 → A-06 → A-01 → A-08 → B-03**,
then stop for review. Each bug gets its own section here when it is reached.

---

## A-03 — trip origin falls outside the city

### Problem

A trip built for "Edinburgh" starts and ends every day ~7 km out, in
Colinton, and drives in: "START FROM City of Edinburgh 9:00 am" then
"7.0 km · 14 min drive" to the Grassmarket, and 7.7 km back at the end of the
day. Around 15 km and half an hour a day of driving that does not exist, and a
route map with its starting pin in a suburb the traveller never named. Every
Quick Build trip does it, and so does the wizard whenever its base is the area.

### Approach

Carry the area's own geocode point from the client into the planner, and use it
as the default origin. Keep the bbox midpoint for the one job it is right for.

The data is already in hand: `/api/app/areas/search` returns `lat`/`lon`
(Nominatim's representative point — 55.9533, −3.1884 for Edinburgh, 0.8 km from
the Grassmarket) next to the `bbox`. It is simply dropped:

- `Area` (`backend/itinerary/types.py:21`) has no centre field, and
  `requirements._build_area` accepts only name/osm_type/osm_id/bbox.
- `plan._resolve_locations` → `_coerce_location` therefore falls back to
  `_area_centre_and_max_detour_km`'s **bbox midpoint** — 55.9114, −3.2622,
  5.75 km from the Grassmarket.
- Quick Build's payload (`flutter_app/lib/saved_page.dart:372`) omits `lat`/`lon`
  though it has them, and never stores them on `ItineraryGlobalState`, whose
  `areaLat`/`areaLon` fields already exist and are already restored from a saved
  payload by `restoreTripAnswers`.
- **The wizard half, found while reading:** a restored trip's area comes back
  through `areaFromPayload` (`lib/models/itinerary_state.dart:258`), which —
  because the payload carries no coordinates — **derives `lat`/`lon` as the
  bbox midpoint** (lines 276–277). `_baseLoc` then sends that midpoint as an
  *explicit* `start_location`. That is the QA wizard run's 7.6 km, and it means
  the midpoint is baked in on the client too, not only as a server fallback.
  The existing test `derives the centre, because the payload carries no
  coordinates` documents why: without some centre, `_baseLoc` would fall back
  to the hardcoded Edinburgh stay placeholder.

`centre` inside `plan_trip` is read in exactly three places — filtering (line
163), the trip default locations (171) and the per-day locations (232) — so the
origin can change without touching discovery.

Changes:

1. `Area.centre: tuple[float, float] | None = None`. `_build_area` reads optional
   `lat`/`lon`; both must be finite and in range, otherwise `centre` stays
   `None`. Never raises for a bad or missing centre — the area is still usable.
2. `plan_trip` computes a default origin — `area.centre` when set, else the
   bbox midpoint — and passes it to `_resolve_locations` (171) and
   `_resolve_day_locations` (232). Filtering at 163 keeps the bbox midpoint, and
   `_area_centre_and_max_detour_km` is **unchanged**.
3. Quick Build sends `lat`/`lon` in the area object. It persists through edits
   and restores for free: `_lastPayload` stores the whole area map, and
   `_buildV2RebuildPayload` copies it.
4. The wizard's `buildItineraryPlanPayload` takes the area's `lat`/`lon` and
   sends them, so wizard-built trips store the real point too.
5. `areaFromPayload` prefers the payload's own `lat`/`lon` when present, and
   derives the bbox midpoint **only** when they are absent, exactly as today —
   so a trip saved before this change restores as before, and the map picker's
   starting camera is unchanged.

Deliberately **not** changed (narrowed from the plan, to keep the diff to the
bug):
- `_baseLoc`'s Edinburgh placeholder. With change 5 in place it is reached only
  when an area has neither coordinates nor a usable bbox, and the wizard cannot
  submit without an area. Removing it means making `_baseLoc` nullable and
  changing five display call sites. Recorded as a follow-up, not smuggled in.
- The schema-v1 rebuild fallback in `_buildV2RebuildPayload` (line 2198): legacy
  trips from the old engine. Their `ItineraryGlobalState` centre can only be a
  derived midpoint, so sending it as `area.lat` would change nothing the planner
  does — the backend would compute the same midpoint — while dressing a derived
  value up as a real one. Left alone; not part of the bug.

Checked during the build: the wizard (change 4) sends `s.areaLat`, which for a
trip restored from an **old** payload is that same derived midpoint. This is
neutral, not a laundering bug: a wizard trip always sends an explicit
`start_location` (`_baseLoc` is never null), which beats `area.centre`, and the
stored value equals what `areaFromPayload` would derive on the next restore
anyway. For the common case — an area picked in the wizard's own search step —
it stores the real point, which is the improvement.

Rejected:
- *Geocode server-side inside `plan_itinerary`* — a second Nominatim call per
  plan, on a free, rate-limited service the planner already leans on, for data
  the client has already fetched.
- *Replace the bbox midpoint everywhere* — would move the filtering centre and
  change which places discovery keeps. Different bug, different risk.

### Scope

In: the default origin for areas; the Quick Build and wizard payloads; restoring
a trip's area centre.
Deferred (see "Deliberately not changed"): the hardcoded placeholder in `_baseLoc`.
Out: discovery, filtering and `max_detour_km`; explicit addresses and "Pick on
the map" (already honoured — `stayIsSet` gates them and they must keep winning);
the admin dashboard.

### Touched surfaces

- backend: `itinerary/types.py`, `itinerary/requirements.py`, `itinerary/plan.py`
  (+ `itinerary/test_requirements.py`, `itinerary/test_plan.py`)
- flutter_app: `lib/saved_page.dart`, `lib/itinerary_wizard.dart`,
  `lib/models/itinerary_state.dart` (+ a payload test)

### Data & API changes

`POST /api/app/itinerary/plan` — `area` gains **optional** `lat`, `lon`.
Additive: older app builds keep working and get today's behaviour. No DB change.
Stored payloads without `lat`/`lon` restore exactly as now.

### Risks & unknowns

- `_display_area_name` builds the card label from the area name, not the
  location, so labels should not change — verify.
- `centre` must not leak into the bbox maths; a test pins `max_detour_km`.
- Nominatim's point for a large region (e.g. "Scotland") is its representative
  point, not necessarily a sensible base. It is still inside the area, which is
  strictly better than a bbox midpoint that can fall in the sea.
- **Trips saved before the fix keep their midpoint origin** until rebuilt from a
  fresh area search, because their stored payload has no coordinates to
  recover. That is the same result as today, not a regression, and it heals on
  the next build. Stated as a remaining concern in the bug report.
- The QA wizard run hit the client-side derived midpoint, not the placeholder —
  settled by reading `areaFromPayload`, confirmed at runtime in the repro.

### A-03 outcome (2026-09-16)

Commits `ef22de9` (backend), `7cef232` (oversized-integer 500, found by the
stage-A review), `5f03077` (Flutter). Backend 642 → 657 passing (+15), Flutter
481 → 483 (+2), analyzer clean.

Runtime, against the worktree backend on local SQLite (`dev_sqlite.py`, port
8000) and a debug build over `adb reverse`, Android 16 emulator:

| Check | Result |
|---|---|
| API, Edinburgh, old client payload (no lat/lon) | starts at bbox midpoint 55.9114, −3.2622 — 6.55 km from the geocode point |
| API, Edinburgh, new client payload | starts at 55.9533, −3.1884 exactly; same 15 spots either way (filtering unchanged) |
| API, Glasgow | geocode == bbox midpoint (0.00 km) — identical both ways, no regression |
| API, Manchester | 0.06 km apart — new client uses the geocode point, no regression |
| Device, Quick Build Edinburgh 3 days | route map "Starting point" pin at Waverley / Princes Street (QA: Colinton) |
| Device, wizard restored after Quick Build (the QA 7.6 km path) | same first leg as Quick Build, 3.7 km — real centre, not midpoint |
| Device, wizard base typed "Leith" | START FROM Leith, 6.5 km — explicit base still wins |
| Device, wizard base Pick on the map | START FROM the picked point — map pick still wins |
| Logs | no Flutter exceptions, no RenderFlex overflow, no backend errors |

**New, unrelated finding (not fixed):** a map-picked base reverse-geocodes to
"99, Kirkgate", and the start card shows only **"99"** —
`lib/models/itinerary_state.dart:222` keeps the text before the first comma,
which suits "City of Edinburgh, Alba / Scotland" and cuts a street address down
to its house number. Pre-existing; untouched by this change.

---

## A-06 — editing a trip deletes spots the traveller did not remove

### Problem

Removing one spot from a generated trip removes others with it. QA saw
8 → 5 after one swipe (the report said "three untouched spots"; the arithmetic
is **two**: 8 − 1 removed should be 7, and "left out" rose by 3 = the removed
spot + 2 dropped). Day themes vanish on the same edit.

### What the investigation found

Reproduced on the local backend with the app's exact rebuild payload
(`scratchpad/a06_chain.py`). It is **worse than QA saw**: *every* removal loses
spots, not only the first. From a 15-spot Edinburgh trip, removing one spot four
times gave 15 → 12 → 9 → 7 → 5 (should be 14 → 13 → 12 → 11), day 3 empty by
round 3, and all themes `None` from round 1. QA's clean second removal was luck.

Three independent causes, all in the rebuild path, each proven in isolation:

1. **The day assignment is thrown away.** `saved_page._buildV2RebuildPayload`
   sends the spots as one flat `must_see_ids` list with `respect_order: true`.
   `TripRequirements` has no per-day field, so `plan._order_preserving_day_buckets`
   re-slices the list into `pace_limit` chunks. Removing one spot shifts every
   later spot one place earlier, so **the first spot of each later day slides onto
   the previous day, across town from its own cluster**, and is then dropped with
   "no time left in the touring window". Removing spot 7 turned days
   `[7,5,19,3,24] [23,2,15,16,13] [1,11,25,21,9]` into slices
   `[5,19,3,24,23] [2,15,16,13,1] [11,25,21,9]` — 23 and 1 lost.
   *(An earlier draft said this function also silently truncates anything past
   `num_days * pace_limit`. It does not: every candidate still in the pool at the
   end gets "not selected for any day -- exceeded the trip's pace limit"
   (`plan.py:378`). Corrected before any code was written.)*
2. **The rebuild does not replay the first build's settings.** It sends
   `extra_buffer_minutes: stored ?? 15`, but Quick Build never stores one, so every
   rebuild adds 15 minutes per stop that the original trip never had. Proven alone:
   removing the *last* spot (which changes no day assignment) still lost 2 spots
   with buffer 15, and **none** with buffer 0. It also drops `mode`, and the
   knowledge layer runs only for `mode == "quick"` (`main.py:6355`), so in
   production a Quick Build spot that came from open data (negative id, stable as
   `-abs(row.id)`) is missing from the pool on rebuild and vanishes — with no
   "left out" entry, since negative ids are filtered from that list.
3. **Themes are discarded.** Under `respect_order`, `plan_trip` never sets
   `day_themes`, and the client never sends them.

`party` is not read anywhere in `itinerary/`, so the rebuild's `{"type": "solo"}`
default is harmless and left alone.

### Approach

Make the rebuild replay the trip it is editing, minus the one change.

1. **`day_place_ids`** — new optional request field, a list of per-day id lists,
   parallel to `day_windows` / `day_locations` (the package's existing shape for
   per-day data). Under `respect_order`, when present, it *is* the day assignment:
   day *i* gets its own ids, in order, capped at `pace_limit`. Anything over the cap
   stays in the pool and is reported by the existing end-of-plan pass, so no new
   reason text is needed. Absent, today's slicing applies unchanged.
2. **`day_themes`** — new optional request field, per day. Under `respect_order`
   the themes the traveller already saw are carried forward instead of wiped.
3. **Replay, don't substitute.** The rebuild sends `extra_buffer_minutes` and
   `mode` from the stored payload when it has them, and omits them when it does not,
   so the backend applies the same defaults the first build got. Legacy schema-v1
   trips (no stored payload) keep today's 15-minute buffer — not part of this bug.

The pure part of the rebuild — per-day ids and themes from a plan, minus a spot,
plus the replayed settings — moves into a top-level helper beside the existing
`rebuildStartLocation`, so it can be unit-tested the same way.

Rejected:
- *Only fix slicing* — leaves causes 2 and 3; proven to lose spots on its own.
- *Stop recalculating on edit* — the brief forbids it; route times must update.
- *Recompute themes server-side* — needs the composer, which `respect_order`
  exists to skip; and a theme recomputed from one fewer spot is not what the
  traveller was shown.

### Scope

In: the rebuild payload; `respect_order` bucketing; theme carry-over; replay of
`extra_buffer_minutes` and `mode`.
Out: drag-reorder and "drop on a day tab" UI (they reuse the same rebuild and
benefit, but their gestures are untouched); the legacy schema-v1 rebuild branch;
first-build planning.

### Touched surfaces

- backend: `itinerary/types.py`, `itinerary/requirements.py`, `itinerary/plan.py`
  (+ `test_requirements.py`, `test_plan.py`, `test_itinerary_plan_api.py`)
- flutter_app: `lib/saved_page.dart` (+ a rebuild helper test)

### Data & API changes

`POST /api/app/itinerary/plan` gains optional `day_place_ids: int[][]` and
`day_themes: (string|null)[]`. Both additive and only meaningful with
`respect_order`. No DB change.

### Risks & unknowns

- A traveller who drags more spots onto one day than their pace allows now sees
  the overflow reported instead of spilling onto the next day. That is the
  existing "no day exceeds its pace limit" invariant, applied honestly.
- Replaying a buffer of 0 for Quick Build edits makes edited days slightly fuller
  than today's (broken) rebuilds — that is the point, since they match the
  original trip.
- The knowledge-layer cause is production-only (`GOYO_KNOWLEDGE_USE_PENDING=1`);
  locally it is covered by a unit test, not a device run.

### A-06 outcome (2026-09-16)

Commits `7f95a1d` (backend day_place_ids/day_themes), `ebceb46` (review fixes:
shortened trips, long themes, stale comments), `1f38ff5` (Flutter). Backend
659 → 675 passing, Flutter 483 → 489, analyzer clean.

Stage-A review findings and what happened to them:
- **Shortened dates dropped spots** (more day lists than days were ignored) —
  fixed: more lists than days falls back to the old slicing. Runtime: a 3-list
  edit on a 2-day range scheduled all 3 spots, nothing lost.
- **An 81+ char composer theme went blank** — fixed: the parser keeps any
  non-blank theme, as `composer.py` does. Runtime: a 130-char theme survived.
- **Drag-reorder and move-to-day rebuilt days without their theme** — fixed by
  carrying `theme` at the three local `ItineraryDay` reconstructions.
- **A must-see id in no day list is reported with the pace-limit reason** — not
  fixed; the app always builds must_see_ids by flattening the day lists, so it
  cannot send that shape.
- Two stale comments — fixed.

Runtime, local backend + debug build on the Android 16 emulator:

| Check | Result |
|---|---|
| API chain, fixed client, 4 strategies × 4 removals (16 edits) | every edit exact (−1), 0 spots lost, days intact, themes kept |
| API chain, **old client** vs fixed backend | same losses as before (15→12→9→7→5) — backend is backward-compatible, and **the fix only takes effect with the new app** |
| Device: 9-spot trip, remove first / day-2 / day-3 / last spot | 9→8→7→6→5, only the swiped spot gone each time, every other spot on its day, all 3 themes kept |
| Device: drag-reorder day 1 | order changed, 9 spots / 11 left out unchanged, theme "Blackford" kept |
| Device: drop a spot on a day tab | **nothing happens** — see new finding below |
| Logs | no Flutter exceptions, no backend errors |

**New finding (not fixed): "drop on a day tab to move" cannot work.** The
timeline hint advertises it and the day tabs are `DragTarget<Object>`
(`saved_page.dart:2382`) calling `_moveLegToDay`, but nothing in the app is a
`Draggable` carrying an `ItineraryLeg`: the timeline is a `ReorderableListView`,
whose drags never reach an outside `DragTarget`. `_moveLegToDay` is unreachable,
so its theme fix is verified by reading only.

Shortened-trip caveat: the fallback keeps every spot but, like the old
behaviour, does not preserve day assignment (a 3-day trip cut to 2 re-slices).

---

## A-01 — an unrated place shown as 0.0 and filtered out

### Design and outcome (2026-09-16)

`num_ratings` is the denominator of the seed + real blend (`main.py:4538-4540`),
so zero means nobody has rated the place. The data and API were already
unambiguous, and the backend already honours it (`main.py:3259` "New spot";
`scoring.py:360` shrinks unrated places to a neutral prior). Two Flutter read
sites were wrong: the place sheet's rating row and Explore's min-rating filter.

Fix (commit `c9dae7d`): `PlaceModel.hasRating` (`numRatings > 0`) and
`meetsMinRating` as the single definition; the sheet hides its rating row until
the sheet's live count is above zero (apple-design: consistency with the list
card and wizard, which already say nothing — and "every element earns its
place"); the filter uses `meetsMinRating`; the three badge sites that already
hid the score switch from `rating > 0` to `hasRating`. No API, data or backend
change. Flutter 489 → 494, analyzer clean.

Runtime (local backend, one place cloned into the local dev DB with rating 0.0 /
num_ratings 0 — the production shape; debug build, Android 16 emulator):

| Check | Result |
|---|---|
| Explore list card, unrated | no score badge |
| Place sheet, unrated | no rating row; layout closes up with no gap |
| "3 stars & up" | 21 of 21 (old rule: 20) |
| "4 stars & up" | 16 = 21 − 5 rated below 4 (old rule: 15); unrated place still listed |
| "4 stars & up", Arthur's Seat (3.5) | excluded — real ratings unchanged |
| Logs | clean |

Stage-A review: all PASS, one low finding. An admin can enter a starting rating
of 0 with a count above 0 (`main.py:1906-1911`, `Locations.tsx:543`). Such a place
now shows "★ 0.0" on three badges where `rating > 0` used to hide it. It needs a
deliberate 0 entry, and the backend already treats count > 0 as "rated"; the real
fix is admin validation (a seed rating must be 1–5), recorded as a follow-up.
Also noted: `saved_page._placeFromLeg` builds itinerary sheets without rating
fields, so those sheets now hide the row instead of showing a false "0.0 (0)" —
the real rating was never shown there; pre-existing.

---

## A-08 — the offline banner is drawn over page chrome

### What the investigation found

*(The plan called the QA report's "blocks taps" claim doubtful, because the
banner's content is wrapped in `IgnorePointer`. That was wrong — see the outcome
below: the RED tests proved QA right.)* The overlap itself is certain, and it is
not Explore-only: `MainScreen` builds `body: Stack([_buildBody(), _OfflineBanner()])`
(`lib/main.dart:347`), so the pill floats over **every** tab and over the
Saved/Itinerary overlays. Explore is simply where it covers something you tap;
in the QA offline dumps it also sat across the itinerary page's title and its
"saved spots" chip.

The plan's sketch — publish a banner-height constant and add it to Explore's
`_overlayTop` — does not survive contact with the banner itself: the pill's height follows the
text size (38 dp at 1.0, 52 dp at 2.0 — the text stays on one line, ellipsised),
so a constant would re-create the overlap at large text (the A-10 class of bug),
and it would fix one page of several.

### Approach

While offline, measure the banner and move **every page's top safe-area inset**
down by that height, in one place. Every page already positions its top chrome
from `MediaQuery` padding (`SafeArea`, or `MediaQuery.paddingOf(context).top` at
`explore_page.dart:1969`, `home_page.dart:560`), so each one moves below the pill
with no page-level change — Explore's search bar, chips and map buttons included —
while full-bleed backgrounds such as Explore's map stay full-bleed under it.

- New `lib/widgets/offline_banner.dart`: `OfflineBannerLayer(offline:, child:)`
  owns the banner (moved verbatim from `main.dart`, visuals unchanged), measures
  it with a tiny render proxy, and wraps `child` in a `MediaQuery` whose
  `padding.top` / `viewPadding.top` grow by the measured height while offline.
- The inset animates over `GoYoMotion.quick`, instant under `GoYoMotion.calm`
  (reduce motion), so going offline does not jolt the page by 40 dp in one frame.
- `main.dart` uses the layer in place of its `Stack`; the `ValueListenable` is
  injected so the layer can be tested without the connectivity plugin.

Pushed routes (route map, place sheet, popovers from overlays) sit above the
shell, so the banner is already hidden under them and they are unaffected.

Rejected:
- *Banner-height constant on Explore only* — wrong at large text; one page of several.
- *Banner in a `Column` above the pages* — correct for every page, but costs
  Explore's map its full-bleed top while offline.
- *Opacity / z-order* — hides the symptom; the brief rules it out.

### Tests

Widget test on the layer: offline, a `SafeArea` + `TextField` page's field rect
does not intersect the banner rect — at text scale 1.0 and 2.0, at 360 dp wide;
online, no banner and the field at its normal top.

### A-08 outcome (2026-09-16)

Commits `fa97b63` (fix), `a961ff8` (reduced-motion test, comment). Flutter
494 → 501, analyzer clean.

**Two root causes, not one.** RED tests against the old layout, moved verbatim:
the page's field started at y=24 under a banner ending at y=62 (the overlap),
and **the field could not be focused** — QA was right. `IgnorePointer` wrapped
only the pill, while the `Material(color: Colors.transparent)` above it is still a
canvas, which absorbs every hit in its box (status bar + banner strip). A full-bleed
page took 0 taps there with the old nesting, 1 with the fix.

Runtime, debug build on the Android 16 emulator, airplane mode toggled while on
Explore:

| Geometry | Banner bottom | Search field top | Tap search |
|---|---|---|---|
| 411 dp (native) | y 140 | y 231 (was 131, overlapped) | `mInputShown=true` (QA: false); "Scott" → Scott Monument from cache |
| 360 dp | y 107 | y 176 | `mInputShown=true` |
| 1067 dp tablet (`1600x2560 @240`; first recorded as 800 dp) | y 80 | y 132 | `mInputShown=true` |
| Network restored | no banner | back to y 131 | — |

Stage-A review: PASS. Every tab page reads the inset exactly once (SafeArea or a
direct `paddingOf` read); popovers, sheets and dialogs are routes above the shell
and unaffected; keyboard insets pass through; IgnorePointer keeps the banner
readable by screen readers. Notes kept as remaining concerns: Explore's places
sheet at full expansion (`maxChildSize: 1.0`) and Home's pull-to-refresh spinner
still sit under the banner (they now receive taps); Explore and Home rebuild on
each frame of the 200 ms ease when connectivity changes.

---

## B-03 — Home's Top Destinations section is permanently empty

### Cause and fix (2026-09-16)

`/api/app/home` (`main.py:3225-3275`): production has `dest_mode = auto`, which
needs a country — from the request's live `lat`/`lon`, or a signed-in user's
profile address. A guest without location permission has neither, so auto falls
back to the admin's **manual** list, and production's `destinations` table is
empty. A traveller who grants location in the UK gets "Top Places in United
Kingdom"; a guest gets `[]`. Home still drew the heading, "See all" and
"No destinations available yet."

Fix (commit `df3d784`, Flutter only): `topDestinationsTitle(destinations,
destMeta)` returns the heading or `null`, and Home draws the spacer, heading and
row only when it has one — the rule the hero and category chips already follow.
The heading logic is unchanged, only moved out of `build` to be testable.
Flutter 501 → 504. `_DestinationsRow`'s own empty text is now unreachable from
Home and left as a defensive fallback.

Runtime (debug build, local backend):

| Case | Result |
|---|---|
| Local `destinations` emptied → API `[]` with production's `dest_meta` | Home ends at Upcoming Trips; no heading, no "See all", no empty text; bottom room above the nav bar intact |
| Destinations restored (8) + app data cleared | "Top Destinations", "See all" and the cards return |

### To populate it in production (content, not code — not done)

Admin dashboard → **Content** → Top Destinations
(`admin_dashboard/src/pages/ContentManager.tsx`, API
`POST /api/admin/content/destinations` with title, price, image). The mode toggle
there is **Auto** in production; auto still falls back to this manual list for
guests and for anyone whose country cannot be resolved, so a curated list is what
guests will see. Up to `HOME_DESTINATIONS_LIMIT` (20) are shown. Alternatively,
leave it empty — the section now simply does not appear.
