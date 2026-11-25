# Owner-scoped requests follow the token's account: design

## Problem

The owner's report (2026-11-25, verbatim): "Private reads can resolve to the wrong account when legacy
emails differ only by case. The ownership guard compares lowercased addresses, but the saved-itinerary
handler resolves the account ID from the spelling in the request. The resolver explicitly supports two
legacy accounts whose emails differ only by case. If such a pair exists, the guard can approve one
account while the handler queries the other account's private itineraries."

Reproduced before the fix (`test_owner_case_collision.py`, 22 of 23 red). Accounts were A
`Case-x@Pair.test` and B `case-x@pair.test`.

- **A's token with B's spelling** got B's itineraries, saved places, ratings, progress, login devices,
  referral code, profile (name, phone, address, DOB), travel and notification prefs, username status
  and learned preference profile. It could also write all of them.
- **A's token with A's own spelling** still got B's progress (visits, wallet), login devices and
  referral code. Those handlers lower-cased the caller first, and `_account_id` resolves the exact
  lower-case spelling to B.
- **The planner** lower-cased the token's address. A's plans were ranked on B's learned tastes and
  recorded against B.
- **Body actors** (visit claim, login event, photo, avatar) went through `require_self`. It made the
  same lower-cased comparison.

## Approach

One rule: **an owner-scoped read or write uses the account id the bearer token is bound to**
(`bearer_account`). An address still carried in the URL, query or body must name that same account,
or the request gets the 401 the guard has always given. The request's spelling never chooses between
two accounts.

- **`_caller_account(request, db, email=None)`** is new. It returns the users row by the token's id,
  or 401. If `email` is given, it must name that account.
- **`_addresses_name_account(db, addresses, sub, uid)`** checks the address. The token's own spelling
  passes with no query. Any other spelling passes only if `_account_id` resolves it to `uid`. So a
  legacy `Joe@x` account the app addresses as `joe@x` keeps working when it has no twin, and its twin's
  spelling never does.
- **`OwnershipGuardMiddleware`** keeps the request's spellings. It still requires the lower-cased
  equality, and now also requires `_addresses_name_caller`. That covers every `/api/app` and
  `/api/connect` route at once, including the Connect routes whose rows are keyed by address.
