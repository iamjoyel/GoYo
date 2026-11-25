# Owner-scoped requests follow the token's account: review

`/code-review high` ran on the working tree after the first green pass. It found 8 issues. All are
resolved below, and each fix has a test that fails on the original `main.py`. I swapped the HEAD copy
in to check that, then restored the fixed one.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Critical (reported as important) | **MOVED-table keys.** Support, Connect, push, Nearby and referral friends still used the lower-cased address, which for a pair is B's own spelling. A read B's support thread with A's own spelling. **`logout` locked `User.email == lower(sub)`:** A's logout revoked B and, with `reissue`, returned a token minted for B's account. | Fixed. `_key_is_callers`/`_bearer_key` give a 403 for the account that does not hold the key, in `require_self`, the guard for `/api/connect`, push, Nearby and pending-spot visibility. `logout` locks by the token's id. Tests: logout, push, support/Connect, referral. On the old code they fail with `token_version 1 != 0`, push registered, B's message returned, and `friends_joined 1`. |
| 2 | Critical (reported as important) | **The websocket compared lower-cased addresses.** Handshakes skip the guard, so A's token could listen on B's channel. | Fixed. `_socket_session_live(token, spelled)` binds the spelling and the channel key. Test: both of A's spellings close with 1008, and B still opens. |
| 3 | Major | **Seven CI tests broke.** `connect_notifications` got a new positional parameter, and two fixtures had stale or old-shaped token caches. | Fixed in the tests. test_connect_limits passes a real authed request and clears `_TOKEN_VERSIONS` after deleting users. test_trailheads_api clears it in `_wipe`. test_session_fail_closed `_warm` uses #99's 4-tuple. |
| 4 | Major (pre-existing) | **The Connect age gate and Nearby eligibility could read the twin's DOB.** Both used `.first()` over `lower(email)`. | Fixed. They read exact-first through `_account_id`. Test: A adult and B a minor each get their own answer. |
| 5 | Minor | **Home 401'd for an `email` without '@'.** | Fixed. The profile-country fallback only runs for an address the guard checked. |
| 6 | Minor | **The route inventory skipped `@app.websocket`.** | Fixed. `/ws/connect` is included and asserted. |
| 7 | Minor | **A tautological rating assertion.** | Fixed. Each pass now asserts both accounts' exact ratings. |
| 8 | Minor | **The binding check mapped every exception to 503.** | Fixed. It catches `SQLAlchemyError` only. |

No critical findings remain open.

## Not changed, on purpose

- **No normalised unique index.** See design.md and prod-check.md section D. It waits until the
  production check is clean.
- **Admin routes** (`/api/admin/*`) look users up by the address an admin typed. That is a different
  actor and out of scope. The admin guard itself matches `User.email == sub` exactly.
- **`_ration`** keys its rate-limit bucket by the lower-cased address. A pair shares one allowance.
  That is harmless.
