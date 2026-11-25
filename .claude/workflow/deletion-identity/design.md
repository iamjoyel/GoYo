# Deleted-account identity check — design

## Problem

Signing back in to a deleted account picks the deletion record by **address**
(`_deletion_record(db, email)`: the newest open record for that email) and then
restores it, or erases the account behind it, without checking that the record
was filed for the account signing in. The sweep does check (`_erase_held`), the
sign-in path does not. With legacy records that carry no account id, or an
address that has had more than one holder, a sign-in can:

- pay another record's `coins_at_deletion` out of the vault into this wallet;
- erase the current holder of the address: `_erase_deleted_account` falls back
  to "whoever holds `rec.email` now" when `rec.user_id` is NULL, and
  `purge_personal_data(email, None)` looks the user up by address.

## Approach

One identity rule, enforced inside the shared operations, so every caller
(Google, Apple, password and email-code sign-in, sign-up completion, the
profile load, the daily sweep, ledger expiry, the admin "purge now" route)
gets it without remembering to ask:

- `_deletion_hold(db, rec, account_id) -> Optional[str]` replaces
  `_erase_held`. A record may be acted on for `account_id` only when:
  1. it is bound (`rec.user_id` is set) — else *"unbound record"*;
  2. it is bound to `account_id` — else *"the record belongs to another account"*;
  3. nobody else holds `rec.email` — else *"the address has another holder"*;
  4. the account, if its row still exists, still lives at `rec.email` —
     else *"the account has moved to another address"* (an erase goes by
     that address for the MOVED tables, so it would miss the account's rows
     and hit whatever is at the old address);
  5. no other open record (unrestored, unpurged, ledger not retired) exists for
     the same account or the same address — else *"more than one open
     deletion record"*.
- `_lock_deletion_record(db, rec_id, account_id=None)` locks by id **and**
  account id when one is given (`SELECT … WHERE id = ? AND user_id = ? FOR
  UPDATE`). Only ledger expiry, which acts on no account, locks by id alone.
- `_restore_account(db, user, rec)` locks by `(rec.id, user.id)` and refuses
  (returns False, writes nothing, audits `account_restore_held`) when
  `_deletion_hold` names a reason.
- `_erase_deleted_account(db, rec, via, account_id)` checks `_deletion_hold`
  under the caller's lock and returns None — nothing written, lock released,
  `account_purge_held` audited — when held. The `_account_id(rec.email)`
  fallback is gone: the wallet and the rows are the record's own account's.
- `purge_personal_data(db, email, user_id=None)` no longer looks an account up
  by address. With no `user_id` it erases only address-keyed rows, and refuses
  (RuntimeError) if the address has a holder — the erase of a live holder has
  to be asked for by that holder's id.
- `_reactivate_on_signin(db, user)` selects the newest open record **bound to
  `user.id`** (`_deletion_record_for_account`), locks it by `(id, user.id)`,
  re-reads the user by id, and asks `_deletion_hold` before deciding. When
  there is no record bound to the account but an open one for the address,
  that record is held, not used.

