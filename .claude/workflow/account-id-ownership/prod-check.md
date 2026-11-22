# Account-ID ownership: production checks (read-only)

Run these in the Supabase SQL editor, or with `psql` on the session pooler. **Every query here is a
SELECT.** The only writes on this page are the templates in section C. They are for the owner to
run by hand, one reviewed row at a time, after the deploy.

Never `import main` in the container to look at data: importing it runs the startup backfills.

Order (design.md, "Wallet cutover and rollback"):
- **Section A** before deploying.
- **Step 0:** record the live image digest (D0), as in `goyo-deployment.md`.
- **Step 1:** deploy with `GOYO_WALLET_SEAL` unset.
- **Section B.**
- **Step 3:** set `GOYO_WALLET_SEAL=v2` and restart.
- **B4 and B5** again.

## A. Before deploying: measure what the backfill will meet

### A0. Rename history and audit coverage

The backfill proves an address never changed hands from the audit log. That only works if the log
reaches back to before the first rename. The rename route shipped on 2026-07-27, and audit rows are
kept 365 days.

```sql
-- Must be on or before 2026-07-27, or the earliest rename below.
SELECT min(created_at) AS audit_coverage_start FROM audit_logs;

-- Every login-email change. Rows before #92 record only the NEW address (actor); the
-- address they freed is unknown, so any account that took its address on or after
-- such a day cannot be proven single-holder (its undated and same-day rows quarantine).
SELECT created_at, actor, target, detail
FROM audit_logs WHERE action = 'admin_login_email_changed' ORDER BY created_at;
```

The owner may know an old address that a rename freed (an earlier admin login). Match it with A3
below: its leftovers show up there under that address.

### A1–A3. Rows by what their address resolves to; predating rows; leftovers

- **A1:** rows by what their address resolves to.
- **A2:** dated rows that predate their holder, or fall on the holder's first day.
- **A3:** addresses with MOVED leftovers and no account.

These queries are generated from `ACCOUNT_EMAIL_COLUMNS`, so they cover every registered column.

- **`no_account` and `several_accounts`** (A1) will be quarantined.
- **`predates_account`** (A2) will be quarantined.
- **`same_day`** (A2), and **all of `saved_places`, `place_ratings`, `user_coins` and `user_preference_profiles`** (undated), are owned only if the address passes the single-holder proof: no unsettled deletion, and no rename (A0) that could have freed it.
- **Each address in A3** will be refused to a new signup (409) until reviewed.

