# Performance Phase 1: results and review

| Measure (on the development PC) | Before | After |
|---|---|---|
| Border check, 377 spots, real UK border | 1,532 ms | 1.6 ms, plus 28 ms once a day per worker |
| Border check, France (64 spots) | 734 ms | 2.4 ms, plus 65 ms once a day per worker |
| Places list, 377 places | 378 queries, 2.9 s | 2 queries, 0.05–0.1 s |
| Places list, 5,000 places | over 5,000 queries, 38 s | 11 queries, 0.5 s |

- **Same answers:** seven places, search, admin and Home responses are byte-identical on the same 400 places. The border check agrees with the old code on every live spot and on 600 random points.
- **Tests:** 2,657 passed, 37 skipped. Before the change: 2,644 passed, 37 skipped.
- **Not tested:** the live server, and Postgres on this PC. CI also runs these tests on SQLite.

## Findings

No critical, major or minor findings in this change. Two older problems were noticed and left alone:

- `fetch_area_polygon` remembers a failed border download for a day, so Home can show spots from outside the country.
- `get_app_places` has no fixed order when it is read in pages.
