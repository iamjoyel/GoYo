# Performance Phase 2: what changed, results and review

Approved by the owner on 2026-12-04 from the performance audit. Built on top of Phase 1 (`perf/phase-1`). No migration, no new dependency, no app update.

| Request (test data, simulated 5 ms database delay) | Queries before | After | Time before | After |
|---|---|---|---|---|
| Signed-in places list, 5,000 places, unchanged since the last visit | 11 | 1 | about 400–540 ms | 13 ms |
| Signed-in places list, 5,000 places, changed | 11 | 1 | about 580 ms | 108 ms |
| Progress, 200 visits, coins owed | 213 | 12 | 1,537 ms | 145 ms |
| Connect Discover | 69 | 9 | 601 ms | 155 ms |
| Connect Search | 105 | 7 | 858 ms | 109 ms |
| Connect Likes | 61 | 8 | 548 ms | 111 ms |
| Connect chats list | 89 | 9 | 733 ms | 127 ms |
| Home settings | 7 | 3 | | |

- **Adding a place** compares only places at nearly the same latitude, not all of them. The 100 m rule is the same, at the date line too.
- **Analytics** is counted by the database and no longer reads every sign-in, visit or app-statistics row. It still sends 34 queries, but their cost no longer grows with history.
- **Dashboard and Analytics pages** stop refreshing while the tab is hidden, and refresh at once when it is shown again.
- The audit suggested keeping the analytics result for a minute. That was left out, because the page is meant to be live and the queries are now cheap.

## Differences people could notice

- A traveller's own pending spots come last in the places list instead of mixed in.
- A place an admin changes can take up to 30 seconds to change for signed-in travellers (guests already had this). It is immediate when the same server worker handles both requests. A traveller's own approved spot never disappears in between.
- Equal slices in the analytics charts are now sorted by name.

## Checks

- Old and new code gave the same answer for 20 requests on the same data, apart from the differences above and values that change on every run.
- Backend: 2,671 passed, 51 skipped. Fourteen of the skipped ones are the new tests on Postgres, which run in CI. There is no Postgres on the development PC, so **the new statistics queries have not run on Postgres yet**.
- Dashboard: lint, type check, 206 tests and the production build pass.
- The new tests fail on the old code for the query counts.

## Findings

No problems found in this change.
