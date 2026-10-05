# Fuzzy search: spots in Explore, areas in the wizard, Quick Build and Explore's Enter

## Context

Search is exact-ish everywhere, so a typo finds nothing:

- **Explore, as you type**: filters the downloaded spot list on the phone with
  `matchesTokenPrefixSearch` (`flutter_app/lib/explore_page.dart:107`). Every query word must be
  the *start* of a word in the name or a category, so "edi cas" works but "edinbrugh" or
  "calton hil" do not.
- **Area searches**: the wizard's area step (`itinerary_wizard.dart:958`, debounced
  `GET /api/app/areas/search`), Quick Build's "Where to?" (`saved_page.dart:492`, the same route,
  taking `areas.first`) and Explore's Enter (`GET /api/app/places/search`) all go through
  `geocode_area_candidates` (`backend/main.py:4690`), which is Nominatim. Measured today:
  Nominatim returns **nothing** for "edinbrugh" and "lake distrcit".
  [Photon](https://photon.komoot.io), an OSM geocoder with typo tolerance, returns
  Edinburgh (R1920901, with extent) and the English Lake District for the same text.

The user asked for fuzzy search in the backend, used by those three places, and approved Photon
as a backend-only fallback when Nominatim finds nothing.

## Approach

### 1. Pure matcher: `backend/fuzzy_search.py` (new)

No FastAPI or SQLAlchemy, like `place_signals.py` and `retention.py` (doctrine rule 1), so it is
unit-testable on its own. No new dependency: the runtime closure is pinned, and a few thousand
short names don't need a C library.

- `normalize(text)`: NFKD with accents dropped, casefold, apostrophes removed ("King's" →
  "kings"), then split on non-alphanumerics.
- `token_score(q, t)`:
  - exact: 1.0
  - prefix: 0.9. This keeps every match today's token-prefix search makes.
  - typo, within Elasticsearch's "AUTO" edit budget (0 edits up to 2 characters, 1 up to 5,
    2 above): scored by optimal-string-alignment distance against the whole word (0.8 − 0.1 per
    edit), or against the word cut to the query's length (0.7 − 0.1 per edit), so "edinbr"
    finds Edinburgh.
  - OSA counts a swapped pair ("brugh" vs "burgh") as one edit.
- `match(query, fields)` → score or `None`:
  - Every query word must match some word (AND, as today).
  - The score is the mean of the best word scores, with name words weighted 1.0 and category
    words 0.8.
- `rank(query, items, fields_of)` → `[(item, score)]`, best first, stable.

### 2. Spot search route: `GET /api/app/places/fuzzy?q=&email=&limit=50`

- Searches exactly what `/api/app/places` would show the caller:
  - a guest gets the approved spots, from the same `_PLACES_CACHE` body;
  - a signed-in caller also gets their own pending spots, using the same filter as
    `get_app_places` (`main.py:4512`). `OwnershipGuardMiddleware` already makes an `email`
    caller prove it with a token.
- Matches each spot's `place_name` and its category names.
- Returns `{"query", "results": [{"id", "score"}]}`, best first. Ties are broken by rating, then
  review count, which is Explore's current order. IDs only: Explore already holds the spots.
- An empty or blank `q` returns `results: []` with a 200.

### 3. Areas: a Photon fallback inside `geocode_area_candidates`

- Split today's Nominatim body into `_nominatim_area_candidates(key)`, unchanged.
- When it returns `[]` (no match or an error), call `_photon_area_candidates(key)`:
  - `https://photon.komoot.io/api/?q=…&limit=10&lang=en`, with `ApiConfig`'s User-Agent
    equivalent and an 8 s timeout. Any failure returns `[]`.
  - Each feature is mapped to the existing candidate shape:
    - `lat`/`lon` come from `geometry.coordinates` (lon, lat).
    - `bbox` comes from `extent` `[w, n, e, s]`, reordered to `(south, north, west, east)`.
    - `osm_type` maps R/W/N to relation/way/node, so `fetch_area_polygon` and the planner work
      unchanged.
    - `name` joins name, state and country, sanitised the same way.
  - Features with an `extent` (real areas) are kept ahead of point-only ones.
- Results are cached in `_geocode_cache` under the same key. Only non-empty answers are cached,
  as today.
- This one change makes all three area searches typo-tolerant: the wizard, Quick Build and
  Explore's Enter.

### 4. Area ordering: areas with GoYo spots first

