# Session-end race — code review (high, inline)

| # | Severity | Where | Finding | Outcome |
|---|---|---|---|---|
| 1 | Major | `session_guard.dart` `_end` | The conditional token clear awaited the keystore delete before the session keys were removed, so a sign-in in that gap kept its token but lost its address and account id. | **Fixed:** `SessionTokenStore.clearIfHeld` compares and clears synchronously, and the key removals start in the same step (prefs update their copy at once). |
| 2 | Major | `profile_cache.dart` `refresh` | Making `refresh` async (to read the session) broke two pinned contracts: overlapping refreshes share one Future, and a reply after sign-out still reaches whoever asked. | **Fixed:** `refresh` is synchronous again. `forgetInFlight()` (called from `AccountCaches.clearBeforeWipe`) cuts in-flight refreshes loose at every wipe, and only the disk write is checked against the session. |
| 3 | Nit | `session_token_store.dart` | `clear()`'s doc line had ended up on the new method. | **Fixed.** |
| 4 | Nit | `guest_store.dart`, `settings_service.dart` | On a pre-account-id install, adopting the id mid-flight changes the session stamp: one guest migration stops early, or one login event leaves no stamp. Both are retried next launch. | **Accepted**, documented on `AccountIdentity.session`. |
| 5 | Pre-existing | `session_guard.dart` `reportUnauthorized` | One check at a time: B's genuine 401 while A's stale check is out is dropped. B is noticed one request later and is never wrongly ended. | **Left.** |

No critical findings.
