# Session token in secure storage — design

## Problem
The app kept the live session token (the 30-day bearer credential) in
`SharedPreferences` (`session_token`), written by sign-in and refresh and read
by every own-API request. Prefs are a plain XML/plist file, so anyone who can
read the app's preference files (a rooted or jailbroken phone, an unencrypted
backup, a debug build) can lift a working session. The biometric passkey's copy
of the same token already lives in the platform keystore.

## Approach
One small store, `lib/services/session_token_store.dart`, on
`flutter_secure_storage` with its own key (`goyo_session_token`, separate from
the passkey's `goyo_passkey_token`) and the same keystore options as
`PasskeyStore`. Every reader and writer goes through it.

- **In-memory cache.** Loaded once per process (one shared load for the dozen
  requests a cold start sends at once); writes and clears update the cache
  synchronously, before their keystore call, so the hot path in `secure_http`
  never touches the keystore after the first read. Keystore operations run
  one at a time, in call order.
- **Read failure is not "signed out".** A keystore read that throws raises
  `SessionTokenUnavailable` and caches nothing, so the next read tries again.
  SessionGuard treats it as "no verdict" (its renewal/verify paths already
  catch); secure_http sends the request without a token; `authHeaders()`
  returns `{}`.
- **Upgrade.** At the first load, a plaintext `session_token` is written to the
  keystore, read back, and deleted from prefs only when the read-back matches.
  Any failure keeps the plaintext copy and uses it, so the session keeps
  working, and the next start tries again.
- **Sign-in** writes only to the keystore (and removes any legacy copy). If the
  keystore refuses, the session works for this run from memory, the previous
  account's stored token is deleted, and nothing goes to plaintext.
- **Refresh** replaces the token only if the stored one is still the one it
  renewed (compare-and-set on the cache). A failed keystore write leaves the
  old, still-valid token stored.
- **Sign-out, account deletion, a server-ended session** clear both stores.
- **Account switch.** A sign-in overwrites the token; a token whose `sub` names
  another account than `user_email` is never returned by a load (and is
  deleted), so account A's token is never handed out while B is signed in.
- **iOS reinstall.** The Keychain survives an uninstall; NSUserDefaults does
  not. Chosen: a token must not survive a reinstall. The app is signed in only
  while prefs name an account (`user_email`), so a load that finds no account
  deletes any keystore token (and any plaintext one). That is the first-run
  marker: no account in prefs means no session, whatever the keychain holds.
  This also stops a guest's requests ever carrying a leftover token.

Rejected: a separate prefs marker (`prefs.clear()` at sign-out and at an
ended-session settle would remove it, and a later start would delete a live
token); a file marker (extra plugin I/O for the same answer); a plaintext
fallback on keystore failure (the exposure this closes).

## Scope
In: every `session_token` reader/writer in `flutter_app/lib/`, tests.
Out: the passkey's own legacy migration (`PasskeyStore._readToken` removes the
plaintext copy without checking the write) and the passkey token that also
survives an iOS reinstall in the Keychain (unreachable, since its metadata is
in prefs) — follow-ups.

## Touched surfaces
flutter_app only: `services/session_token_store.dart` (new),
`services/secure_http.dart`, `services/auth_service.dart`,
`services/session_guard.dart`, `services/connect_service.dart`,
`login_page.dart`, `login_security_page.dart`, `main.dart`; tests.

## Data & API changes
None on the server. Prefs key `session_token` is read only by the one-time
migration. New keystore key `goyo_session_token`.

## Risks & unknowns
- A keystore that refuses every write (rare) keeps an upgraded user on the
  plaintext copy until it works; a fresh sign-in on such a device lasts one run.
- iOS keychain reads before first unlock (background launch) throw; covered by
  the no-verdict rule.