- **`require_self`** makes the same check, for actors in the body or a form.
- **Fail-closed sessions (#91) are kept.** A database error while binding raises
  `SessionCheckUnavailable` (503), and the middleware answers it with `session_unavailable_response()`.
- **Address-keyed helpers** (wallet, level, progress, learning) still take an address. Routes now pass
  `me.email`, the account's own `users.email`. That is safe because `_account_id` tries the exact
  spelling first and `users.email` is unique, so a row's own address resolves to that row. A source
  test stops a route from passing them a request's address.

Rejected:
- **Exact-spelling comparison in the guard.** It would break legacy mixed-case accounts the app
  addresses in lower case, and still leave the handlers that lower-case.
- **Changing every helper's signature to take a uid.** It is a much larger diff through the coin
  code, which is race-tested only on Postgres, for no extra safety given the exact-first invariant.
- **A normalised unique index now.** The owner said to check for collisions first. With a pair
  present it would fail to build, and the startup migration swallows that error.

## Route inventory (before → after)

| Route | Before: owner from | After |
|---|---|---|
| GET `/api/app/users/{email}/itineraries` (report) | `_require_account_id(path)` | `_caller_account(...).id` |
| POST `/api/app/users/{email}/itineraries` | `_require_account_id(path)`; learning by path | token id; learning by `me.email` |
| DELETE `/api/app/users/{email}/itineraries` | `_require_account_id(path)` | token id |
| GET `/api/app/users/{email}/saved-places` | `_require_account_id(path)` | token id |
| POST `/api/app/users/{email}/saved-places/{id}` | `_require_account_id(path)`; learning by path | token id; `me.email` |
| DELETE `.../saved-places/clear`, `.../saved-places/{id}` | `_require_account_id(path)` | token id |
| GET `/api/app/users/{email}/ratings` | `_require_account_id(path)` | token id |
| POST `/api/app/places/{id}/rate?user_email=` | `_require_account_id(lower(query))` | token id, query must name it |
| POST `/api/app/places/{id}/visit` (body) | `_require_account_id(lower(body))` | token id; progress by `me.email` |
| GET `/api/app/users/{email}/progress` (visits + wallet) | `user_progress(lower(path))` | `user_progress(me.email)` |
| POST `/api/app/places/{id}/photos` (form) | `_require_account_id(lower(form))` | token id |
| POST `/api/app/login-events` (body) | `_require_account_id(lower(body))` | token id |
| GET `/api/app/users/{email}/login-events` | `_require_account_id(lower(path))` | token id |
| POST `/api/app/feedback` | token id, else `_account_id(sub)` | token id only (the fallback was dead) |
| POST `/api/app/itinerary/plan` | `lower(bearer_email)` → learned profile + record | the token's account's `users.email` |
| GET `/api/app/user/{email}/preference-profile` | `User.email == path`, `learned_profile(path)` | token row; `learned_profile(me.email)` |
| GET/PUT `/api/app/user/{email}` | `User.email == path` | token row |
| GET `.../username-status`, PUT `.../username` | `User.email == path` | token row |
| GET/PUT `.../notification-prefs`, `.../travel-prefs` | `User.email == path` | token row |
| GET `/api/app/users/{email}/referral` | `User.email == lower(path)` | token row (Referral rows by its lower-cased address) |
| GET `/api/app/home?email=` | `User.email == query` (country fallback) | token row |
| POST `/api/app/user/profile-image` (form) | `User.email == form` | token row |
| GET `/api/connect/profile/{email}` | `User.email == path` (last name, phone) | token row |
| PUT `/api/connect/profile/{email}` | `User.email == path` (DOB, name sync) | token row |
| GET `/api/connect/notifications/{email}` | `User.email == path` (in-app pref) | token row |
| every other `/api/app`, `/api/connect` route naming an actor | guard: lower-cased equality | guard: equality **and** the spelling names the token's account |

These are already token-bound and unchanged: the share link, the visit-photo replace/delete/list
routes (`_visit_photo_caller`), and the itinerary update/delete by id (`require_owner`).

`connect_profile_details` stays as it is. Its `{email}` is a subject: a profile handle resolved by
`_resolve_subject`, gated by the match check.

## MOVED tables: the lower-cased key belongs to the account it resolves to

Connect, support, push, blocks, referrals, Nearby and the live socket's channel key their rows by the
**lower-cased** address. For the pair `Case@x` / `case@x`, that key is letter for letter B's own
address. Rows A wrote under it cannot be told from B's, so A reading or writing there is reading or
writing B's. The code review found these still open after the first pass, among them A's logout
re-issuing a token for B.

**The rule (`_key_is_callers`).** A lower-cased key is usable only by the account `_account_id`
resolves it to: the twin that holds it exactly, or a lone mixed-case account with no twin. Any other
account gets **403** ("This sign-in shares its email address with another GoYo account…"), not a 401,
because the app ends a session on a 401 and the account's id-owned data is fine. Where it applies:

- **`require_self`**, which returns that key to its callers: support, deletion requests,
  reset-password, Connect body routes and mesh reports.
- **The guard, for every `/api/connect` path.**
- **`_bearer_key`**, for push register/unregister, Nearby's `_caller` and pending-spot visibility
  (there it is non-strict: treated as signed out).
- **The websocket**: `_socket_session_live` binds the path spelling and its channel key.
- **Referral friends**: the list is empty for an account whose key is a twin's.
- **The id-owned body routes** (visit claim, login events, visit photo, avatar) dropped `require_self`
  for `_caller_account`, which is the stronger actor check. A keeps its id-owned data during
  remediation.

`logout` now locks the users row **by the token's id**. It used `User.email == lower(sub)`, so A's
logout revoked B, and with `reissue` it returned a token minted for B's account. `reset-password`
passed `lower(email)` to `require_self` and then looked up `User.email == lower`, which is B's row.
It still demanded that row's current password, so it was not a takeover without B's password. The
new binding refuses it outright, and a test pins that.

`_too_young_for_connect` and `_nearby_eligible` read the account exact-first (`_account_id`) instead
of `.first()` over `lower(email)`, which could read the twin's date of birth.

So while a pair exists, the account that is not the key's holder cannot use Connect, support, push or
Nearby. That is deliberate ("keep ambiguous accounts separate during remediation"), and remediation
lifts it.

## Case collisions: check and remediation

- **The check.** `backend/case_collision_check.py` is read-only: a READ ONLY transaction, and it never
  imports main. For each address held by more than one account once case and spaces are ignored, it
  lists every account and what it owns. Exit status 1 means pairs were found. The same SQL is in
  `prod-check.md` for the Supabase editor. It has not been run against production. That is the
  owner's to do.
- **No index yet.** `ux_users_email_lower` (`lower(email)`) is deliberately not added. It is the
  follow-up once the check prints "No users rows share an address".
- **Remediation is the owner's, one pair at a time, nothing merged automatically.** For each pair:
  1. Decide which account is the person's. Look at the sign-in method, `joined`, recent
     `login_events`, and which one holds the wallet and trips.
  2. **The other account holds nothing.** Soft-delete it through the admin panel's normal deletion.
     That files a `deleted_accounts` record and the 30-day restore window.
  3. **Both hold data.** Keep them separate. There is no traveller-account rename in the app; #92's
     flow is for admin logins only. So this is a hand-run, reviewed transaction (template C in
     `prod-check.md`). It gives the account that is not the person's usual one a distinct address
     (for example a `+legacy` alias they control), sets `email_since` and bumps `token_version`, so
     its sessions end. Owned rows stay with each account because they go by id. Shared lower-cased
     MOVED rows (prod-check query 3) need a decision per row, recorded in `ownership_reviews` like
     #99's quarantine. Nothing is merged, and no row is moved between accounts automatically.
  4. Re-run the check. Add the normalised unique index only when it is clean.

## Risks & unknowns

- **One extra small query in the guard.** It runs only when a request's spelling differs from the
  token's own. The app normally sends the address it signed in with, so this is rare.
- **The token's cached account id is now load-bearing.** `_caller_account` loads the row by the id in
  `_TOKEN_VERSIONS`, which can be up to 30 s old. Production cannot hand an address to a new account
  inside that window (`ADDRESS_REUSE_FENCE_S`). Tests that delete and re-create users must clear the
  cache, as #99's note already says. Three test files did not, and were fixed.
- **Routes that returned 404 for a missing users row now return 401.** This only happens when a valid
  token names a row that is gone, which #91 already treats as 401 at decode.
- **It is unknown whether production has any pairs.** The check answers that.