```sql
-- A1. Every OWNED row by what its address resolves to today.
WITH u AS (SELECT lower(trim(email)) AS a, count(*) AS n FROM users GROUP BY 1)
SELECT 'saved_itineraries' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM saved_itineraries x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'saved_places' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM saved_places x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'place_visits' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM place_visits x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'visit_photos' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM visit_photos x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'place_ratings' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM place_ratings x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'user_coins' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM user_coins x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'generated_itineraries' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM generated_itineraries x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'behaviour_events' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM behaviour_events x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'user_preference_profiles' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM user_preference_profiles x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'login_events' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM login_events x LEFT JOIN u ON u.a = lower(trim(x.user_email))
UNION ALL
SELECT 'app_feedback' AS tbl,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') = '') AS no_address,
  count(*) FILTER (WHERE coalesce(trim(x.user_email), '') <> '' AND u.n IS NULL) AS no_account,
  count(*) FILTER (WHERE u.n > 1) AS several_accounts,
  count(*) FILTER (WHERE u.n = 1) AS one_account
FROM app_feedback x LEFT JOIN u ON u.a = lower(trim(x.user_email));

-- A2. Dated OWNED rows written before their address holder joined (predates_account),
--     and on the very day (same-day: owned only if the address is proven single-holder).
WITH u AS (SELECT lower(trim(email)) AS a, min(to_date(joined, 'Mon DD, YYYY')) AS joined_day
           FROM users WHERE joined ~ '^[A-Z][a-z]{2} [0-9]{2}, [0-9]{4}$' GROUP BY 1 HAVING count(*) = 1)
SELECT 'saved_itineraries' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM saved_itineraries x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'place_visits' AS tbl,
  count(*) FILTER (WHERE left(x.visited_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.visited_at, 10)::date = u.joined_day) AS same_day
FROM place_visits x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.visited_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'visit_photos' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM visit_photos x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'generated_itineraries' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM generated_itineraries x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'behaviour_events' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM behaviour_events x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'login_events' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM login_events x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
UNION ALL
SELECT 'app_feedback' AS tbl,
  count(*) FILTER (WHERE left(x.created_at, 10)::date < u.joined_day) AS predates_account,
  count(*) FILTER (WHERE left(x.created_at, 10)::date = u.joined_day) AS same_day
FROM app_feedback x JOIN u ON u.a = lower(trim(x.user_email))
WHERE x.created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}';

-- A3. Addresses that still have MOVED rows but no account: each one blocks a
--     future signup at that address until reviewed (and are likely rename leftovers).
WITH refs AS (
  SELECT lower(trim(assignee_email)) AS a, 'app_feedback.assignee_email' AS col FROM app_feedback
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_profiles.user_email' AS col FROM connect_profiles
UNION ALL
  SELECT lower(trim(swiper_email)) AS a, 'connect_swipes.swiper_email' AS col FROM connect_swipes
UNION ALL
  SELECT lower(trim(target_email)) AS a, 'connect_swipes.target_email' AS col FROM connect_swipes
UNION ALL
  SELECT lower(trim(user_a)) AS a, 'connect_matches.user_a' AS col FROM connect_matches
UNION ALL
  SELECT lower(trim(user_b)) AS a, 'connect_matches.user_b' AS col FROM connect_matches
UNION ALL
  SELECT lower(trim(sender_email)) AS a, 'connect_messages.sender_email' AS col FROM connect_messages
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_master_keys.user_email' AS col FROM connect_master_keys
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_chat_keys.user_email' AS col FROM connect_chat_keys
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_message_likes.user_email' AS col FROM connect_message_likes
UNION ALL
  SELECT lower(trim(reporter_email)) AS a, 'connect_reports.reporter_email' AS col FROM connect_reports
UNION ALL
  SELECT lower(trim(reported_email)) AS a, 'connect_reports.reported_email' AS col FROM connect_reports
UNION ALL
  SELECT lower(trim(reporter_email)) AS a, 'mesh_reports.reporter_email' AS col FROM mesh_reports
UNION ALL
  SELECT lower(trim(blocker_email)) AS a, 'connect_blocks.blocker_email' AS col FROM connect_blocks
UNION ALL
  SELECT lower(trim(blocked_email)) AS a, 'connect_blocks.blocked_email' AS col FROM connect_blocks
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_image_hashes.user_email' AS col FROM connect_image_hashes
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_notifications.user_email' AS col FROM connect_notifications
UNION ALL
  SELECT lower(trim(sender_email)) AS a, 'connect_intros.sender_email' AS col FROM connect_intros
UNION ALL
  SELECT lower(trim(target_email)) AS a, 'connect_intros.target_email' AS col FROM connect_intros
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'connect_mutes.user_email' AS col FROM connect_mutes
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'nearby_device_keys.user_email' AS col FROM nearby_device_keys
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'nearby_key_challenges.user_email' AS col FROM nearby_key_challenges
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'nearby_preferences.user_email' AS col FROM nearby_preferences
UNION ALL
  SELECT lower(trim(blocker_email)) AS a, 'nearby_blocks.blocker_email' AS col FROM nearby_blocks
UNION ALL
  SELECT lower(trim(blocked_email)) AS a, 'nearby_blocks.blocked_email' AS col FROM nearby_blocks
UNION ALL
  SELECT lower(trim(uploaded_by)) AS a, 'nearby_link_consents.uploaded_by' AS col FROM nearby_link_consents
UNION ALL
  SELECT lower(trim(reporter_email)) AS a, 'safety_reports.reporter_email' AS col FROM safety_reports
UNION ALL
  SELECT lower(trim(reported_email)) AS a, 'safety_reports.reported_email' AS col FROM safety_reports
UNION ALL
  SELECT lower(trim(assigned_to)) AS a, 'safety_reports.assigned_to' AS col FROM safety_reports
UNION ALL
  SELECT lower(trim(subject_email)) AS a, 'risk_signals.subject_email' AS col FROM risk_signals
UNION ALL
  SELECT lower(trim(subject_email)) AS a, 'moderation_actions.subject_email' AS col FROM moderation_actions
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'moderation_appeals.user_email' AS col FROM moderation_appeals
UNION ALL
  SELECT lower(trim(referrer_email)) AS a, 'referrals.referrer_email' AS col FROM referrals
UNION ALL
  SELECT lower(trim(referred_email)) AS a, 'referrals.referred_email' AS col FROM referrals
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'support_messages.user_email' AS col FROM support_messages
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'support_threads.user_email' AS col FROM support_threads
UNION ALL
  SELECT lower(trim(assignee_email)) AS a, 'support_threads.assignee_email' AS col FROM support_threads
UNION ALL
  SELECT lower(trim(user_email)) AS a, 'push_devices.user_email' AS col FROM push_devices
UNION ALL
  SELECT lower(trim(created_by)) AS a, 'places.created_by' AS col FROM places
)
SELECT a, string_agg(DISTINCT col, ', ') AS columns, count(*) AS rows
FROM refs WHERE a LIKE '%@%' AND a NOT IN (SELECT lower(trim(email)) FROM users WHERE email IS NOT NULL)
GROUP BY a ORDER BY rows DESC;

-- B1. (after deploy) How the backfill settled every OWNED table.
SELECT 'saved_itineraries' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM saved_itineraries GROUP BY 2
UNION ALL
SELECT 'saved_places' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM saved_places GROUP BY 2
UNION ALL
SELECT 'place_visits' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM place_visits GROUP BY 2
UNION ALL
SELECT 'visit_photos' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM visit_photos GROUP BY 2
UNION ALL
SELECT 'place_ratings' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM place_ratings GROUP BY 2
UNION ALL
SELECT 'user_coins' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM user_coins GROUP BY 2
UNION ALL
SELECT 'generated_itineraries' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM generated_itineraries GROUP BY 2
UNION ALL
SELECT 'behaviour_events' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM behaviour_events GROUP BY 2
UNION ALL
SELECT 'user_preference_profiles' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM user_preference_profiles GROUP BY 2
UNION ALL
SELECT 'login_events' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM login_events GROUP BY 2
UNION ALL
SELECT 'app_feedback' AS tbl, coalesce(owner_state, 'PENDING') AS state, count(*) FROM app_feedback GROUP BY 2
ORDER BY 1, 2;
```

