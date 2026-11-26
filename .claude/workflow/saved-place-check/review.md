# Saved-place check — code review (/code-review high, 2026-11-26)

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `save_user_place` IntegrityError branch answered 404 when the insert clashed on `_user_place_uc` (a legacy row under the same address) while the spot still existed | Fixed: 404 only when the place is gone, else `already_saved`; `test_a_unique_clash_while_the_spot_exists_stays_already_saved` (red on 8711721, green after) |
| 2 | Major (app) | `GuestStore.migrateToAccount` keeps any non-200 id, so a guest-saved spot that is now hidden or deleted is re-posted (404) on every sign-in | Fixed in this PR (app part needs the next build): `GuestStore._spotGone` drops a spot on the route's own `{"detail":"Place not found"}` 404, never on a bare 404; three tests in `guest_migration_test.dart`, two red before the fix. SavedSpotsStore needed nothing: a refused signed-in save is rolled back and never replayed |
| 3 | Pre-existing | GET saved-places still lists ids of spots rejected after they were saved | Deferred: separate product question |
| 4 | Nit | The startup check accepts any key from saved_places to places, whatever its ON DELETE rule | No change: refusing an existing key would re-add one under the same name and fail every start; the admin delete removes saved rows itself either way |
| 5 | Nit | The Postgres fixture's TRUNCATE ... CASCADE empties every place-keyed table in the shared CI database | Documented in the fixture; every Postgres module truncates its own tables first |
| 6 | Pre-existing | place_saved behaviour events for deleted spots are kept | No change: they expire with the event stream; prod-check query 4 counts them |

No critical findings.
