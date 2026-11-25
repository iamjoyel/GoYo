# Deleted-account identity — production check (read-only)

For the owner to run **before** deploying this branch, in the Supabase SQL editor
(or `psql` against the session pooler). Every statement is a `SELECT`; nothing
is written. Wrap it in `BEGIN READ ONLY; … ROLLBACK;` if you want the database
to enforce that.

"Open" means what the code means: `restored = false` and the ledger not
retired (`ledger_retired_at IS NULL`). "Unpurged" adds `purged_at IS NULL` —
only those still have a restore or an erase ahead of them.

## Query 1 — how many records will now be held

```sql
BEGIN READ ONLY;

WITH open_rec AS (
  SELECT d.id, d.user_id, lower(d.email) AS addr, d.purged_at IS NULL AS unpurged
  FROM deleted_accounts d
  WHERE d.restored = false AND d.ledger_retired_at IS NULL
),
classified AS (
  SELECT o.*,
    (o.user_id IS NULL)                                         AS unbound,
    EXISTS (SELECT 1 FROM users u
            WHERE lower(u.email) = o.addr
              AND (o.user_id IS NULL OR u.id <> o.user_id))     AS other_holder,
    (o.user_id IS NOT NULL
     AND EXISTS (SELECT 1 FROM users u
                 WHERE u.id = o.user_id AND lower(u.email) <> o.addr)
     AND NOT EXISTS (SELECT 1 FROM users u
                     WHERE lower(u.email) = o.addr))            AS account_moved,
    (o.unpurged AND EXISTS (
       SELECT 1 FROM open_rec r
       WHERE r.id <> o.id AND r.unpurged
         AND (r.addr = o.addr
              OR (o.user_id IS NOT NULL AND r.user_id = o.user_id)))) AS ambiguous
  FROM open_rec o
)
SELECT
  count(*)                                                  AS open_records,
  count(*) FILTER (WHERE unpurged)                          AS open_unpurged,
  count(*) FILTER (WHERE unpurged AND unbound)              AS held_unbound,
  count(*) FILTER (WHERE unpurged AND NOT unbound
                     AND other_holder)                      AS held_address_has_other_holder,
  count(*) FILTER (WHERE unpurged AND account_moved)        AS held_account_moved,
  count(*) FILTER (WHERE ambiguous)                         AS held_ambiguous,
  count(*) FILTER (WHERE unpurged AND (unbound OR other_holder
                     OR account_moved OR ambiguous))        AS held_total,
  count(*) FILTER (WHERE NOT unpurged AND unbound)          AS erased_unbound_history
FROM classified;

ROLLBACK;
```

`held_total` is the number the sweep will keep auditing as
`account_purge_held` every day instead of erasing, and the number a sign-in
will answer with the "needs a review" 403. The columns overlap (one record can
be both unbound and ambiguous); `held_total` counts each record once.
`erased_unbound_history` is informational: erased already, nothing more
happens to them.

## Query 2 — Deleted accounts whose sign-in will now be refused

The travellers who will see *"This account was deleted and needs a review
by our team before you can use this address again. Contact
support@goyonders.com"*: a Deleted account
with no open record of its own, or whose own record is held.

```sql
BEGIN READ ONLY;

SELECT
  count(*) FILTER (WHERE own_open = 0)              AS deleted_without_own_record,
  count(*) FILTER (WHERE own_open = 0 AND addr_open > 0)
                                                    AS of_which_have_a_stray_record,
  count(*) FILTER (WHERE own_open > 1)              AS deleted_with_two_own_records
FROM (
  SELECT u.id,
    (SELECT count(*) FROM deleted_accounts d
      WHERE d.user_id = u.id AND d.restored = false
        AND d.ledger_retired_at IS NULL AND d.purged_at IS NULL) AS own_open,
    (SELECT count(*) FROM deleted_accounts d
      WHERE lower(d.email) = lower(u.email)
        AND (d.user_id IS NULL OR d.user_id <> u.id)
        AND d.restored = false AND d.ledger_retired_at IS NULL
        AND d.purged_at IS NULL)                                   AS addr_open
  FROM users u
  WHERE u.status = 'Deleted'
) s;

ROLLBACK;
```

`deleted_without_own_record` minus `of_which_have_a_stray_record` is the
pre-existing "deleted_account_without_record" case (a 403 already, with a
critical audit row); the stray ones move from "restored or erased on a guess"
to "held".

## Query 3 — the held records themselves, to review by hand

Ids and deadlines only; no address is printed (look one up by id when you
review it).

```sql
BEGIN READ ONLY;

SELECT d.id, d.user_id, d.deleted_at, d.restore_until, d.coins_at_deletion,
       (SELECT u.id FROM users u WHERE lower(u.email) = lower(d.email)) AS address_holder,
       (SELECT u.status FROM users u WHERE lower(u.email) = lower(d.email)) AS holder_status
FROM deleted_accounts d
WHERE d.restored = false AND d.ledger_retired_at IS NULL AND d.purged_at IS NULL
  AND (d.user_id IS NULL
       OR EXISTS (SELECT 1 FROM users u
                  WHERE lower(u.email) = lower(d.email) AND u.id <> d.user_id)
       OR EXISTS (SELECT 1 FROM users u
                  WHERE u.id = d.user_id AND lower(u.email) <> lower(d.email))
       OR EXISTS (SELECT 1 FROM deleted_accounts r
                  WHERE r.id <> d.id AND r.restored = false
                    AND r.ledger_retired_at IS NULL AND r.purged_at IS NULL
                    AND (lower(r.email) = lower(d.email)
                         OR (d.user_id IS NOT NULL AND r.user_id = d.user_id))))
ORDER BY d.id;

ROLLBACK;
```

## How to resolve a held record (not part of this PR)

Decide whose it is, then either bind it (`UPDATE deleted_accounts SET user_id
= <account> WHERE id = <record>`) so the next sign-in or sweep acts on it, or
mark it restored if the account is already live again. Both are writes: do
them by hand, one record at a time, on the owner's say-so — nothing in this
branch does it automatically.

## After deploy

Re-run query 1. `held_total` should be unchanged (nothing is resolved by the
deploy), and `audit_logs` should start showing `account_purge_held` /
`account_restore_held` rows rather than `account_data_purged` for those ids.
