# Connect chat key race — review

`/code-review high` (crypto path) on the working tree, 2026-11-09.
No Critical findings.

| Sev | Finding | Outcome |
|---|---|---|
| Major | `main.py` `connect_chat_key`: `other` kept the match row's casing, and the new code writes the other side's ChatKey row under it. A mixed-case match email would get a stray second row when that person asks. | Fixed: `other` is compared and stored in lower case, like every other key row. Test `test_a_match_stored_in_mixed_case_still_gets_one_row_per_person`. |
| Minor | Their copy exists but will not open → a fresh key is minted for the caller, silently splitting the chat (pre-existing). | Kept the mint (refusing would lock the chat for good) but it now raises a critical `chat_key_unwrap_failed` audit naming the match. |
| Minor | `_existing_master_key` checked the row and then called `_master_key_for`, which would create and COMMIT a key if the row vanished in between, dropping the lock. | Fixed: one query, unwrapped directly; an unopenable row still refuses with the same critical audit and 500. |
| Minor | The Postgres race test built tokens and ran the token-version lookup after the barrier, spreading the threads out. | Fixed: all set-up runs before `gate.wait()`. |

The race test itself only runs in CI (postgres:16 service); there is no local
Postgres on this machine. The hermetic forced-interleaving test was red on
main (two different keys) and is green with the fix.
