# Case collisions: production checks (read-only)

Run these in the Supabase SQL editor, or run `docker compose exec backend python case_collision_check.py`
on the VM, which runs the same queries in a READ ONLY transaction. **Queries 1–3 are SELECTs.**
Template C is a write, for the owner to run by hand, one reviewed pair at a time. Nothing here was
run against production while building this change.

Never `import main` in the container to look at data: importing it runs the startup backfills.

## 1. Addresses held by more than one account (case and spaces ignored)

```sql
SELECT lower(trim(email)) AS address, count(*) AS accounts,
       array_agg(id ORDER BY id) AS ids,
       array_agg(email ORDER BY id) AS spellings
FROM users
WHERE email IS NOT NULL
GROUP BY lower(trim(email))
HAVING count(*) > 1
ORDER BY 1;
```

**No rows** means the normalised unique index can be considered (section D). **Any rows** means it
must not be added yet.

## 2. For each such account: what it owns, and how it was last used

```sql
WITH pairs AS (
  SELECT lower(trim(email)) AS address FROM users WHERE email IS NOT NULL
  GROUP BY 1 HAVING count(*) > 1)
SELECT u.id, u.email, u.status, u.role, u.joined, u.email_since, u.token_version,
  (SELECT count(*) FROM saved_itineraries x WHERE x.user_id = u.id)        AS itineraries,
  (SELECT count(*) FROM saved_places x WHERE x.user_id = u.id)             AS saved_places,
  (SELECT count(*) FROM place_visits x WHERE x.user_id = u.id)             AS visits,
  (SELECT count(*) FROM visit_photos x WHERE x.user_id = u.id)             AS photos,
  (SELECT count(*) FROM place_ratings x WHERE x.user_id = u.id)            AS ratings,
  (SELECT count(*) FROM user_coins x WHERE x.user_id = u.id)               AS wallets,
  (SELECT count(*) FROM generated_itineraries x WHERE x.user_id = u.id)    AS generated,
  (SELECT count(*) FROM behaviour_events x WHERE x.user_id = u.id)         AS behaviour,
  (SELECT count(*) FROM user_preference_profiles x WHERE x.user_id = u.id) AS pref_profiles,
  (SELECT count(*) FROM login_events x WHERE x.user_id = u.id)             AS login_events,
  (SELECT max(created_at) FROM login_events x WHERE x.user_id = u.id)      AS last_login_event,
  (SELECT count(*) FROM app_feedback x WHERE x.user_id = u.id)             AS feedback
FROM users u JOIN pairs p ON lower(trim(u.email)) = p.address
ORDER BY p.address, u.id;
```

## 3. Address-keyed (MOVED) rows each pair may share

These tables record an address, not an account. Rows stored in the lower-cased spelling cannot be
attributed to either account of a pair without a person deciding.

```sql
WITH pairs AS (
  SELECT lower(trim(email)) AS address FROM users WHERE email IS NOT NULL
  GROUP BY 1 HAVING count(*) > 1)
SELECT p.address, t.tbl, t.spelling, t.n FROM pairs p
CROSS JOIN LATERAL (
            SELECT 'connect_profiles' AS tbl, user_email AS spelling, count(*) AS n FROM connect_profiles WHERE lower(trim(user_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'connect_matches.user_a', user_a, count(*) FROM connect_matches WHERE lower(trim(user_a)) = p.address GROUP BY 2
  UNION ALL SELECT 'connect_matches.user_b', user_b, count(*) FROM connect_matches WHERE lower(trim(user_b)) = p.address GROUP BY 2
  UNION ALL SELECT 'connect_notifications', user_email, count(*) FROM connect_notifications WHERE lower(trim(user_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'support_messages', user_email, count(*) FROM support_messages WHERE lower(trim(user_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'support_threads', user_email, count(*) FROM support_threads WHERE lower(trim(user_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'push_devices', user_email, count(*) FROM push_devices WHERE lower(trim(user_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'referrals.referrer_email', referrer_email, count(*) FROM referrals WHERE lower(trim(referrer_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'referrals.referred_email', referred_email, count(*) FROM referrals WHERE lower(trim(referred_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'connect_blocks.blocker_email', blocker_email, count(*) FROM connect_blocks WHERE lower(trim(blocker_email)) = p.address GROUP BY 2
  UNION ALL SELECT 'nearby_device_keys', user_email, count(*) FROM nearby_device_keys WHERE lower(trim(user_email)) = p.address GROUP BY 2
) t
ORDER BY 1, 2, 3;
```

A row whose `spelling` exactly matches one account's `users.email` is that spelling's. A row in a
spelling that matches neither account, typically the lower-cased one when both accounts are
mixed-case, is ambiguous.

## C. Remediation template: one pair, by hand, reviewed (WRITES)

Only after deciding, from queries 2 and 3, which account is the person's usual one. This keeps both
accounts and gives the other a distinct address. Nothing is merged, and owned rows stay with their
account id.

Fill in `:keep_id`, `:other_id` and `:new_address`. The new address is one the person controls, for
example their `+legacy` alias, and it must not match any users row in any case (re-run query 1 with
it first).

```sql
BEGIN;
-- Both rows, locked, exactly as expected.
SELECT id, email, email_since, token_version FROM users
 WHERE id IN (:keep_id, :other_id) FOR UPDATE;

UPDATE users
   SET email = :new_address,
       email_since = extract(epoch FROM now())::bigint,
       token_version = coalesce(token_version, 0) + 1   -- its sessions end
 WHERE id = :other_id;

-- Owned rows already follow users.id. Their user_email is only a label; refresh
-- it so the admin views read right (one statement per OWNED table, same shape):
UPDATE saved_itineraries SET user_email = :new_address WHERE user_id = :other_id;
-- ...saved_places, place_visits, visit_photos, place_ratings,
--    generated_itineraries, behaviour_events, user_preference_profiles,
--    login_events, app_feedback
-- NOT user_coins: see the note below.

-- MOVED rows in EXACTLY the other account's old spelling go with it. Ambiguous
-- rows (query 3) are decided one by one and recorded in ownership_reviews.
COMMIT;
```

**Never change `user_coins.user_email` while the wallet seal is v1**, which production is on today
(`GOYO_WALLET_SEAL` unset). The v1 seal (`_coin_signature`) is computed over that column, so a
relabelled wallet reads as tampered and stops paying out. The wallet is found by `user_id` either way,
so leaving its label alone is harmless. Under v2, the seal covers `user_id` instead.

## D. The normalised unique index

Query 1 was run against production on 2026-11-25 and returned no rows. The index then shipped in the
follow-up PR (`fix/users-email-index`). `_create_users_email_index` runs at the end of the startup
migration:

```sql
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_email_lower ON users (lower(trim(email)));
```

It uses the same expression as query 1, so the check and the index agree. If a pair exists, the index
is skipped with a `[schema] could not create ux_users_email_lower` log line that names
`case_collision_check.py`, and it is retried on every start. So after the deploy, confirm it landed:

```sql
SELECT indexname, indexdef FROM pg_indexes
 WHERE tablename = 'users' AND indexname = 'ux_users_email_lower';
```
