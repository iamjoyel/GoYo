# Fuzzy search — review

`/code-review high` on `main...feat/fuzzy-search` at `ae1273f` (2026-10-05). It found seven
issues: no critical, two major, four minor, one nit. Six are fixed in the follow-up commit; one
is skipped.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | The Photon fallback sat inside `geocode_area_candidates`, which `country_from_text` and `top_spots_in_country` also call *silently* (Home's automatic top destinations, from the profile address). Its answers also shared Nominatim's cache key, so an unseen typo guess could become the traveller's country. | **Fixed.** `geocode_exact_candidates` (Nominatim only) serves the silent callers; Photon answers are cached under `photon:<key>`; caching goes through `_cached_lookup` (an answer is kept, an outage is not). RED → GREEN with a call recorder (a raising stub is swallowed by the fallback's own `except`): `test_a_silent_lookup_never_asks_photon`, `test_a_cached_photon_guess_is_never_served_to_the_exact_path`. Connect's neighbourhood search keeps the tolerant path: it shows the resolved name. |
| 2 | Major | In Explore, a fresh answer decided membership alone: the server default cap of 50 and the tokeniser differences (`&`, accents) could hide spots the prefix match finds. | **Fixed.** Membership is the prefix match OR a fresh rank (the server only adds), and the request asks for `limit=200`. RED → GREEN: `the answer only ever adds to what the prefix match finds`. |
| 3 | Minor | A Photon body that isn't a JSON object raised `AttributeError` outside any `try`, which became a 500 from area search. | **Fixed.** `isinstance` guards. `test_a_photon_body_that_is_not_an_object_degrades_to_no_areas` covers a list, a string, null and a non-list `features`. |
| 4 | Minor | Every request re-normalised every spot name and category. | **Fixed.** `fuzzy_search._words` is `lru_cache`d (8192); `normalize` returns a fresh list. |
| 5 | Minor | Pressing Enter left a pending fuzzy request to fire for the location text. | **Fixed.** `_searchNearby` cancels the debounce. |
| 6 | Minor | The Explore wiring (debounce, stale drop, clears dropping ranks, the limit, cancels) was untested. | **Fixed.** `test/explore_search_wiring_test.dart` (a source guard, like `explore_poll_wiring_test`). |
| 7 | Nit | Explore reuses `isStaleAreaResponse` from the itinerary model under an area-specific name. | **Skipped.** The rule is identical (the trimmed term differs from the field), and renaming it would touch the wizard and its tests for no behaviour change. |

After fixes:
- Backend CI explicit list: **897 passed, 8 skipped** (baseline 858 + 39 new).
- Flutter: analyze clean; **1018 passed** (baseline 1002 + 16 new).
