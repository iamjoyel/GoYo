# Itinerary engine v2 — review log

Running record across stages. Branch `feat/itinerary-engine-v2`.

## Stage A — foundation (2026-08-21)

| # | Severity | Issue | Outcome |
|---|---|---|---|
| 1 | **Major** | `last_admission_minutes` ignored on the pre-midnight half of an overnight window | **Fixed** + test |
| 2 | Minor | `open_minutes_in_window` silently dropped the part of a window past midnight | **Fixed** + test |
| 3 | Minor | `closes == opens` behaviour contradicted its own comment | **Pinned** by test; comment corrected |
| 4 | Minor | "weekday with no row is closed" implemented but untested | **Test added** |
| 5 | Moderate | A5/A7 endpoints had zero automated coverage | **15 integration tests added** |
| — | Observation | `closed: true` persisted whatever times a client sent | **Hardened** — now stored as null |

### The one that mattered

A bar open 22:00–02:00 with a 3-hour last-admission cutoff really shuts its doors at 23:00 — before
midnight, on its own weekday. The first implementation only ever subtracted the cutoff from the
closing edge that landed on the *following* day, so the pre-midnight stretch was appended as
`(opens, MINUTES_PER_DAY)` unconditionally. The planner would have cheerfully sent a traveller at
23:59 to a door that shut an hour earlier. Fixed by measuring the cutoff in continuous minutes from
the day's own midnight, so it lands correctly on either side.

The reviewer found this by execution, not inspection — the spec had no test combining
`last_admission_minutes` with an overnight window, which is exactly the gap that let it through.

### Accepted, not changed

- **`spot_count` degrades to 0 when a boundary polygon cannot be fetched**, while the sibling
  helpers (`top_spots_in_country`, `search_places_in_area`) fall back to counting every bbox hit.
  This is a deliberate divergence: over-counting would tell a traveller an area has spots it does
  not, because a bounding box spans neighbouring areas. Under-counting is the safer error here.
- **`closes == opens` reads as open round the clock from that time**, not as a zero-length window.
  Genuinely ambiguous admin input; now pinned by a test so it cannot drift silently.

## Environment hazards found (not defects in this branch)

- **`test_itinerary_engine.py` imports `main` without setting `GOYO_DATABASE_URL`** and calls
  `seed_data()`. Whichever module imports `main` first binds the database, so running the suite in
  the wrong order can seed sample data into the real `goyo.db`. It also produced a stray `goyo.db`
  and `coin_secret.key` at the worktree root during Stage A, which were deleted. New test files set
  a scratch database before importing `main`; the old one still does not. Worth fixing separately.
- Verification of this worktree needs a temporary `admin-dashboard-itinerary-engine-v2` entry in
  `.claude/launch.json` (the standing config points at the main checkout). To be reverted at phase 7.

## Stage B — external data (2026-08-21)

| # | Severity | Issue | Outcome |
|---|---|---|---|
| 1 | **Critical** | `find_food_venues` raised on a malformed Overpass element instead of degrading | **Fixed** + tests |
| 2 | Minor | Coordinates never checked for being numeric | **Fixed** (found by the new test, not the review) |
| 3 | Minor | Negative `limit` sliced from the end rather than returning nothing | **Fixed** |
| 4 | Minor | Unused `urllib.error` import | **Removed** |
| 5 | Minor | No-forecast value biased against indoor places | **Fixed** — midpoint per category |

### The one that mattered

The whole point of Stage B is that a flaky external service degrades the plan instead of breaking
it. `find_food_venues` guarded the network call but left the per-element parse loop *outside* the
try/except, so one malformed row — a proxy error page, a WAF block, schema drift putting a list
where a dict belongs — raised `AttributeError` straight out of the function. The reviewer reproduced
it rather than reasoning about it. Now each element is guarded individually, so a bad row costs that
row and not every restaurant near the traveller.

Writing the test for it surfaced a second bug the review had not found: `{"lat": "north"}` passed
the `is not None` check and would have carried string coordinates into the route maths.

### A behaviour change, deliberately made

`suitability(..., None)` used to return a flat 0.5 for every category, and an existing test asserted
exactly that. Review showed the flat value was biased rather than neutral: indoor places only ever
score 0.75–1.0, so a missing forecast ranked every museum below what *any* real weather would give
it. Unknown weather now returns the midpoint of each category's own range (outdoor 0.5, indoor
0.875), leaving the ranking where an ordinary day would put it.

The superseded test was rewritten to assert the new contract, with a comment recording why — a test
changed to match an intentional contract change, not to make a failure go away.

### Note on the first attempt at these tests

My initial tests monkeypatched `_fetch_overpass` with a two-argument lambda where the real function
takes three. Every call failed early and returned `[]`, so the malformed-element test **passed
vacuously** while the bug was still present. Worth recording: a green test that never reached the
code under test is worse than no test, and it only showed up because a sibling assertion failed.

