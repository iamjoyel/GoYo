# Simultaneous check-ins — review

`/code-review high` on the working-tree diff (main.py `claim_place_visit`,
`test_checkin_races.py`, the CI list). No critical or major findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor (test) | The hermetic tests left users, places, categories, visits and wallets in the SQLite DB that CI shares across files | **Fixed**: autouse cleanup by the `@checkin.test` domain, `race-` categories and their link rows (SQLite reuses ids and does not cascade, and a stale `place_categories` row broke the next run) |
| 2 | Nit | The untargeted `ON CONFLICT DO NOTHING` would read a future unique key's conflict as "already completed" | **Noted in the comment**: name the target if place_visits ever gains another unique key |
| 3 | Pre-existing | Simultaneous claims at two *different* spots both read the same previous visit, so the impossible-travel check never compares them | Out of scope; in the PR body as a follow-up |
| 4 | Pre-existing | A place deleted between the look-up and the insert fails its foreign key, still a 500 | Out of scope; in the PR body |
| 5 | Pre-existing | A previous visit with NULL lat/lon makes the speed check raise TypeError (500); already in the #69 notes | Out of scope; in the PR body |
