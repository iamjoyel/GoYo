# Address events: a retention period

## Problem

Sign-up and rename write `address_events` rows: the raw address, the account id, taken or
released, and when. Nothing ever deleted one. So the table was an identifiable record of who held
which address, kept forever. The Privacy Policy (section 9) promises security logs are kept "for a
limited period".

## Who reads an event, and for how long

| Reader | Looks back |
|---|---|
| `_address_blockers`: the reuse fence | `ADDRESS_REUSE_FENCE_S` = 120 s |
| `signup_complete`: a ticket minted before the release | `SIGNUP_TICKET_TTL_MIN` = 30 min |
| `_guard_address_writes`: an address that moved after the writer's session began | that session's life: one request |
| `_guard_address_writes`: "released, and nobody holds it" | unbounded as written; see below |
| A cached session check (`_TV_TTL_S`) | 30 s |
| `backfill_account_ownership`: acquisitions | `users.email_since` holds the same moment, to the second, for every current holder (sign-up and rename both set it) |

## Approach

- **Policy:** `retention.ADDRESS_EVENT_RETENTION_DAYS = 30`, as a policy in `POLICIES`
  (`age_field="at"`, `age_epoch=True`).
- **Why 30 days:** it's more than 24 times the longest technical need (30 minutes). It leaves
  room to look into a rename that went wrong. It's shorter than the 90 days sign-in history is
  kept. A test pins both bounds.
- **Existing rows:** they go by age, the same as new ones.
- **The longer-lived record:** an admin's login-email change is in `audit_logs` (365 days, under
  its own policy). Who holds an address now, and since when, is `users.email` and
  `users.email_since`.
- **Epoch stamps:** `at` is epoch seconds, so `_expire_epoch` compares it in SQL alone. There is
  nothing to parse, so no unreadable stamps.
  - It takes oldest first, `SWEEP_BATCH_SIZE` per sweep, and the delete re-checks its
    condition.
  - A NULL `at` is kept, as everywhere in `retention.py`.
- **Index:** `ix_address_events_at` was already on the model (`index=True`). It is now listed in
  `_ADDITIVE_INDEXES` too, so a database whose table predates it gets it.

**Trade-off, documented on the model:** past 30 days, a write naming a long-released address
that nobody has taken again is no longer refused by the guard. This is safe for two reasons:
- Its session is refused anyway, because the address left that account's token.
- Any row it leaves keyed to the address is a MOVED or OWNED live reference. `_address_blockers`
  checks exactly those, so the row blocks the next taking (409) rather than reaching whoever
  takes the address.

Rejected:
- *Hash the address.* A keyed hash is reversible by whoever holds the key (hash the candidates),
  so it isn't de-identified.
- *Keep the last release of an unheld address forever.* That is the retention this task removes.

## Out of scope

`released` events carry the account id, which nothing reads. It is kept inside the 30 days for
review.
