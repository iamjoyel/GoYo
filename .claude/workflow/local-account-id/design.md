# Local data by account ID — design

## Problem
A reused email address could reopen another traveller's local data on the same phone. The Nearby
history file was named after a hash of the lower-cased address. After an automatic session end,
`SessionGuard.settleEndedSession` kept every local trip, queue and cache when the returning address
matched. Suppose account A is renamed or deleted elsewhere and account B later gets A's old
address. When B signs in on A's phone, B opens A's Nearby conversations and inherits A's trips,
queued visits, queued Nearby reports and Nearby identity.

## Approach
Every on-device partition and keep-decision uses the server's account ID, `users.id`.
- **Where the ID comes from.** The app takes the `uid` claim of the session token the server
  minted (#99 puts it in every token), cross-checked with the `id` the server returns beside it
  (`user.id` for Google, Apple and email sign-in, the profile `id` for a passkey). If the two
  disagree, the ID counts as unknown. The phone never derives an ID itself.
- **Where it is kept.** The ID goes in prefs as `account_id` at sign-in. It is adopted from the
  keystore token on the first read after an upgrade, and recorded on refresh when it is missing.
  It is removed with the other session keys when a session ends.
- **Unknown means locked.** If the ID is unknown, the app opens no Nearby file and keeps nothing
  across a session end. A legacy token without `uid` is renewed at once, so the ID becomes known.

Rejected:
- Asking `/api/auth/me` for the ID: there is no such route, and it would make every lookup wait
  on the network.
- Hashing ID + email: a renamed account would lose its own data.

## Scope
In scope, every store that is partitioned or kept by email:
1. `OfflineStore`: the Nearby history file is named by account ID.
2. `SessionGuard.settleEndedSession` and `_end`: this is the keep-or-wipe gate for everything in
   prefs.
3. `SessionGuard` renewal and 401 check: a token for another account ID is a mismatch.
4. `SessionTokenStore`: never hands out a token for a different account ID, and adopts the ID on
   upgrade.
5. `ConnectCrypto`: its keystore entries (master-key and chat-key caches, lock choice, grace)
   move from email names to account-ID names.
6. Passkey: one belonging to another account ID is cleared at sign-in, and is not refreshed with
   this account's token.

Out of scope:
- The in-flight race guards that compare the current `user_email`. After an automatic end, the
  old session's token is already refused, so a late reply carries no data.
- Server-side ownership (#99 and #109).

## Touched surfaces
flutter_app only:
- `lib/services/account_identity.dart` (new)
- `session_guard.dart`, `offline_store.dart`, `session_token_store.dart`, `connect_crypto.dart`,
  `passkey_store.dart`
- `login_page.dart`, `auth_service.dart` (`AuthResult.accountId`)

## Data & API changes
- New prefs keys: `account_id` (int) and `session_ended_account` (int).
- New Nearby file name: `goyo_nearby_account_<id>.db`.
- Legacy email-hash files `goyo_nearby_<sha256(email)[:32]>.db` are never opened. Deleting an
  account deletes its own ID file and the email-hash file of its current address. Nothing else
  deletes the legacy files.
- Legacy email-named keystore entries: the master-key cache and grace stamp are deleted when the
  account binds (they are caches, and the server holds the key). The lock choice under the old
  name is ignored, so the lock falls back to its default and asks once.

## Risks & unknowns
- Upgraders lose access to their existing Nearby history. Its owner cannot be established, so
  the file stays on disk, unopened.
- A session that ended before this build has no ID on record. The next sign-in wipes it, even
  for the same person.
- On a local dev backend, IDs can collide with production IDs on the same install, the same way
  emails could before.
