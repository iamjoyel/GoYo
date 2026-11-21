# Simultaneous check-ins — plan

Baseline: branch `fix/checkin-race` from origin/main a9140c1. Backend CI list
run before and after; result recorded in review.md.

### Task 1 — failing tests
- **Files:** `backend/test_checkin_races.py` (new)
- **Change:** a sequential repeat answers 400 "You already completed this
  place"; a visit recorded mid-request (forced interleave on SQLite via
  `place_points`) answers the same 400, one row, XP 30; a Postgres-only race of
  8 threads on a barrier over 6 rounds: one 200, seven 400s, one row, XP 30 /
  level 2, wallet 10 coins / 2 levels, vault invariant intact.
- **Verify:** `pytest test_checkin_races.py` with `GOYO_TEST_POSTGRES_URL` set
- **Done when:** the interleave and the race fail with the unique violation.
  (Seen: `sqlite3.IntegrityError` / `psycopg2.errors.UniqueViolation
  "_user_place_visit_uc"`.)

### Task 2 — conflict-aware insert
- **Files:** `backend/main.py` `claim_place_visit` (the insert after the
  speed check)
- **Change:** dialect `insert(...).on_conflict_do_nothing().returning(id)`;
  none returned → rollback + 400.
- **Verify:** same command; plus `test_coordinate_guards.py test_coin_races.py`
- **Done when:** all green.

### Task 3 — CI
- **Files:** `.github/workflows/ci-backend.yml`, add `test_checkin_races.py`
  after `test_chat_key_races.py`.
- **Verify:** full CI list locally against Postgres.
