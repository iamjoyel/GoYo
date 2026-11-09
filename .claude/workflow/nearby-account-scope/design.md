# Offline Connect history scoped to the account — design

## Problem
Offline Connect (code name Nearby) keeps its chat history in one SQLite file,
`goyo_offline.db`, with no account column, and sign-out never touches it. On a
phone two people share, account B opens Offline Connect and sees account A's
conversations, before and after a restart. Sign-out also leaves the service
running in memory: A's conversations, A's verified peer keys, A's connections
and blocks, A's X25519 identity (cached in `MeshCrypto`) and the Bluetooth
radio itself all carry on into B's session. B would advertise and handshake as
A, and the next save of B's connections or blocks writes A's lists into B's
prefs.

## Approach
**One database file per account.** `OfflineStore` resolves the signed-in
account on every call (prefs `user_email`, trimmed and lower-cased, the same
normalisation as `SessionGuard._sameAccount`) and routes to
`goyo_nearby_<sha256(account)[0:32]>.db`. Signed out, reads are empty and
writes are dropped. The account is read live rather than bound at sign-in, so
there is no binding to forget: sign-out (`prefs.clear()`), the soft session
end (`SessionGuard` removes `user_email`) and a restart all land on the right
file with no extra call. The file name is a hash, so the email is not written
into the file system.

**Legacy file: dropped, not migrated.** The rows in `goyo_offline.db` carry no
account. On a phone used by two accounts they are mixed, and nothing tells
whose they are. Migrating them to the account signed in at upgrade gives A's
conversations to B in exactly the case the report describes, the case where B
is the one signed in. The identity seed was also wiped at every sign-out, so
one file can span several identities. The cost of dropping is that a
single-account phone loses its offline chat history once. That history is
local-only and was never backed up by GoYo. The connections list lives in
prefs and is kept, so nobody becomes a stranger again. The file is deleted at
app start.

**Sign-out detaches Offline Connect.** The new `MeshService.signOut()` runs
its memory half synchronously, before the first await. That matters because
`_logOut` calls it right before `prefs.clear()`. The memory half:
- switches the service off;
- bumps an account epoch, so an `enable()`, `loadThreads()` or thread refresh
  already in flight cannot repopulate memory;
- clears conversations, peer keys, sightings, routes and seen ids;
- forgets the identity (`MeshCrypto.forget()` plus the service's own copy);
- resets `NearbyContacts` and `MeshBlocks` in memory, so the next load
  re-reads prefs.

It then stops the radio through the existing `disable()`. It is called from
`_logOut`, from `_releaseSession` (the soft end) and from account deletion.
Account deletion also deletes that account's history file.

Alternatives rejected:
- An `account` column in one file: every query must remember the filter, and
  it cannot be tested without an FFI SQLite this repo does not have.
- Binding the store at sign-in: one missed path (the soft end, restore at
  launch) leaks again.
- Migrating the legacy file: see above.

## Scope
In: `offline_store.dart`, `mesh_service.dart` (`signOut`, the epoch guard),
`mesh_crypto.dart` (`forget`), `nearby_contacts.dart` and `mesh_blocks.dart`
(`forgetAccount`), the three sign-out paths in `main.dart` and
`login_security_page.dart`, and tests.

Out:
- `connect_page.dart` (open PR iamjoyel/GoYo#68).
- `MeshReportQueue`: its queued reports carry the reporter's email and are
  rejected for anyone else.
- A per-account identity seed: `prefs.clear()` already removes it at
  sign-out.

## Touched surfaces
flutter_app only:
- `lib/services/offline_store.dart`, `mesh_service.dart`, `mesh_crypto.dart`,
  `nearby_contacts.dart`, `mesh_blocks.dart`
- `lib/main.dart` (`main`, `_releaseSession`, `_logOut`)
- `lib/login_security_page.dart` (account deletion)

## Data & API changes
- On disk: `goyo_offline.db` is deleted, and the new per-account
  `goyo_nearby_<hash>.db` files are created at schema version 5. No backend
  change.
- The `MeshHistory` interface is unchanged.

## Risks & unknowns
- It cannot be checked on a real phone here: emulators have no BLE. The radio
  stop goes through the same `disable()` the switch uses.
- A query that resolved A's file just before sign-out still completes for its
  caller. The account epoch in `MeshService` drops its result.
