# Offline Connect history scoped to the account — review

`/code-review high` over the working tree, 2026-11-09. 8 findings: none
Critical by the workflow's definition once fixed, though #1 would have
reintroduced the identity leak this change exists to close.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `mesh_service.dart` `disable()`: `active` stayed true and the announce/link timers kept running across `await stopRadio()`. During sign-out, an inbound write opened a link and its handshake re-read the identity, and `MeshCrypto` cached account A's seed before the wipe, so B would handshake as A. | Fixed: `active = false` and the timer cancels now come before the await. Test: "sign-out goes quiet before the radio has finished stopping", shown red against the old order. |
| 2 | Major (altitude) | `mesh_crypto.dart`: the key-pair cache was independent of the stored seed, so any reload in the sign-out window kept a stale identity. | Fixed: the pair is reused only while prefs still hold the seed it came from (`_pairSeed`). The generation counter is removed. Test: "the identity follows the stored seed" (no `forget()` call). |
| 3 | Major | `enable()` bail-outs forgot only the identity. A start overtaken by a soft session end had already loaded A's connections and blocks, and `settleEndedSession` wipes prefs but not memory. | Fixed: one `_forgetAccount()` (identity, contacts, blocks), shared by `signOut` and both bail-outs. No test: `enable()` needs the permission plugin, which the harness cannot drive. |
| 4 | Minor | `offline_store.dart`: a save already on its way at account deletion could recreate the deleted file. | Fixed: deleted files are never reopened in this run (`_deleted`). The deletion test was extended. |
| 5 | Minor | `_current()` awaited an async hash between reading prefs and switching files, so a stale call could close the newer account's file. | Fixed by #6: the hash is synchronous, so nothing awaits between the read and the switch. |
| 6 | Minor (reuse) | Async `cryptography` Sha256 where `package:crypto` (sync, a direct dependency) fits. | Fixed. |
| 7 | Nit | `forgetAccount` was inserted under `resetForTest`'s doc comment in `mesh_blocks.dart`. | Fixed. |
| 8 | Nit (efficiency) | `dropLegacy()` costs two platform calls on every launch. | Skipped: cheap, and a done-flag in prefs would be wiped by sign-out anyway. |

The other race guards were each shown red with their guard removed:
- the `_refreshThreads` epoch check;
- the `loadThreads` checks after seeding and after the pending read;
- the generation checks in `NearbyContacts.load`, `NearbyContacts.seedOnce`
  and `MeshBlocks.load`.

After the fixes:
- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: 1,338 passed. The baseline was 1,319 at dfeb003, and this
  branch adds 19.
