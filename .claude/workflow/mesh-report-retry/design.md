# Mesh report retry — design

## Problem
A safety report filed on Offline Connect (Bluetooth Nearby) is queued on the phone and posted to
`/api/app/mesh-reports` once the phone is online. `MeshReportQueue.syncNow` deleted the report on
every non-200 answer, so a 502 during a deploy, a 429 from a proxy, or any 5xx threw away a report
the server never stored. The reporter was told it was filed; moderation never saw it.

## What the route really answers (backend/main.py `create_mesh_report` + middleware)
| Status | Cause | Client treatment |
|---|---|---|
| 200 | stored, or a duplicate Pending report for the same reporter/node (idempotent) | delivered: remove |
| 400 | node id empty after sanitising; sanitiser refused a header or the body | permanent: remove, record |
| 413 | JSON body over 2 MB | permanent: remove, record |
| 422 | schema validation (field missing / wrong type) | permanent: remove, record |
| 401 | `require_self`: token missing, expired, revoked, or another account's | retain; never expires (see below) |
| 429, 5xx | proxy/limiter, Caddy during a deploy, a crash | retain, back off, stop the pass |
| network error, timeout | phone offline, handshake failed, 30 s deadline | retain, back off, never counted |
| anything else (403, 404, 409, …) | not returned today | retain, back off, counts to the cap |

The route returns no 409: a duplicate is a 200.

## Approach
- Per-report retry state (`_retry`: refusals, first refused at, next attempt at, last status),
  persisted with the queue and stripped from the posted body.
- Backoff per report: 30 s doubling to 6 h. A 429 or 503 `Retry-After` (seconds or HTTP date,
  clamped to 24 h) replaces the computed delay.
- 429/5xx also hold the whole queue (the server is struggling, not this report), and the failing
  report moves to the back so one report that always 500s cannot starve the others.
- Network failures/timeouts hold the queue only (60 s doubling to 15 min, in memory), never touch
  the report's counters, and a connectivity-regained event lifts the hold at once.
- Other refusals (401, unexpected 4xx) are per report: the pass continues to the next report.
- Cap: a report is dropped only when it has been refused by a reachable server at least 20 times
  AND for at least 30 days since its first refusal. Offline time never counts; 401 never counts.
  A drop is recorded through telemetry (`mesh_report_expired` / `mesh_report_rejected`, status
  only, no email or text), so it is not silent.

Rejected: a queue-length cap (drops the oldest deliverable report); attempts-only cap (a three-day
outage would cross it); dropping 401s on the cap (a user signed out for a month would lose the
report although it is deliverable on sign-in).

## Scope
In: `flutter_app/lib/services/mesh_report_queue.dart`, a new `flutter_app/test/mesh_report_queue_test.dart`.
Out: per-account queue (in flight elsewhere: `offline_store.dart`, `main.dart`, logout path). A
report filed by account A still sits in the shared queue after B signs in, gets 401s, and is kept
until A signs back in. That needs the queue keyed by account, which belongs to that work.

## Touched surfaces
flutter_app only. No backend, API or migration change.

## Risks & unknowns
- Account-switched reports linger (bounded, a few KB each) until the per-account change lands.
- Retry state written by this build is ignored by an older build (it posts the extra `_retry` key;
  pydantic ignores unknown fields), so a downgrade is harmless.
