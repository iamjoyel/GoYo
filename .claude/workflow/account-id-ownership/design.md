# Account-ID ownership: design (v2)

Branch `fix/account-id-ownership`, stacked on `fix/admin-email-change` (iamjoyel/GoYo#92,
includes its rename guard 4943b62).

Owner decisions (2026-11-21):
1. Own data is owned by account ID; the rest is re-keyed on rename.
2. The interim rename guard lives inside #92.
3. Ambiguous rows are left unowned for the owner to assign.

v2 folds in the owner's six required changes to v1:
- ambiguous ownership stays unassigned;
- address reuse is guarded at every acquisition;
- credentials are bound to the account;
- writes serialise with rename;
- the database enforces cardinality;
- the wallet cutover and rollback are explicit.

## Problem

Accounts are identified by email almost everywhere. An admin login-email change moves only
`users.email` and the login codes. Everything else stays under the old address: saved trips,
the wallet, visits, photos, ratings, the Connect profile and chats, and more. Two things follow:
- The renamed admin loses it.
- Whoever next acquires the old address inherits it.

The same reuse problem reaches further:
- **Credentials:** session tokens name the caller by email, and a new account starts at
  `token_version` 0, the same version an old token carries.
- **Signup tickets:** signup completion signs a ticket's email into whatever account holds it now.
- **Deletion:** deletion work is driven by `deleted_accounts.email`.

The Connect master key is wrapped with a key derived from the email, so a rename also locks
the admin out of their own encrypted chats.

## Audit: every email-keyed column (read-only, at 25c6d93)

Classes:
- **OWNED**: gains `user_id` + `owner_state`. The ID becomes the owner; the email is an
  address copy.
- **MOVED**: stays keyed by address. A rename moves it under an exclusive address lock. Mostly
  two-party references; they move to `user_id` in a follow-up.
- **HISTORY**: the address as it was. Kept verbatim on purpose.