Rejected: checking identity only in `_reactivate_on_signin` (the next caller
forgets it — the report's point); restoring the newest of several records
(which one's coins?); erasing an unbound record when the address has exactly
one holder (that is the fallback the report names).

## What the user sees

- **Active holder of an address with a held old record:** nothing changes;
  `_reactivate_on_signin` returns "active" before it looks at any record.
- **Deleted account, own bound record, nothing ambiguous:** PR #94's rules
  unchanged — restore inside `restore_until`, erase past it (the sign-up flow
  for Google/Apple/sign-up completion, 401 for password, 404 for the profile).
- **Deleted account whose record is held** (unbound, bound elsewhere, address
  moved, or more than one open record): HTTP 403, *"This account was deleted
  and needs a review by our team before you can use this address again.
  Contact support@goyonders.com and we'll sort it out."* No balance restored, nothing erased, no ledger
  field changed; one `account_restore_held` audit row (warning).

## Scope

In: `_deletion_hold`, `_deletion_record_for_account`, `_lock_deletion_record`,
`_restore_account`, `_erase_deleted_account`, `_reactivate_on_signin`,
`purge_personal_data` (lookup only), `_expire_ledger`, `run_deletion_maintenance`;
tests; a read-only production query.

Out: the read routes the "Scope owner reads to the token's account ID" session
is changing (`get_user_profile` keeps its call unchanged); the admin status PUT
that can still undelete an account; the 5-year retire of held records (#102
keeps doing it: past five years a held record can be neither restored nor
erased, and retiring zeroes only its coin figures, as before).

## Touched surfaces

backend only — `backend/main.py` (deletion lifecycle block ~9409–10183,
`purge_personal_data` lookup), new `backend/test_deletion_identity.py`,
`.github/workflows/ci-backend.yml`, and the direct `purge_personal_data(db,
email)` calls in older tests that relied on the address lookup.

## Data & API changes

No schema change. One new 403 detail on the sign-in routes for held records.

## Risks & unknowns

- Production has unbound legacy records (pre-#99) and the 2026-07-27 rename.
  Any Deleted account whose only record is unbound now gets the 403 instead of
  a restore. `prod-check.md` counts them before deploy.
- Ambiguity is strict: a Deleted account with its own record *and* a stray open
  record at the same address is held. Rare by construction (a second delete
  needs a restore first), and safer than guessing.

---

# Addendum — binding legacy records only on evidence (second owner report)

## Problem

The ID check above is only as good as the binding behind it. The daily
ownership backfill (`backfill_account_ownership` → `account_ownership.bind_deletions`)
bound any unbound record to the sole current holder of its address whenever
that holder was Deleted. It never checked that the holder held the address
when the record was made. And because it runs daily, a record left unbound
could become bindable later: a later holder deleting their own account was
enough. Once bound wrongly, `rec.user_id == account_id` passes, and the old
record's coins or erase land on the later holder.

## Approach

- **Evidence only.** `deletion_decision` binds a record only if the address
  has one holder, that holder is Deleted with no open record of its own, and
  the record's `deleted_at` falls **after** the holder took the address.
  `ownership_start` takes the latest of:
  - `joined` (the creation day);
  - the rename audit trail (`acquired_day`);
  - `email_since` and `address_events.acquired` (to the second, since #99).

  The precise stamp is used only when it is the latest. Since then nobody else
  can have held the address, so a deletion filed under it is theirs. Before
  that, or on the holder's first day when only the day is known, it may be an
  earlier holder's, and is held.
- **Held stays held.** The new column `deleted_accounts.held_reason`, added
  through `_ADDITIVE_COLUMNS`, records why. `bind_deletions` looks only at
  records with no `user_id` and no `held_reason`, so each legacy record is
  decided once. Later account changes never turn it into a binding: a binding
  is added on evidence only, never by elimination.
- **Earlier wrong bindings.** A bound open record whose deletion predates its
  account's time on that address is flagged `bound_but_predates_account`. It
  keeps its `user_id`; nothing is unbound by machine.
- **The lifecycle honours it.** `_deletion_hold` returns "held for review"
  whenever `held_reason` is set.
- **One extra guard.** `_erase_deleted_account` also refuses an account whose
  status is not Deleted, whatever the record says. A wrong binding to an
  Active account used to be erased by the sweep; the red test showed it.
- **Audit and counts.** Each newly held record gets a `deletion_record_held`
  audit row (reason only, target `record <id>`). The log line carries counts,
  never an address.

## Data change

`deleted_accounts.held_reason VARCHAR NULL`, via the guarded additive
migration, for SQLite and Postgres.

## Risks

- `account_cutover_status.deletions_bound` still counts open unbound records,
  held ones included. So renames stay off until the owner settles them, as
  before.
- `prod-check.md` queries 4 and 5 show what the first backfill after deploy
  will decide.
