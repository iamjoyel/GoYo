# Mesh report retry — review (/code-review high)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `mesh_report_queue.dart` `_pass`: a `next_at` set while the device clock was wrong (booted in 2030, then corrected) held the report until that date | **Fixed**: `_waiting()` treats any wait longer than the longest the queue ever sets (24 h) as over; the queue-wide hold uses the same rule. Test: "a backoff set under a wrong clock does not strand the report" |
| 2 | Minor | A report filed by account A, posted while B is signed in, gets a 401 with B's token every backoff period; secure_http passes it to SessionGuard, which refreshes B's token (throttled) for nothing | **Deferred** to the per-account queue work (in flight in another session). Harmless, but wasted requests. Noted in the PR |
| 3 | Minor | `last_status` was written into `_retry` and never read | **Fixed**: removed |
| 4 | Nit | 400 counts as permanent, but SanitizationMiddleware also answers 400 for a header it rejects, which says nothing about the report | **No change**: the headers are constant per build, so such a build would fail on every API call and be noticed at once; the route's own 400 (no node id) and the null-byte body 400 really are permanent |
| 5 | Nit | A timeout retry can create a second report if the first was stored and resolved before the retry (the server de-duplicates only against Pending) | **No change**: rare, and a duplicate report beats a lost one |
| 6 | Nit | A 3xx (POST redirects are not followed) counts as a refusal of the report and towards the cap | **No change**: the route never redirects; the cap still needs 20 refusals over 30 days |

No Critical findings.
