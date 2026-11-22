# Retention batch filter — design

## Problem
The retention sweep (`backend/retention.py`, `_expire`) read the oldest 5,000 rows of a table and
only then asked which of them could go. 5,000 older saved itineraries would fill that batch on
every run, and an expired unsaved plan behind them was never deleted. That breaks the 14-day
promise in the Privacy policy. The same shape let 5,000 blank (`""`) stamps hide every expired
row. Mixed timestamp formats also sorted out of time order within a day. Finally, the delete went
by id alone, so a plan saved between the select and the delete was deleted anyway.

Today nothing in `main.py` ever sets `saved_itinerary_id`, so the 5,000-saved-plans case cannot
happen in production yet. It becomes possible as soon as saving links back to the generated plan.

## Approach
Move the eligibility test into the query, then take the batch:
- **Shaped like a date:** `col LIKE '____-__-__%'` excludes NULL and `""`.
- **Index-friendly range:** `col < <cutoff day + 1>`.
- **Exact cut:** `replace(col, 'T', ' ') < cutoff.isoformat(sep=' ')`.
- **Policy rule:** each policy's own `eligible` condition, now a SQL clause instead of a Python
  check on the row.
- **Order:** by `replace(col,'T',' ')`, then `id`, then `LIMIT SWEEP_BATCH_SIZE`.

The Python `_parse` check stays as a second guard, and offset stamps are converted to local naive
time.

The delete then asks again:
1. `SELECT id … WHERE id IN (batch) AND <same conditions> FOR UPDATE`;
2. cascade for the locked ids;
3. `DELETE … WHERE id IN (locked) AND <same conditions>`;
4. commit.

**Why an expression and not a backfill or new column:** the two stored shapes (ISO with `T`, and
the legacy `YYYY-MM-DD HH:MM:SS`) differ only in the separator. With the `T` made a space, text
order is time order on both SQLite and Postgres. That needs no data rewrite, no `_ADDITIVE_COLUMNS`
entry and no `main.py` change. A backfill would rewrite stamps other code displays. A new column
would mean a dual write in `main.py`, which other open PRs are editing.

## Scope
**In scope:** `_expire`, the `eligible`/`cascade` contract, and the three policies that used
`eligible`: generated_itineraries, nearby_device_keys and safety_reports. The new filter also
covers every other policy, so blank stamps and format misordering are fixed table-wide.

**Out of scope:** making the app set `saved_itinerary_id`.

## Touched surfaces
backend only: `backend/retention.py` and `backend/test_retention.py`.

## Data & API changes
None. No schema change, and no endpoint change.

## Risks & unknowns
- The Postgres SQL is proven only by the CI-only test (`GOYO_TEST_POSTGRES_URL`).
- On SQLite, FOR UPDATE is a no-op, so a save landing between the re-check and the cascade could
  lose the plan's items. This affects dev and test only.
- Rows shaped like a date that don't parse still take batch slots. No writer produces them.
