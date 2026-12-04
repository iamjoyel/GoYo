# Performance Phase 4: server settings

Audit items P1-3, T-1, T-2 and T-4 (approved 2026-12-04).

## T-1: some requests could freeze a worker (found and fixed)

Two causes, both ending in SQLAlchemy's 30-second pool timeout:

1. The sign-in checks and seven async functions waited for the database on the event
   loop. With every connection in use, no request could finish and hand one back.
   They now run in threads, and live events go out with `_connect_ws.push`.
2. A finished route with a `response_model` writes its answer in a thread while it
   still holds its connection. With more than about 40 requests waiting in threads
   for a connection, none was left to finish in. At most 30 database requests are let in at once
   (`_db_slot`), fewer than the 40 threads, and the sign-in checks have ten threads of
   their own.

Time for a trivial request on one worker, queries slowed to 6 ms (test server on a PC,
SQLite, not the live server). Scripts: `perf_hold.py`, `perf_crowd.py`.

| At the same time | Before, worst | After, worst |
|---|---|---|
| 20 signed-in travellers | 30.2 s, one 503 | 0.10 s, no errors |
| 25 slow reads + 1 admin request | 30.2 s, ten 500s | 0.04 s, no errors |
| 25 slow reads + 1 place review | 30.3 s, nine 500s | 0.05 s, no errors |
| 100 short reads | 30.5 s, forty 500s | 0.66 s, no errors (7 connections) |
| 60 short reads + 55 travellers + admin | not measured | 0.49 s, no errors (7 connections) |
| 20 requests waiting on a slow outside service + 20 travellers | not measured | 0.09 s, no errors (7 connections) |

The "After" figures of the first three rows were measured before cause 2 was fixed.

`test_event_loop.py` holds both rules.

## T-2: connection limit (done)

14 connections shared by the workers: 7 each with two workers, 14 with one. The
database's limit of 15 comes from a note in `dev_sqlite.py`; query 3 in
`prod-queries.sql` confirms it. Home and trip planning now hand their connection back
before they wait on outside services: a cold plan held one for about a minute.

## P1-3: server memory (needs the owner)

After the deploy: turn off `fwupd`, then set one worker. `fwupd` has 11 MB in memory
and 135 MB in swap, so the saving is modest.

## T-4: indexes (nothing added)

Nothing measured so far needs one. `prod-queries.sql` would settle it.
