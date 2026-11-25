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

## Query 4 — bindings the old migration may have got wrong (before deploy)

Until this branch, the daily ownership backfill bound an unbound record to the
sole holder of its address if that holder was Deleted, with no check that they
held the address when the record was made. This lists the open bound records
whose deletion **predates** the bound account's time on the address: its
`email_since` (to the second, since #99) or, where that is NULL, its `joined`
day. After deploy the backfill flags exactly these as
`held_reason = 'bound_but_predates_account'` (it also uses the rename audit
trail and `address_events`, so it can flag a few more than this query; never
fewer). Nothing is unbound.

```sql
BEGIN READ ONLY;

SELECT d.id, d.user_id, d.deleted_at, d.coins_at_deletion, d.restore_until,
       u.status, u.joined,
       to_timestamp(u.email_since) AT TIME ZONE 'UTC' AS email_since_utc
FROM deleted_accounts d
JOIN users u ON u.id = d.user_id
WHERE d.restored = false AND d.ledger_retired_at IS NULL AND d.purged_at IS NULL
  AND lower(u.email) = lower(d.email)
  AND d.deleted_at ~ '^\d{4}-\d{2}-\d{2}'
  AND (   (u.email_since IS NOT NULL
           AND d.deleted_at::timestamp
               < to_timestamp(u.email_since) AT TIME ZONE 'UTC')
       OR (u.email_since IS NULL
           AND u.joined ~ '^[A-Z][a-z]{2} \d{1,2}, \d{4}$'
           AND d.deleted_at::date < to_date(u.joined, 'Mon DD, YYYY')))
ORDER BY d.id;

ROLLBACK;
```

`deleted_at` is a naive server-local time, and the container's clock is UTC,
hence `AT TIME ZONE 'UTC'`. Any row here is a record that may belong to an
earlier holder of the address: before this branch, a sign-in could restore its
coins into the current account, or the sweep could erase that account by it.

## Query 5 — what the backfill decided (after deploy)

`held_reason` is written once per legacy record by the first backfill after
deploy, and never changed by machine afterwards.

```sql
BEGIN READ ONLY;

SELECT held_reason, count(*) AS records,
       count(*) FILTER (WHERE user_id IS NOT NULL) AS still_bound
FROM deleted_accounts
WHERE held_reason IS NOT NULL
GROUP BY held_reason
ORDER BY held_reason;

SELECT count(*) AS unbound_undecided      -- expect 0 once the backfill ran
FROM deleted_accounts
WHERE user_id IS NULL AND held_reason IS NULL
  AND restored = false AND ledger_retired_at IS NULL AND purged_at IS NULL;

ROLLBACK;
```

The reasons:
- `no_account`: nobody holds the address now.
- `several_accounts`: the address matches more than one account.
- `holder_not_deleted`: its only holder is not a deleted account.
- `holder_has_record`: the holder already has an open record of its own.
- `several_records`: more than one record would bind to the same holder.
- `undated_deletion`: `deleted_at` can't be read.
- `unknown_acquired`: the holder's start on the address can't be read.
- `predates_account`: the deletion is older than the holder's time on the address.
- `unproven_same_day`: the deletion is on the holder's first day, and only the day is known.
- `bound_but_predates_account`: query 4's rows.
- `bound_but_unproven_same_day`: an earlier binding whose deletion is from the account's first day on the address (day precision only).

Each one also has a `deletion_record_held` row in `audit_logs`, whose `target`
is `record <id>`.

## How to resolve a held record (not part of this PR)

Decide whose it is, then either bind it so the next sign-in or sweep acts on it
(`UPDATE deleted_accounts SET user_id = <account>, held_reason = NULL WHERE id =
<record>`), or mark it restored if the account is already live again. A
`bound_but_predates_account` record that turns out to be right only needs its
`held_reason` cleared. These are all writes: do them by hand, one record at a
time, on the owner's say-so. Nothing in this branch does them automatically,
and the backfill never revisits a record that has a reason.

## After deploy

Re-run query 1 and run query 5. `held_total` should be unchanged, and
`audit_logs` should start showing `account_purge_held` /
`account_restore_held` rows rather than `account_data_purged` for those ids.