### A4. Case-variant accounts

The backfill quarantines their rows as `several_accounts`.

```sql
SELECT lower(trim(email)) AS address, count(*) AS accounts, string_agg(id::text, ', ') AS ids
FROM users GROUP BY 1 HAVING count(*) > 1;
```

### A5. Rows that would give one account a second wallet, profile, save, visit or rating

The backfill keeps the first by id and quarantines the rest as `duplicate_owner`.

```sql
SELECT 'user_coins' AS tbl, lower(trim(user_email)) AS address, NULL::int AS place_id, count(*)
FROM user_coins GROUP BY 2 HAVING count(*) > 1
UNION ALL
SELECT 'user_preference_profiles', lower(trim(user_email)), NULL, count(*)
FROM user_preference_profiles GROUP BY 2 HAVING count(*) > 1
UNION ALL
SELECT 'saved_places', lower(trim(user_email)), place_id, count(*)
FROM saved_places GROUP BY 2, 3 HAVING count(*) > 1
UNION ALL
SELECT 'place_visits', lower(trim(user_email)), place_id, count(*)
FROM place_visits GROUP BY 2, 3 HAVING count(*) > 1
UNION ALL
SELECT 'place_ratings', lower(trim(user_email)), place_id, count(*)
FROM place_ratings GROUP BY 2, 3 HAVING count(*) > 1;
```

### A6. Deletion work, and whether it can be bound to its account

The backfill binds a record only when its address is still held by exactly one account, and that
account is `Deleted`. Everything else is **held**:
- the purge does not run for it;
- it is audited `account_purge_held` daily;
- it keeps renames off: `account_cutover_status.deletions_bound`.

```sql
SELECT d.id, d.email, d.deleted_at, d.restored, d.purged_at,
       count(u.id) AS holders, string_agg(u.status, ', ') AS holder_status,
       CASE WHEN count(u.id) = 1 AND bool_and(u.status = 'Deleted') THEN 'will bind'
            ELSE 'will be held' END AS outcome
FROM deleted_accounts d
LEFT JOIN users u ON lower(trim(u.email)) = lower(trim(d.email))
WHERE NOT coalesce(d.restored, false) AND d.purged_at IS NULL
GROUP BY d.id ORDER BY d.deleted_at;
```

### A7. The coin invariant, which must hold before renames open

```sql
SELECT v.total_minted, v.coins AS vault,
       (SELECT coalesce(sum(coins), 0) FROM user_coins) AS in_wallets,
       v.total_minted = v.coins + (SELECT coalesce(sum(coins), 0) FROM user_coins) AS balanced
FROM global_vault v;
```

Wallet seals can't be checked in SQL, because the HMAC secret is on the VM. After step 3, the
startup log line `[ownership] wallets: N resealed, M tampered` gives the count, and M must be 0.
A tampered wallet is left exactly as it was. It keeps renames off until it is resolved: delete or
repair it through the admin tooling after a review, then restart.

## B. After deploying (step 1): did it settle, and what is held

### B1. How the backfill settled every OWNED table

`PENDING` must be 0 in every table before renames can open. The daily maintenance re-runs the
backfill, and so does every restart.

See the last generated block in A (`-- B1`); it needs the new columns, so run it only now.

### B2. The review list: every quarantined row, with its original address and reason

```sql
SELECT reason, table_name, count(*) FROM ownership_reviews
WHERE resolved_at IS NULL GROUP BY 1, 2 ORDER BY 1, 2;

SELECT r.id AS review_id, r.table_name, r.row_id, r.address, r.reason, r.found_at,
       (SELECT string_agg(id::text || ':' || status, ', ') FROM users
         WHERE lower(trim(email)) = r.address) AS holders_now
FROM ownership_reviews r
WHERE r.resolved_at IS NULL
ORDER BY r.address, r.table_name, r.row_id;
```