| Table | Column(s) | `user_id` today | Email used for | Sites | Class |
|---|---|---|---|---|---|
| saved_itineraries | user_email | no | ownership (saved trips) | 6 + 2 `require_self` | OWNED |
| saved_places | user_email | no | ownership (**no timestamp**) | 6 | OWNED |
| place_visits | user_email | no | ownership (check-ins, points; one per place) | 7 | OWNED |
| visit_photos | user_email | no | ownership | 3 | OWNED |
| place_ratings | user_email | no | ownership (one per place) | 5 | OWNED |
| user_coins | user_email (unique, **inside the HMAC seal**) | no | ownership + seal | 6 + seal fns | OWNED, resealed |
| generated_itineraries | user_email (null = guest plan) | no | ownership (build log) | 2 | OWNED |
| behaviour_events | user_email | no | ownership (learning) | 1 | OWNED |
| user_preference_profiles | user_email (unique) | no | ownership | 4 | OWNED |
| login_events | user_email | no | ownership (device history) | 6 | OWNED |
| app_feedback | user_email (null = anonymous) | no | ownership (submitter) | 1 + purge | OWNED |
| app_feedback | assignee_email | no | an admin's identity | few | MOVED |
| connect_profiles | user_email (unique) | **yes** | identity | 22 | MOVED |
| connect_swipes | swiper_email, target_email | no | two-party identity | 25 | MOVED |
| connect_matches | user_a, user_b (sorted pair) | no | two-party, looked up by sorted pair | 16 | MOVED, re-sorted |
| connect_messages | sender_email | no | identity | 39 | MOVED |
| connect_master_keys | user_email (unique); **wrap key derived from email** | no | identity + key wrap | 10 | MOVED, re-wrapped |
| connect_chat_keys | user_email | no | identity (wrap = master+match only) | 14 | MOVED |
| connect_message_likes | user_email | no | identity | 15 | MOVED |
| connect_reports | reporter_email, reported_email | no | two-party | 24 | MOVED |
| mesh_reports | reporter_email | no | identity | 19 | MOVED |
| connect_blocks | blocker_email, blocked_email | no | two-party | 26 | MOVED |
| connect_image_hashes | user_email | no | identity | 7 | MOVED |
| connect_notifications | user_email (payload JSON not rewritten, 30-day TTL) | no | identity | 24 | MOVED |
| connect_intros | sender_email, target_email | no | two-party | 16 | MOVED |
| connect_mutes | user_email | no | identity | 17 | MOVED |
| nearby_device_keys | user_email | **yes** | identity | 46 | MOVED |
| nearby_key_challenges | user_email | no | identity (short-lived) | 12 | MOVED |
| nearby_preferences | user_email (unique) | no | identity | 18 | MOVED |
| nearby_blocks | blocker_email, blocked_email | no | two-party | 27 | MOVED |
| nearby_link_consents | uploaded_by | no | identity | 3 | MOVED |
| safety_reports | reporter_email, reported_email, assigned_to | no | two-party + admin | 63 | MOVED |
| risk_signals | subject_email | no | identity | 11 | MOVED |
| moderation_actions | subject_email | no | identity (**a ban follows the account**) | 64 | MOVED |
| moderation_appeals | user_email | no | identity | 17 | MOVED |
| referrals | referrer_email, referred_email (unique) | no | two-party, anti-abuse | 5 | MOVED |
| support_messages | user_email | no | identity (inbox keyed on address) | 17 | MOVED |
| support_threads | user_email (**PK**), assignee_email | no | identity + admin | 10 | MOVED |
| push_devices | user_email | no | identity (push target) | 6 | MOVED |
| places | created_by | no | contributor identity | 25 | MOVED |
| deleted_accounts | email | no | address ledger (anti-farming) **and live purge work** | 9 | HISTORY + gains `user_id` (see 2) |
| audit_logs | actor, target | no | audit history (365-day retention) | n/a | HISTORY |
| feedback_events | actor | no | audit history | n/a | HISTORY |
| moderation_actions | actor, revoked_by | no | audit history | n/a | HISTORY |
| moderation_appeals | decided_by | no | audit history | n/a | HISTORY |
| login_codes | email | no | address-scoped codes (#92 burns both) | 26 | HISTORY |
| deletion_requests | email | no | where the request came from | 12 | HISTORY |
| admin_email_changes (#92) | new_email | keyed by `user_id` | pending change | n/a | HISTORY |

Non-column state keyed by email:
- **Session tokens and signup tickets:** handled by change 3.
- **`_TOKEN_VERSIONS`:** cache entries now carry the account; the reuse fence, change 2,
  outlasts them.
- **The Connect socket registry:** it re-decodes its token on every wake, so change 3 reaches it.
- **Rate-limit buckets:** lapse on their own.
- **The device wallet digest:** opaque; rewritten every sync.

A registry, `ACCOUNT_EMAIL_COLUMNS`, classifies every column above. A test walks
`Base.metadata` and fails on any person-reference column the registry doesn't name, so a new
table, or one arriving with #93 or #94, can't re-open the bug.

## Approach

### Ownership state (owner change 1)

**Columns.** Each OWNED table gains:
- `user_id INTEGER REFERENCES users(id)`;
- `owner_state VARCHAR`, which is one of:
  - **NULL:** written before this build. Only these rows are backfill input.
  - **`owned`:** `user_id` is the owner.
  - **`unowned`:** explicitly nobody's: anonymous feedback, guest plans. Never assigned.
  - **`quarantined`:** held for manual review. **The job never retries it.** The row and its
    reason are recorded in the new table `ownership_reviews`: table, row id, address, reason,
    found_at, resolved_at, resolved_by.

Only a reviewed UPDATE (template in `prod-check.md`) moves a row from `quarantined` to `owned`.

**A quarantined row gives up its address** (added after the stage-A review). Its `user_email`
becomes `quarantined:<table>:<id>`, and the address is kept only in its `ownership_reviews` row.
Left in place, the address would hold the legacy unique indexes on `user_email` against the
account that holds it now: one wallet and one profile per address, and one save, visit and rating
per address and place. `_address_blockers` still refuses the address to anyone new while the
review is open.

**Positive evidence.** A NULL row becomes `owned` only on positive evidence. Otherwise it is
quarantined with a reason:
1. **One holder.** Exactly one account holds `lower(trim(address))`. No account gives
   `no_account`; several give `several_accounts`.
2. **When the holder acquired the address.**
   - The *acquired day* is the later of the holder's `joined` day and the day of the rename
     audit row that gave it this address.
   - A dated row whose day is **after** the acquired day is owned. One **before** it is
     `predates_account`.
   - A same-day row (`joined` has only day precision), or an undated one (every saved place),
     needs check 3.
   - A timestamp that can't be parsed gives `undated_unproven`.
3. **Single-holder proof.** The address has demonstrably never had another holder:
   - no `deleted_accounts` row for it, other than restored-and-unpurged;
   - no rename audit names it as a former address;
   - no rename with an unrecorded former address is dated on or before the holder's acquired
     day.

   The old route audited only the *new* address. It shipped on 2026-07-27 and always wrote
   that row, and audit rows are kept 365 days, so the record is complete. `prod-check.md`
   verifies coverage before deploy. A row that fails this check is `unproven_same_day` or
   `unproven_undated`.
4. **Cardinality.** The row would not give its owner a second wallet, profile, save, visit
   or rating. Otherwise it is `duplicate_owner`; see change 5.

**Writes.** Every write sets `user_id` and `owner_state` at insert:
- **Authenticated writes** take the account from the session (change 3). One that can't
  resolve an account ID is refused with 401, never stored unowned.
- **Anonymous feedback and guest plans** are written `unowned`.

**Reads.** All reads go by `user_id`. `require_account(request, email)` returns the caller's
account ID or raises. `require_owner(request, row_user_id)` refuses when either side is
None. So a missing account can never match the unowned set; in SQLAlchemy, `== None`
would compile to `IS NULL`. A structural test fails on any `<OwnedModel>.user_email` filter
left in `main.py`.

### Address acquisition and deletion work (owner change 2)

**One check.** `_address_blockers(db, address, acquirer_id)` returns the reasons an address
can't be taken. It runs under the exclusive address lock (change 4) at every acquisition:
- the new account in `_create_oauth_user`, which signup, Google and Apple all reach;
- admin create-user;
- #92's rename confirm (the new address).

Reasons:
- an account holds it;
- it was released less than `ADDRESS_REUSE_FENCE_S` (120 s, more than the 30 s token cache)
  ago;
- a MOVED column has rows under it;
- an OWNED row carries it and isn't the acquirer's: pending, quarantined, or owned by
  someone else;
- a `deleted_accounts` record for it is unsettled: not restored and not purged.

A blocked acquisition answers 409 "This email can't be used for an account yet. Contact
support." (`ADDRESS_UNAVAILABLE`), the same words whatever the reason, on every path: signup,
admin create-user, and every refusal of the login-email change (start, confirm, its write race).
It writes an audit row `address_acquisition_held` with the reasons (start writes
`admin_email_change_refused` instead, and counts it toward the hour lock). Until
.claude/workflow/acquire-409 the rename and admin create-user answered 400.

**Deletion work bound to the account.**
- `deleted_accounts` gains `user_id`. It is set at soft-delete time.
- The backfill binds a legacy record only when the address's holder is a `Deleted` account.
  Every other legacy record is reported, never bound.
- `run_deletion_maintenance` runs a purge only for a bound record whose address is held by
  that same account, or by no one. Anything else is skipped and audited
  `account_purge_held` for review.
- `purge_personal_data(db, email, user_id)` deletes OWNED rows by `user_id`, and MOVED rows by
  the address only while that account holds it.

A historical address can never authorise deleting its next holder.

### Credentials bound to the account (owner change 3)

**Columns and claims.**
- `users.email_since INTEGER` (epoch seconds) records when the account acquired its address:
  set at creation and at rename, NULL for every row before this build.
- Every session token gains `uid` (`users.id`) and `es` (`email_since`, absent when NULL).
  `create_session_token` takes them as **required** keywords, so a minting path can't forget.
- Signup tickets gain `iat`.

**Validation** in `decode_session_token`. The cache entry becomes (tv, id, email_since).
- **A `uid` token** is valid only if `uid == id` and `es == email_since`. The `es` check is an
  account-generation check, so it holds even where IDs can be reused (SQLite dev).
- **A legacy token** (no `uid`) is valid only while the holder's `email_since` is NULL. Every
  account created or renamed under this build has it set, and every token minted under this
  build has `uid`. So a legacy token presented against such an address can only be a
  previous holder's.

The reuse fence outlasts the 30 s cache, so no worker can hold a stale entry across a
change of holder. The caller's account ID comes from the validated token, never from a fresh
address lookup.

**Refresh** checks the same rules and re-issues with `uid`/`es`. The app's normal refresh
moves every live legacy token onto `uid` without signing anyone out.

**Signup completion, existing account.** It signs a ticket into an existing account only if
the ticket's `iat` is at or after that account's `email_since`, or the holder's
`email_since` is NULL. A ticket without `iat` is refused against a holder with
`email_since` set.

**Other paths.**
- **The Connect socket** re-decodes its first-frame token on every wake, so it is cut off
  exactly when HTTP is.
- **Admin sessions** go through the same decode.

### Writers serialise with rename (owner change 4)

**Address lock.** `pg_advisory_xact_lock(0x476F4164, hashtext(address))`, in the two-int
key space like the chat-key lock:
- **Writers** take it **shared**, so they never block each other.
- **Rename and acquisition** take it **exclusive**, old and new addresses in sorted order.
- **SQLite:** no-op.

**Centralised.** A `before_flush` listener covers every writer, background jobs included,
with no call site to forget. For each new or changed live-reference value (OWNED address
copies + MOVED columns), it takes the shared lock and checks `address_events`.

`address_events` is a new table: address, kind (`released` | `acquired`), user_id, at. The
flush is refused with retryable 409 "Please try again" when:
- the address had an event at or after this session's start, recorded in `session.info` by an
  `after_begin` listener (first begin only); the writer may hold a stale address;
- or the address is released and no account holds it now.

**Rename.** Under both exclusive locks:
- **Leftovers:** check `_address_blockers` for the new address.
- **Events:** record `released`/`acquired`.
- **Master key:** re-wrap it. If the unwrap fails, abort the whole rename.
- **MOVED columns:** move them to the new address.
- **`connect_matches`:** re-sort the pairs.
- **OWNED copies:** refresh the address copy on the renamer's own rows (owner unchanged),
  so the email-unique indexes stay free.
- **Account:** set `email_since`, then let #92 bump `token_version`.

**What happens to a racing writer.**
- **Flushed before the rename:** holds the shared lock, so the rename waits, then moves its
  committed rows.
- **Flushes after:**
  - **Its session began before the rename:** refused by the event-time rule.
  - **It began after:** if it still names the old address (from a cache or a capture),
    refused by the released rule.

So the write either follows the account through the sweep or is refused. The old address
keeps no live reference.

Proven with two real Postgres connections in the `test_coin_races` style.

### Cardinality in the database (owner change 5)

**Partial unique indexes** (`WHERE user_id IS NOT NULL`; both backends support them):
- `ux_user_coins_owner (user_id)`
- `ux_user_preference_profiles_owner (user_id)`
- `ux_saved_places_owner (user_id, place_id)`
- `ux_place_visits_owner (user_id, place_id)`
- `ux_place_ratings_owner (user_id, place_id)`

They are created in the schema block **before** the backfill. On the first deploy every
`user_id` is NULL, so they can't fail. The backfill then quarantines any row that would
violate one (`duplicate_owner`), for example two differently spelled legacy wallets resolving
to one account. A concurrent insert is stopped by the index itself. An index that can't be
created is reported, and the cutover gate keeps renames off.

**Foreign keys.** `REFERENCES users(id)` with the default NO ACTION. Erasing an account
deletes its OWNED rows by `user_id` before the users row. A table that purge forgets then
fails the purge loudly: rolled back, audited critical, retried. It never leaves an orphan for
a later backfill to misassign. Quarantined rows have NULL `user_id`, so the indexes and keys
leave them alone.

### Wallet cutover and rollback (owner change 6)

**Seal versions.** `seal_version` NULL or 1 is the legacy HMAC over `email|coins|paid|salt`.
Version 2 seals `uid:<id>|coins|paid|salt`; every real address contains `@`, so the
messages can't collide. This build **verifies both** and **writes v2 only when
`GOYO_WALLET_SEAL=v2`**.

**Reseal.** With v2 on, startup runs `reseal_wallets()` under `_lock_vault`, in one commit,
wallet rows refreshed under the lock. For each owned wallet that isn't v2:
- if the legacy seal verifies, reseal as v2;
- if it fails, report it as `tampered` and **leave it untouched**.

**Reconciliation.** `total_minted == vault + sum(wallets)` is checked and reported, never
fixed.

**Deploy sequence and rollback:**

| Step | What | Rollback target | Rollback is |
|---|---|---|---|
| 0 | Record the live image digest D0 | n/a | n/a |
| 1 | Deploy this build N, `GOYO_WALLET_SEAL` unset: backfill, reads by id, all wallets still v1 | D0 | data-compatible: every wallet still v1, every row N wrote carries its email copy. D0 **re-exposes quarantined rows** to email reads (today's behaviour) and drops the reuse guards |
| 2 | Owner runs `prod-check.md`: ownership report, quarantine list, vault reconcile, audit coverage | D0 | as step 1 |
| 3 | Set `GOYO_WALLET_SEAL=v2`, `docker compose up -d`: every worker restarts on N, reseal runs | **N only** | D0 would show every v2 wallet as tampered. **N is the last rollback-compatible build from here on** |
| 4 | Cutover gate passes, renames open | N only | rolling back past N reopens address reuse. Don't |

**Cutover gate.** `account_cutover_status(db)` gates #92's confirm, which answers 409
otherwise. All of these must hold:
- every OWNED table has zero NULL `owner_state` rows;
- all five unique indexes exist;
- `GOYO_WALLET_SEAL=v2`, and no owned wallet is below v2;
- the vault invariant holds;
- no unbound unsettled `deleted_accounts` record remains.

#92's code flag stays the kill switch. This PR sets it True and adds the gate.

## Scope

**In scope:**
- the registry and its test;
- OWNED stages: columns, states, backfill and report, dual-write, switched reads, wallets;
- the acquisition check, deletion binding and session binding;
- the address lock and `address_events`;
- unique indexes and foreign keys;
- the wallet cutover and the cutover gate;
- #92's confirm calling the rename sweep;
- `prod-check.md`;
- CI.

**Out of scope:**
- **MOVED tables to `user_id`.** Follow-up. Renames are safe without it.
- **Admin UI for the quarantine.** The owner uses SQL.
- **Notification payload rewrite.** Payloads expire within 30 days.
- **A user-side email change.** None exists.

## Touched surfaces

**`backend/main.py`:**
- the OWNED models, `DeletedAccount`, `User` (`email_since`);
- `_ADDITIVE_COLUMNS`/`_ADDITIVE_INDEXES` and the new unique-index list;
- the seal helpers and `_get_coin_row`;
- the OWNED-table routes;
- `require_self` (+ the new `require_account`, `require_owner`);
- the token functions:
  - `create_session_token`, `_current_token_version` and `decode_session_token`;
  - `refresh_session`, `create_signup_ticket` and `signup_complete`;
  - the other `create_session_token` callers;
- account creation: `_create_oauth_user` and admin create-user;
- `_soft_delete_account`, `purge_personal_data` and `run_deletion_maintenance`;
- `confirm_admin_email_change` (#92);
- startup.

**New:**
- `backend/account_ownership.py`: the pure logic, with models passed in;
- `backend/test_account_ownership.py`;
- `backend/test_account_ownership_races.py` (Postgres);
- `.github/workflows/ci-backend.yml`.

## Data & API changes

**New columns:**
- `user_id` + `owner_state` on the 11 OWNED tables;
- `user_coins.seal_version`;
- `deleted_accounts.user_id`;
- `users.email_since`.

**New tables:** `ownership_reviews`, `address_events`.

**New indexes:** the 5 partial unique indexes and 11 `user_id` indexes.

**Data rewritten:**
- the backfill fills NULL states;
- the reseal turns verified wallets from v1 into v2 (step 3 only);
- the rename moves rows.

**Tokens and tickets:** they gain claims. Old ones keep working until their account's address
changes hands.

**New refusals:**
- 409 on blocked acquisitions;
- 409 on a racing write;
- 409 on rename before the cutover gate passes;
- 401 on an authenticated write with no resolvable account.

## Risks & unknowns

- **Volume of quarantine.**
  - If production has any old-route renames, every account that acquired its address on or
    after the earliest one can't prove single-holder status. Its saved places and same-day
    rows are quarantined.
  - `prod-check.md` measures this **before** deploy. It also gives a bulk reviewed UPDATE for
    the owner.
- **Signups refused** on addresses with leftovers. Measured by prod-check; refused politely,
  never silently merged.
- **Per-write cost.** One advisory lock + one indexed `address_events` probe per distinct
  address per flush, on Connect writes too.
- **Conflicts.**
  - **#91** rewrites the same token functions (`TokenVersionLookup`, fail-closed). Expect
    manual merging in `_current_token_version` and `decode_session_token`.
  - **#94** rewrites the deletion lifecycle.
  - **#93** touches `purge_personal_data`.
  - **The animated-upload branch.**

  The PR names every function touched. Recommended order: #92, #91, #93, #94, then this,
  rebased.
- **SQLite IDs can be reused.** The `es` claim covers it; production is Postgres.
- **Foreign keys** make a purge that misses a table fail. By design, but it surfaces as
  `account_purge_failed` audit rows.
