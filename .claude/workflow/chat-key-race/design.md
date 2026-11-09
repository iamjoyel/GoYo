# Connect chat key: one key per conversation under concurrency — design

## Problem
When both people in a new Connect match open the chat at the same moment, each
`POST /api/connect/chat/{match_id}/key` can mint its own chat key. The unique
constraint is `(match_id, user_email)`, so both inserts succeed, and from then
on each side seals messages with a key the other does not hold: the
conversation is unreadable between them, permanently, and nothing reports it.

## Race, confirmed by reading `connect_chat_key` (main.py ~12387)
1. A: no row for (M, A); no row for (M, B) → `new_key()` = k1.
2. B: no row for (M, B); no row for (M, A) (A has not committed) → k2.
3. A inserts (M, A, wrap(k1)); B inserts (M, B, wrap(k2)). Different keys,
   so the IntegrityError fallback never fires. Both commit.
The same holds for one person's two devices only when the rows collide, which
the fallback already handles; the cross-participant case is the bug.

## Approach
In `connect_chat_key`, after the existing fast path (caller already has a row):
1. Load the caller's master key first (`_master_key_for` may commit, and a commit
   would release a transaction lock).
2. `_lock_chat_key(db, match_id)`: on Postgres
   `pg_advisory_xact_lock(<"GoCk" class>, match_id)` (two-int form, a key space
   that cannot collide with the schema and vault locks); SQLite: no-op, like
   `_get_vault` / `_begin_schema_lock`.
3. Re-check both rows inside the lock. Caller's row now exists → return it.
   Other side's row exists → reissue that key (unchanged behaviour).
4. Otherwise mint ONE key and write it for BOTH participants in the same
   transaction, wrapped under each one's master key, inserted in a fixed
   (sorted e-mail) order. The other side's master key is only looked up, never
   created here, so nothing inside the lock commits. If they have none yet,
   only the caller's row is written and the lock covers them.
5. One commit, which releases the lock. The IntegrityError fallback stays, and
   now also returns 500 instead of crashing when the winner's row won't open.

Writing both rows at once is what makes SQLite (and a Postgres whose lock
could not be taken) safe too: a second concurrent minter's insert collides on
the other side's row, rolls back, and reads the winner's key.

Rejected: a per-conversation key table (schema change and migration for the
same guarantee); `SELECT ... FOR UPDATE` on the match row (couples chat keys to
every other match write); a session-level advisory lock (survives in the pool).

## Scope
In: `connect_chat_key` and a new `_lock_chat_key` helper, tests, CI list,
a read-only diagnostic query in the PR.
Out: repairing already-diverged matches (needs the owner, and a decision about
messages sealed under the losing key); the matching race in `_master_key_for`
(first master-key creation from two devices raises an unhandled IntegrityError,
a 500 rather than a split key — noted as a follow-up).

## Touched surfaces
backend only: `backend/main.py` (key custody block), new
`backend/test_chat_key_races.py`, `.github/workflows/ci-backend.yml`.

## Data & API changes
None. Same tables, same wrapping (`key_service.wrap_chat_key`), same response.
Behavioural change: the first key request now also writes the other
participant's wrapped copy when they already have a master key.

## Risks & unknowns
- A commit between taking the lock and the final commit would silently drop
  the lock: nothing in that window may call `_master_key_for` for a user
  without a row. Guarded by using a read-only master lookup there.
- Matches that already diverged stay diverged; the PR carries a query to find
  candidates and what a repair needs.