A quarantined row no longer carries its address: its `user_email` is
`quarantined:<table>:<id>`. The address is kept only in `ownership_reviews.address`. That keeps the
legacy unique indexes on `user_email` out of the current holder's way.

### B3. Deletion records the purge will not run for

```sql
SELECT id, email, deleted_at, user_id FROM deleted_accounts
WHERE NOT coalesce(restored, false) AND purged_at IS NULL AND user_id IS NULL;

SELECT created_at, target, detail FROM audit_logs
WHERE action = 'account_purge_held' ORDER BY created_at DESC LIMIT 50;
```

### B4. The cutover gate, check by check (`account_cutover_status`)

```sql
-- backfill_complete: run B1, every PENDING = 0
-- unique_indexes: all five present
SELECT indexname FROM pg_indexes WHERE indexname IN (
  'ux_user_coins_owner', 'ux_user_preference_profiles_owner', 'ux_saved_places_owner',
  'ux_place_visits_owner', 'ux_place_ratings_owner');
-- wallets_v2 (after step 3): 0 owned wallets below v2
SELECT count(*) FROM user_coins
WHERE owner_state = 'owned' AND coalesce(seal_version, 1) <> 2;
-- vault_balanced: A7
-- deletions_bound: B3's first query returns no rows
```

### B5. Signups and renames that were refused

```sql
SELECT created_at, target, detail FROM audit_logs
WHERE action = 'address_acquisition_held' ORDER BY created_at DESC LIMIT 50;
```

## C. Owner-only write templates: resolve one quarantined row after reviewing it

Each is one transaction for one row. Replace `:review_id` and `:uid` (the account it belongs to)
**only after deciding by hand** whose row it is.

```sql
-- C1. Assign a quarantined row (not a wallet) to account :uid.
BEGIN;
UPDATE <table_name> t
   SET user_id = :uid, owner_state = 'owned',
       user_email = (SELECT email FROM users WHERE id = :uid)
  FROM ownership_reviews r
 WHERE r.id = :review_id AND r.resolved_at IS NULL
   AND r.table_name = '<table_name>' AND t.id = r.row_id
   AND t.owner_state = 'quarantined';
-- Expect UPDATE 1. Anything else: ROLLBACK.
UPDATE ownership_reviews
   SET resolved_at = now()::text, resolved_by = '<you>', resolution = 'assigned to ' || :uid
 WHERE id = :review_id AND resolved_at IS NULL;
COMMIT;
```

A save, visit or rating that duplicates one the account already owns hits the one-owner index.
That is correct: delete the quarantined duplicate instead (C3).

```sql
-- C2. Assign a quarantined WALLET to account :uid. Only when :uid has no wallet yet
--     (SELECT ... FROM user_coins WHERE user_id = :uid must return nothing). Its seal
--     is still the legacy one over its ORIGINAL address, so the address goes back too;
--     the next restart (with GOYO_WALLET_SEAL=v2) verifies it and reseals it over :uid.
BEGIN;
UPDATE user_coins c
   SET user_id = :uid, owner_state = 'owned', user_email = r.address
  FROM ownership_reviews r
 WHERE r.id = :review_id AND r.resolved_at IS NULL AND r.table_name = 'user_coins'
   AND c.id = r.row_id AND c.owner_state = 'quarantined';
UPDATE ownership_reviews
   SET resolved_at = now()::text, resolved_by = '<you>', resolution = 'wallet assigned to ' || :uid
 WHERE id = :review_id AND resolved_at IS NULL;
COMMIT;
-- If :uid already has a wallet, merging the two is a coin decision: decide the
-- amounts first, and keep total_minted == vault + sum(wallets) (A7).

-- C3. Erase a quarantined row nobody should keep (a duplicate, or a past holder's leftovers).
BEGIN;
DELETE FROM <table_name> t USING ownership_reviews r
 WHERE r.id = :review_id AND r.resolved_at IS NULL AND r.table_name = '<table_name>'
   AND t.id = r.row_id AND t.owner_state = 'quarantined';
UPDATE ownership_reviews
   SET resolved_at = now()::text, resolved_by = '<you>', resolution = 'erased'
 WHERE id = :review_id AND resolved_at IS NULL;
COMMIT;
-- Never C3 a wallet: its coins would leave the ledger. Return them to the vault first.
```

Leftovers in a MOVED table under an address nobody holds (A3) are not quarantined: they have no
owner column. Re-key them to the right account's current address, or erase them, by hand. An open
review, or any such row, keeps that address refused to new signups (`_address_blockers`).
