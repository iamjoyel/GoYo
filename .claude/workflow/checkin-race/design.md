# Simultaneous check-ins — design

Scope and fix direction were set by the owner's report (2026-11-20) and the
brief from the session that started this one; no open design questions.

## Problem
`POST /api/app/places/{id}/visit` looked for an existing visit, ran the GPS
checks, then inserted. Two requests for the same traveller and spot (a double
tap, or the offline queue retrying while a live claim is in flight) could both
pass the look-up. The `_user_place_visit_uc` constraint kept the second row out,
so XP was never paid twice, but the losing request died on `IntegrityError` at
commit and answered **500** for a visit that had succeeded.

## Approach
Replace `db.add(PlaceVisit(...)); db.commit()` with
`INSERT … ON CONFLICT DO NOTHING RETURNING id` (Postgres and SQLite dialect
inserts). No row back → roll back and raise the existing
`400 "You already completed this place"`.

- No conflict target: the pair is the table's only unique key besides the
  serial id, and a column target is an error on a database whose unique index
  doesn't match exactly. Behaviour is the same as `(user_email, place_id)`.
- Rejected: catching `IntegrityError` at commit. It works, but the owner asked
  for the constraint to decide in the statement, and the catch would also
  swallow any other integrity failure as "already completed".
- Rejected: an advisory lock per (user, place). More machinery for what one
  statement settles.

## What is awarded, and why nothing else moves
XP is not stored separately: `user_progress` sums `points_awarded` over the
user's visit rows. Coins settle from that level in `_sync_coins` under the vault
lock and are idempotent. The handler sends no push and keeps no streak or place
stats. So the visit row is the only award, the loser writes nothing, and a crash
after the commit leaves a visit whose XP exists and whose coins settle on the
next `/progress`.

## Scope
In: the insert in `claim_place_visit`, tests, the CI list.
Out: the GPS / NaN guards (#69, untouched), `place_visits` keying (the
account-id migration), the app (it already reads the 400 as "done").

## Touched surfaces
- `backend/main.py`: `claim_place_visit` only.
- `backend/test_checkin_races.py` (new), `.github/workflows/ci-backend.yml`.

## Data & API changes
None. Same status codes and bodies; a race loser now gets the 400 instead of
a 500.

## Risks & unknowns
- Assumes production's `place_visits` has the unique constraint (the owner's
  report says the database already refuses the duplicate). Without it, the
  untargeted clause would insert a duplicate exactly as the old code did,
  rather than failing every check-in.
