# Admin bell: review

`/code-review high` over `feat/admin-bell`, 2026-12-24. No critical findings.
Seven important and one nit, all fixed. Every fix has a test that was seen to
fail with the fix removed, except the CI list, which is configuration.

| # | Severity | Finding | Fix |
|---|---|---|---|
| 1 | important | "n new" counted every new row, not the ones still waiting: "3 photos waiting, 40 new" when all 40 had passed their check | `_since` takes the same condition as the count beside it |
| 2 | important | A reported photo added 2 to the bell: its case, and its place in photo review | the dot leaves out photos whose case it already counts |
| 3 | important | `seen_at` had no zone, so "joined since" was off by the admin's UTC offset | written in UTC with its offset |
| 4 | important | A poll while the bell was open wiped the "new" figures being read | no polling while open, and a late answer is dropped |
| 5 | important | With no answer from the server the bell said "You are all caught up" | says "Checking" or "Could not check" |
| 6 | important | The feedback row's `?status=New` was never read by the Feedback page | the page opens on the status asked for |
| 7 | important | `test_admin_bell.py` was not on the CI list | added |
| 8 | nit | Two simultaneous first opens returned a 500 | the loser answers normally |

Also fixed before the review: `POST /attention/seen` answered from the mark it
had just written, so "n new" could never appear.