In `app_areas_search`, stable-sort the candidates so those with `spot_count > 0` come first. This
is the same preference `search_places_in_area` already applies ("the first interpretation that
contains spots wins").

It matters most for Quick Build, which takes `areas.first` with no picker. For "lake distrcit",
Photon ranks "Lake Constance district" (Germany) above the English Lake District, where GoYo's
Buttermere spots are.

### 5. Flutter: Explore uses the route (`flutter_app/lib/explore_page.dart`)

- While typing:
  - debounce for 250 ms, then `GET /api/app/places/fuzzy`, using `ApiConfig.baseUrl` and the
    signed-in email exactly as the places load does;
  - keep `_searchRanks` (`Map<int, double>`) for the term it answered;
  - drop out-of-order replies with the existing `isStaleAreaResponse` from
    `models/itinerary_state.dart:196`.
- `_matchesFilters`:
  - With ranks for the current text, a spot matches if its id is ranked.
  - Without them (still loading, offline, or the request failed), it falls back to the local
    `matchesTokenPrefixSearch`. A failed search is never shown as "no places match"
    (recurring bug shape 2).
- The list (`explore_page.dart:1735`) sorts by rank while a query is active, and by rating
  otherwise (today's order).
- The map pins use the same `_matchesFilters`. Nearby (Enter) mode is unchanged and simply
  benefits from step 3.
- Pull the merge of ranks and fallback into one pure top-level function, so it is
  unit-testable.

### 6. Flutter: Quick Build says what it resolved (`flutter_app/lib/saved_page.dart:519`)

Quick Build has no picker, so a corrected name must be visible. When the resolved area name
doesn't contain the typed text (normalised), show the existing snack style:
"Building your trip for Edinburgh". The wizard's area step needs no change, because its list
already shows the corrected names.

UI work goes through the `anthropic-skills:apple-design` skill first, per the house standard.
The only visible additions are this snack and Explore's result order.

## Out of scope

- The saved-spots search box (`saved_page.dart:1783`, also token-prefix). It stays local, and is
  an easy follow-up with the same route.
- The wizard's base and day start/end address lookups, which call Nominatim from the phone
  (`itinerary_wizard.dart:237`).

## Process

Standing `/dev-workflow`: worktree `feat/fuzzy-search`, baseline, TDD, `/code-review high`, then
a PR. The backend ships on deploy. The Flutter part ships with the next Play build; I'll say
which is which.

## Tests

- **`backend/test_fuzzy_search.py`** (new; add it to CI's list in
  `.github/workflows/ci-backend.yml`):
  - normalisation and accents
  - a swapped pair, a missing letter and an extra letter
  - a prefix with a typo
  - multi-word AND
  - 1–2 character words stay strict
  - ranking: exact above prefix above typo
  - category matches below name matches
  - no match returns `None`
- **`backend/test_search_api.py`** (new; add it to CI's list):
  - `/places/fuzzy`:
    - a guest sees approved spots only;
    - a token-proven caller sees their own pending spot;
    - "edinbrugh castel" finds Edinburgh Castle first;
    - a blank query gives `[]`;
    - ties fall back to rating.
  - Areas:
    - with `_nominatim_area_candidates` stubbed to `[]`, a stubbed Photon reply is mapped to
      the right bbox order and `osm_type`;
    - a Photon error gives `{"areas": []}`;
    - a Nominatim hit never calls Photon;
    - candidates with spots sort first.
- **Flutter**:
  - `flutter_app/test/explore_search_test.dart`: the pure rank/fallback function, covering
    ranked order, fallback without ranks, and a stale reply ignored.
  - The existing `matchesTokenPrefixSearch` tests stay green.

## Verification

1. `pytest` on CI's explicit list, with the new files added. Baseline is 858 passed, 8 skipped
   on current main, or whatever #19 leaves it at if merged first.
2. `flutter analyze --no-fatal-infos` and `flutter test`.
3. A local backend (`dev_sqlite.py`): `curl "/api/app/places/fuzzy?q=edinbrugh%20castel"` and
   `/api/app/areas/search?q=edinbrugh`. The latter really calls Photon, read-only.
4. On the emulator with a **debug** build against the local backend (memory: release builds
   count as testers):
   - In Explore, type "calton hil" and "musuem".
   - In the wizard area step, type "edinbrugh" and pick Edinburgh.
   - Run a Quick Build for "lake distrcit".
   - Screenshot each.
   - Repeat the Explore check in airplane mode, where the token-prefix fallback should still
     filter.
