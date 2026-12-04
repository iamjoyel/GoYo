# Performance Phase 4: server settings

Audit items P1-3, T-1, T-2 and T-4 (approved 2026-12-04).

## T-1: some requests could freeze a worker (found and fixed)

Two causes, both ending in SQLAlchemy's 30-second pool timeout:

1. The sign-in checks and seven async functions waited for the database on the event
   loop. With every connection in use, no request could finish and hand one back.
   They now run in threads, and live events go out with `_connect_ws.push`.
2. A finished route with a `response_model` writes its answer in a thread while it
   still holds its connection. With more than about 40 requests waiting in threads
   for a connection, none was left to finish in. Requests now wait for a database
   slot (`_db_slot`) before they take a thread.

Time for a trivial request on one worker, queries slowed to 6 ms (test server on a PC,
SQLite, not the live server). Scripts: `perf_hold.py`, `perf_crowd.py`.

| At the same time | Before, worst | After, worst |
|---|---|---|
| 20 signed-in travellers | 30.2 s, one 503 | 0.10 s, no errors |
| 25 slow reads + 1 admin request | 30.2 s, ten 500s | 0.04 s, no errors |
| 25 slow reads + 1 place review | 30.3 s, nine 500s | 0.05 s, no errors |
| 100 short reads | 30.5 s, forty 500s | 0.35 s, no errors (7 connections) |
| 60 short reads + 55 travellers + admin | not measured | 0.88 s, no errors (7 connections) |

The "After" figures of the first three rows were measured before cause 2 was fixed.

`test_event_loop.py` holds both rules.

## T-2: connection limit (done)

14 connections shared by the workers: 7 each with two workers, 14 with one. The
database's limit of 15 comes from a note in `dev_sqlite.py`; query 3 in
`prod-queries.sql` confirms it. Two connections per worker are kept for the sign-in
checks, so 5 routes at a time use the database with two workers, 12 with one. A route
keeps its slot while it waits for an outside service, so one worker is the better
setting here.

## P1-3: server memory (needs the owner)

After the deploy: turn off `fwupd`, then set one worker. `fwupd` has 11 MB in memory
and 135 MB in swap, so the saving is modest.

## T-4: indexes (nothing added)

Nothing measured so far needs one. `prod-queries.sql` would settle it.
