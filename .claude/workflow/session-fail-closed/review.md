# Session revocation fails closed — review

`/code-review high` (auth) over the working-tree diff. No Critical findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `connect_websocket`: closing unverifiable sockets with 1013 starts a reconnect storm, because `ConnectService._open` resets `_reconnectAttempts` on `channel.ready`, before auth is answered. Every phone would come back every 5 s for the whole outage, each time reading the database | Fixed: the socket pauses (unregistered, kept open) and resumes on the next check that succeeds, or closes 1008 if that check finds it revoked |
| 2 | Major (pre-existing) | `connect_websocket` ran the synchronous decode (a DB read on a cache miss) on the event loop, so a hung pooler stalled the worker | Fixed: `asyncio.to_thread(_socket_session_live, ...)` |
| 3 | Minor | `AccessGuardMiddleware`: the admin role read answered 500 on a DB failure, not 503 | Fixed: 503 via `session_unavailable_response()` |
| 4 | Minor | `refresh_session`: its own `FOR UPDATE` read answered 500 on a DB failure | Fixed: raises `SessionCheckUnavailable` |
| 5 | Minor | MISSING is not cached, so a stuck client with a purged account's token costs two reads per request (decode plus `_log_session_refusal`) | Skipped: bounded by client polling, and a cached miss could refuse a re-created account; noted in the PR |
| 6 | Nit | `_log_session_refusal` logged UNAVAILABLE as "other account" | Fixed: "unverifiable" |
| 7 | Nit | The logout and push-unregister docstrings say "Always 200"; both can now 503 when the session can't be checked (and already 500'd in a real outage) | Skipped: kept out of those functions to stay clear of the parallel branches; noted in the PR |
| 8 | Design | Optional-auth routes (photos, hours, trailheads, planner, feedback, `_ration`) 503 instead of degrading to guest | No change: they read the DB anyway; documented in design.md |

Tests added for 1, 3 and 4 (`test_session_fail_closed.py`, 20 tests).
