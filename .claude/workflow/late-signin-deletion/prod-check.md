# Production check: deletion records restored after their deadline

**Read-only.** Nothing here writes. Run it in the Supabase SQL editor (or
`psql` against the session pooler) **before** deploying the fix: afterwards
the backfill gives every pending record a `restore_until`, but that changes
nothing about the rows this looks for.

## What the old bug left behind

Before the fix, a sign-in more than 30 days after deletion took the "recycled"
branch in `_reactivate_on_signin`:

- it set the **old** `users` row back to `Active`;
- it set `deleted_accounts.restored = true`.

The daily sweep skips restored records, so that account's data was never
erased.

An in-window restore leaves exactly the same two marks. There is no
`restored_at`, and `_restore_account` writes no audit row, so the ledger alone
cannot tell a late restore from an on-time one. The evidence is the account's
**first sign-in after deleting it**. The app posts a `login_events` row
(`POST /api/app/login-events`) when it signs in, and that row carries the
server's clock.

Timestamps are VARCHAR ISO strings. `deleted_at` and `login_events.created_at`
are naive, written by `datetime.now()` on the VM, where the container runs on
UTC.

## Query 1: restored records, classified

```sql
-- Read-only. One row per deletion record marked restored.
WITH restored AS (
  SELECT d.id                                      AS record_id,
         d.email,
         d.deleted_at::timestamp                   AS deleted_at,
         d.deleted_at::timestamp + interval '30 days' AS deadline,
         d.coins_at_deletion,
         d.paid_levels_at_deletion
  FROM deleted_accounts d
  WHERE d.restored = true
    AND d.deleted_at ~ '^\d{4}-\d{2}-\d{2}T'
),
first_back AS (
  SELECT r.record_id,
         min(le.created_at::timestamp) AS first_sign_in_after_delete
  FROM restored r
  JOIN login_events le
    ON lower(le.user_email) = lower(r.email)
   AND le.created_at ~ '^\d{4}-\d{2}-\d{2}T'
   AND le.created_at::timestamp > r.deleted_at
  GROUP BY r.record_id
)
SELECT r.record_id,
       r.email,
       r.deleted_at,
       r.deadline,
       f.first_sign_in_after_delete,
       CASE
         WHEN f.first_sign_in_after_delete IS NULL     THEN 'unknown (no sign-in recorded)'
         WHEN f.first_sign_in_after_delete > r.deadline THEN 'LATE: restored after the deadline'
         ELSE 'in window'
       END                                         AS verdict,
       u.id     AS user_id,
       u.status AS user_status,
       uc.coins AS wallet_now,
       uc.paid_levels
FROM restored r
LEFT JOIN first_back f ON f.record_id = r.record_id
LEFT JOIN users u       ON lower(u.email)  = lower(r.email)
LEFT JOIN user_coins uc ON lower(uc.user_email) = lower(r.email)
ORDER BY verdict, r.deleted_at;
```

**Corroborating signal.** The late branch also zeroed the wallet and copied
`paid_levels_at_deletion` into `paid_levels`. An in-window restore instead
paid back `min(coins_at_deletion, vault)`. Both drift with later play, so treat
this as a hint, not proof.

**The `unknown` bucket.** These accounts came back with no login event.
Either the app never posted one, or it was an admin "Active" status change on
the Users page, which does not touch the record at all. Check them by hand in
`audit_logs`:

```sql
SELECT created_at, actor, action, detail
FROM audit_logs
WHERE lower(target) = lower('<email>')
ORDER BY created_at;
```

## Query 2: what the fix will act on (context only)

```sql
-- Pending records past their 30 days that the sweep has not erased yet.
-- After the deploy, the first late sign-in or the next daily sweep erases each.
SELECT id, email, deleted_at, purged_at
FROM deleted_accounts
WHERE restored = false
  AND purged_at IS NULL
  AND deleted_at ~ '^\d{4}-\d{2}-\d{2}T'
  AND deleted_at::timestamp + interval '30 days' < now() AT TIME ZONE 'UTC';

-- Deleted users with no open record: the new sign-in code refuses these
-- (403 + a critical audit row) instead of guessing.
SELECT u.id, u.email
FROM users u
WHERE u.status = 'Deleted'
  AND NOT EXISTS (SELECT 1 FROM deleted_accounts d
                  WHERE lower(d.email) = lower(u.email) AND d.restored = false);
```

## What remediation would need (owner's decision; not done)

For each `LATE` row:

1. **Decide on the data first.** The account has been in use since it came
   back, so erasing it now also destroys whatever the traveller did after
   returning.
   - Erasing matches the published promise.
   - Leaving it means the traveller is effectively a new consenting user. The
     option then is to contact them before anything else.
   - Either way it is irreversible or user-facing, so it needs the owner's yes,
     per account.
2. **To erase, do it the way the code does, never with a raw `DELETE`.**
   - **First, soft-delete again** (admin Users page → delete, or
     `_soft_delete_account`). That moves the current wallet into the vault,
     bumps `token_version` so every live session and passkey dies, and files a
     fresh ledger row. A raw `DELETE` of a non-empty `user_coins` row breaks
     `total_minted == vault + sum(wallets)`.
   - **Then make the record past due and erase it.** Set the new ledger row's
     `restore_until` to a past UTC time, then run `POST
     /api/admin/maintenance/purge-deleted`. That runs the locked
     `_erase_deleted_account`, so it is audited (`account_data_purged`) and
     returns any wallet coins to the vault in the same commit.
3. **Afterwards, re-run the coin audit read-only** (standalone SQL, never
   `import main`):

   ```sql
   SELECT v.total_minted,
          v.coins + coalesce((SELECT sum(coins) FROM user_coins), 0) AS held
   FROM global_vault v;
   ```
4. **Tell the traveller.** If you leave the data, say so in the reply to their
   original deletion request.

**After the deploy, confirm the migration ran.** `create_all` never adds a
column:

```sql
SELECT count(*)                         AS records,
       count(restore_until)             AS with_deadline,
       count(*) - count(restore_until)  AS without
FROM deleted_accounts;
```

`without` should be 0. A row with an unreadable `deleted_at` stays NULL on
purpose and counts as past its deadline.

## Query 3: records already past five years (read-only)

The sweep used to skip every restored record before checking its age, so
restored accounts' records were kept indefinitely. After the deploy, the
backfill gives each record a `ledger_expires_at` of deletion + 1825 days, and
the next daily sweep removes the expired ones:

- **Restored records:** only the old row goes. The live account stays.
- **Unrestored records whose erasure is unfinished:** the ledger is retired
  instead of deleted, and the row stays until the erasure succeeds.

Run this before the deploy to see how many are due:

```sql
SELECT restored,
       (purged_at IS NOT NULL) AS erased,
       count(*)                AS past_five_years
FROM deleted_accounts
WHERE deleted_at ~ '^\d{4}-\d{2}-\d{2}T'
  AND deleted_at::timestamp + interval '1825 days' < now() AT TIME ZONE 'UTC'
GROUP BY 1, 2
ORDER BY 1, 2;
```

Run this after the deploy. All three counts should reach 0 within a day; a
retired row stays only while its erasure keeps failing (check
`audit_logs` for `account_purge_failed`):

```sql
SELECT count(*) FILTER (WHERE ledger_expires_at IS NULL)               AS without_expiry,
       count(*) FILTER (WHERE ledger_expires_at::timestamptz < now())  AS expired_not_swept,
       count(*) FILTER (WHERE ledger_retired_at IS NOT NULL)           AS retired_erasure_owed
FROM deleted_accounts;
```
