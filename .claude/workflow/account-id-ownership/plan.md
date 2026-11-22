# Account-ID ownership: plan

Baseline, at 25c6d93 before #92's guard landed:
- full CI list, local SQLite, R2 and Resend blanked: **2115 passed, 10 skipped, 0 failed** (678 s);
- #92's session reports 2116 passed at 4943b62.

**Postgres race tests** only run in CI (postgres:16 service), unless a local `pgserver` is unpacked.

**Repo rules:**
- `main.py` is CRLF; edit with Edit/Python, never PowerShell Set-Content.
- No `dart format` or other reformatting.
- Commit with `git commit -F`.
- Never run `python main.py`.
- Every new top-level test goes on the pytest line of `.github/workflows/ci-backend.yml`.

Test env for every Verify step (run from `backend/`):
```
GOYO_DATABASE_URL=sqlite:///./_x.db GOYO_SEED_SAMPLE=0 GOYO_NEARBY_DEV_CA=1 \
GOYO_R2_ACCOUNT_ID= GOYO_R2_ACCESS_KEY_ID= GOYO_R2_SECRET_ACCESS_KEY= GOYO_R2_BUCKET= \
GOYO_R2_PUBLIC_URL= GOYO_RESEND_API_KEY= "O:/GoYo App/backend/venv/Scripts/python.exe" -m pytest <files> -q
```
Tests idle the maintenance thread: monkeypatch `run_scheduled_maintenance` (the #93 trap).

**Who builds it.** The workflow's phase 4 calls for a fresh subagent per task. This change is
one interlocking design: registry, states, locks, tokens. So:
- Tasks marked **(here)** are built in this session.
- Tasks marked **(sub)** are mechanical call-site switches, given to a fresh subagent with the
  task text and the registry, then reviewed in stage A (a separate reviewer subagent) and
  stage B (here).

**As built.**
- **Who built it:** every task, the call-site switches (5.3–5.6) included, was built in this session. They turned out to need the same judgement as the core: what an unknown account means at each call site.
- **Review:** a fresh stage-A subagent reviewed the read switch against its task. Its findings, and `/code-review high`'s, are in `review.md`.
- **Extra commits:** two, `0003ace` and `aeea986`, carry the fixes from those reviews.

## Commit 1: registry + classification test (tests first)

### Task 1.1: classification test (here)
- **Files:** `backend/test_account_ownership.py` (new)
- **Change:** `test_every_person_reference_column_is_classified`:
  - walks `main.Base.metadata`;
  - a String column whose name matches `email|_by$|^actor$|^user_[ab]$|^target$|assigned_to|uploaded_by` must be in `main.ACCOUNT_EMAIL_COLUMNS` with class OWNED, MOVED or HISTORY;
  - also fails on registry entries that name a missing column.
- **Verify:** the test is red (no registry yet).

### Task 1.2: registry (here)
- **Files:** `backend/account_ownership.py` (new); `backend/main.py`, just after the last model, before the second `create_all`.
- **Change:** `ACCOUNT_EMAIL_COLUMNS` = list of `(Model, column, kind)`, exactly the design's audit table. `OWNED_MODELS` is derived from it.
- **Verify:** 1.1 green.
- **Done when:** the registry matches the audit table.

## Commit 2: columns, states, indexes, keys (stage a)

### Task 2.1: schema test
- **Files:** `test_account_ownership.py`
- **Change:**
  - an old-shaped database (the `test_schema_migrations` approach), run through `_run_additive_migrations`, gains every new column, both index lists and both new tables;
  - a second run is a no-op;
  - inserting two owned wallets for one `user_id` raises `IntegrityError`, while two quarantined (NULL) ones don't.
- **Verify:** red.

### Task 2.2: columns and tables
- **Files:** `main.py` models + `_ADDITIVE_COLUMNS`:
  - `user_id INTEGER REFERENCES users(id)` and `owner_state VARCHAR` × 11 OWNED tables;
  - `user_coins.seal_version`, `deleted_accounts.user_id`, `users.email_since`;
  - `_ADDITIVE_INDEXES` += 11 `ix_<t>_user_id`;
  - new `_ADDITIVE_UNIQUE_INDEXES` (5 partial unique), applied in `_run_additive_migrations` after the plain indexes;
  - models `OwnershipReview` and `AddressEvent` in the first schema section, so they're created under the schema lock.
- **Verify:** 2.1 green; `test_schema_migrations.py`, `test_schema_lock.py` green.

## Commit 3: backfill + report (stage b)

### Task 3.1: backfill tests
- **Files:** `test_account_ownership.py`
- **Cases, on mixed data:**
  - dated rows after joined become owned;
  - a row for an address with no account is quarantined `no_account` and **stays quarantined** after a user registers that address and the backfill re-runs;
  - `several_accounts` (case variants);
  - `predates_account`;
  - a same-day row is owned when proven single-holder, and quarantined when a `deleted_accounts` row exists, or when an old-format rename audit precedes the holder's joined day;
  - an undated saved place follows the same rules;
  - an anonymous feedback or guest plan is `unowned`;
  - two legacy wallets resolving to one account: one owned, one `duplicate_owner`;
  - a deleted-account record is bound only when its holder is `Deleted`;
  - the report holds counts by table and reason, and no address goes to the log;
  - every quarantine writes one `ownership_reviews` row, and re-runs add none.
- **Verify:** red.

### Task 3.2: `backfill_account_ownership` (here)
- **Files:** `account_ownership.py` (the pure rules: acquired day, single-holder proof, cardinality keys); `main.py` wrapper.
- **Startup:** runs under the third schema lock, after `backfill_coin_economy()`.
- **Daily:** also from `run_scheduled_maintenance`.
- **Verify:** 3.1 green.

## Commit 4: account-bound sessions (owner change 3)

### Task 4.1: session tests
- `uid`/`es` minted.
- After an address changes holder, the old holder's token is refused for:
  - HTTP;
  - refresh;
  - an open socket on its next wake.
- A legacy token is accepted only while `email_since` is NULL.
- A signup ticket minted before the holder's `email_since` is refused at completion.
- A new account at tv 0 doesn't accept a previous holder's tv-0 token.
- Existing session tests stay green.

### Task 4.2: claims and validation (here)
- `create_session_token(email, tv, *, uid, es, ...)` with required keywords.
- Cache tuple (tv, id, email_since).
- `decode_session_account()` returns (email, uid); `decode_session_token` wraps it.
- `bearer_account(request)`.
- `refresh_session` checks and carries `uid`/`es`.
- Signup ticket `iat` plus the completion rule.
- `email_since` set in `_create_oauth_user`, admin create-user and rename.

### Task 4.3: every other `create_session_token` caller passes `uid`/`es` (sub)
- About 9 sites: `_oauth_result`, `login_user`, admin OTP verify, `signup_complete`, `refresh_session`, the password change, logout re-issue, and others found by grep.
- **Verify:** `test_session_refresh`, `test_session_limits`, `test_admin_otp_login`, `test_auth_hardening`, `test_social_signin_claims`, `test_connect_websocket` green.

## Commit 5: dual-write + switched reads (stages c, d)

### Task 5.1: decisive and read tests
- **Decisive:** rename an admin through #92's flow (gate forced open in the test).
  - The admin keeps their trips, saved places, visits, photos, ratings, wallet, preferences, login history and Connect profile and chats (master key re-wrapped).
  - A brand-new user registering the old address starts empty everywhere, including Connect.
- **Reads:**
  - a caller or row with a null id is refused;
  - an authenticated write without a resolvable account gets 401;
  - the structural test finds no `<OwnedModel>.user_email` filter left in `main.py`.

### Task 5.2: helpers (here)
- `require_account(request, email) -> int`, `require_owner(request, row_user_id)`.
- `_owner_fields(uid)` → `{"user_id": uid, "owner_state": "owned"}`.

### Task 5.3: switch reads and writes, saved trips (sub)
- `list_saved_itineraries`, `save_itinerary_history`, `update_completed_days`, `delete_saved_itinerary`, `clear_itinerary_history`, and the itinerary reads in Connect trip sharing (~12325).

### Task 5.4: switch saved places, visits, photos, ratings (sub)
- Saved-place routes (~9058-9090).
- `claim_place_visit` and the visit reads (~8831-8980).
- Photo routes.
- `_set_rating`/`ratings_for` (~7696-7720).
- The progress route (~7952).

### Task 5.5: switch behaviour, preferences, generated itineraries, login events, feedback (sub)
- `record_behaviour`.
- The preference profile get and update (~5316-5346).
- The generated-itinerary log.
- Login-event write and read (~6803-6821).
- Feedback submit (~6044).

### Task 5.6: purge and admin views (sub)
- `purge_personal_data` OWNED deletes by `user_id`.
- Admin views that list a user's data by address (admin coins, user detail).

## Commit 6: address lock, events, acquisition, deletion binding (owner changes 2 and 4)

### Task 6.1: tests
- **Acquisition:** blocked by each blocker reason: held, fence, MOVED leftovers, unresolved OWNED, unsettled deletion.
  - signup returns 409 and is audited;
  - rename confirm returns 409, and nothing is written.
- **Deletion:**
  - the purge refuses a record bound to another account (`account_purge_held`);
  - the purge deletes OWNED rows by `user_id` only.
- **`before_flush`:** refuses a write naming a released address. SQLite logic only.

### Task 6.2: `_address_blockers`, `_lock_address(db, addr, shared)`, `AddressEvent` writes, the `before_flush`/`after_begin` listeners (here)

### Task 6.3: wire the acquisition check into `_create_oauth_user` and admin create-user; bind deletion work (`_soft_delete_account`, `run_deletion_maintenance`, `purge_personal_data` signature) (here)

## Commit 7: rename sweep + cutover gate (stage f)

### Task 7.1: tests
- **Sweep:** MOVED rows moved; matches re-sorted; master key re-wrapped.
  - A failed unwrap aborts the rename with nothing written.
  - Leftover data under the new address returns 409.
  - HISTORY is untouched.
- **Gate:** each failing check keeps the confirm at 409.
- **#92's `test_the_rename_is_switched_off_as_shipped`:** replaced by "renames are refused until the cutover gate passes".

### Task 7.2: `_move_account_email` + `account_cutover_status` + the call in `confirm_admin_email_change`; set `ADMIN_EMAIL_RENAME_ENABLED = True` (here)

## Commit 8: wallets (stage e, owner change 6)

### Task 8.1: tests
- v1 and v2 both verify.
- v2 is written only with `GOYO_WALLET_SEAL=v2`.
- The reseal:
  - converts verified wallets;
  - **refuses a wallet with a bad signature** (reported `tampered`, row byte-identical);
  - leaves quarantined wallets alone.
- The invariant is reported.
- Moving `user_id` on a v2 wallet breaks its seal.

### Task 8.2: `_coin_signature_v2`, version dispatch in `_coin_row_verified`/`_seal_coin_row`, `reseal_wallets` under `_lock_vault`, startup call; `_get_coin_row` by `user_id` (here)

## Commit 9: Postgres race tests

### Task 9.1: `backend/test_account_ownership_races.py`, in the `test_coin_races` style, skipped without `GOYO_TEST_POSTGRES_URL`
- **(a)** A writer that read the old address before a rename flushes after it: refused, and no row is left under the old address.
- **(b)** A writer flushing first holds the shared lock: the rename waits, then moves the row.
- **(c)** Two signups for one fenced address: one 409, at most one account.
- **(d)** A concurrent second wallet insert for one `user_id`: `IntegrityError`, one wallet.
- **(e)** The reseal racing a coin payout: the invariant holds and every wallet verifies.

## Commit 10: production check + CI + docs

### Task 10.1: `.claude/workflow/account-id-ownership/prod-check.md`
Read-only SQL:
- **Before deploy:**
  - per-table counts of rows that would be owned, unowned or quarantined, by reason;
  - addresses with no account;
  - old-format rename audit rows;
  - audit coverage start;
  - duplicate owners;
  - unsettled deletion records, and whether they're bound;
  - signups that would be blocked;
  - the vault invariant;
  - wallet seal counts.
- **After deploy:** the same, plus the `ownership_reviews` list, and the reviewed UPDATE templates for assigning a quarantined row.

### Task 10.2: CI and map
- CI: add both test files to the pytest line.
- `CODEBASE_MAP.md`: new module, tables and columns.

### Task 10.3: verify and review
- Full CI list (expect the baseline plus the new tests).
- `/code-review high`, with `review.md`.
- PR against `fix/admin-email-change`, listing every function touched and the recommended merge order.