## Stage C — the pipeline (2026-08-21)

| # | Severity | Issue | Outcome |
|---|---|---|---|
| 1 | **Major** | A meal block could overrun the day's window, unrepairable and unreported | **Fixed** + tests |
| 2 | **Major** | Closing "journey home" leg reported as a hard violation repair could not act on | **Fixed** — soft `late_return` |
| 3 | **Major** | `requirements`/`filtering` invented enum vocabularies the app never sends | **Fixed** + contract test |
| 4 | Minor | `outside_area` stashed as a runtime attribute rather than a declared field | **Fixed** in `types.py` |
| 5 | Minor | `plan.py` documented a seam that had since been fixed elsewhere | **Rewritten** as the general rule |

### The class of bug worth remembering

Two of the three majors are the same shape: **a hard violation on a leg that carries no `place_id`
is invisible to `repair.py` by construction.** Repair moves, shortens, substitutes or drops a
*place*; a stay, travel or meal leg has no place to act on. So when validation called one of those a
hard violation, `repair_day` skipped it, logged nothing, and returned the day still broken — with
the plan reporting no problem at all.

Both instances are now handled where they arise rather than left to repair: the journey home is
reported softly as `late_return` (the day always makes it back — that is information, not a defect),
and a meal is only served if it fits, with a skipped meal named in `Day.warnings`. `plan.py` now
documents the rule instead of the single instance, so the next such case is recognisable.

### The integration bug that unit tests could not catch

`requirements.py` and `filtering.py` were written in parallel and each invented the same
`free/budget/mid/luxury` budget scale and a `moderate` pace. The app sends `low/medium/high` and
`relaxed/balanced/packed`. Every value a real client sends would have fallen back to a default,
silently discarding the traveller's stated pace and budget — **with every unit test green**, because
the two modules agreed with each other and neither agreed with the client.

Caught by reading the Flutter model, not by any test. Now pinned by a test that names the app's
vocabulary as a contract and records why it exists.

### Verified rather than assumed

The reviewer executed rather than reasoned: built real `Plan`s through the route and JSON-encoded
them, ran the same plan across two processes with different `PYTHONHASHSEED` to prove determinism,
monkeypatched all four network dependencies to raise simultaneously (the route still answers 200),
and confirmed the legacy engine is byte-for-byte untouched.

Measured latency, network stubbed: **~48ms warm** for a 5-day packed trip over 60 places, against a
2s budget.

## Stage D — the app, and removing the old engine (2026-08-22)

Delivered: area selection with spot counts, must-see/avoid replacing hand-picking, dual-schema plan
parsing, per-day locations, order preservation, timeline reasons/buffers/warnings, meal markers on
the map, and deletion of the legacy engine.

### A gap in my own plan

None of D1–D6 said "switch the app to the new endpoint". The wizard would have shipped with every
new control still posting to the v1 engine. Caught only by reading a subagent's `_generate()` diff
and noticing it still built a `place_ids` list. Added as D7.

Worth recording as a planning lesson: the plan enumerated the *surfaces* to change and forgot the
*wiring* between them. A stage that adds UI for a new backend needs an explicit task for the call
itself, or it silently keeps the old one.

### The order in which deletion had to happen

"Delete the old builder" could not be done first. Drag-reorder depended on v1's `respect_order`, and
the wizard's per-day location UI depended on v1's `day_plans` — both features v2 did not have. So
the sequence was: extend v2 → move the app across → then delete. Deleting first would have silently
dropped two features.

### Known consequences, accepted by the owner

- **The build in closed testing calls `/itinerary/build` and now gets a 404.** Itinerary building is
  broken for existing testers until they update. No compatibility shim, by decision.
- **Reordering a legacy v1 saved trip may fail with a 400** when no area can be recovered — v1 trips
  never recorded one. It surfaces as an error rather than corrupting anything, but it is a real
  edge for users with old saved trips.

### Found while deleting

CI ran `pytest test_itinerary_engine.py` and nothing else — so the other **344 backend tests had
never run in CI**. Deleting that file would have turned CI green on an empty run. Now runs the real
suite.

### The honest limit on all of Stage D

**None of this UI has been seen running.** The browser pane will not composite Flutter, and
`secure_http.dart` builds a `dart:io HttpClient`, which does not exist on web — so a web build
cannot even make a network call. Every Stage D claim rests on static analysis, 205 widget/unit
tests, and reading. The area picker, the must-see popover, the buffer breakdown, the meal markers
and the v2 request have never run against a live backend on a real device.

Two subagents independently reported the same wall, and one traced it to its cause rather than
guessing — worth keeping: verifying this app's UI needs the physical device over adb.
