# Saved spots only for spots that exist — design

## Problem
`POST /api/app/users/{email}/saved-places/{place_id}` inserted and committed a
`SavedPlace` before looking the place up, so any integer could be saved: a spot
that never existed, a rejected one, or someone else's pending submission. The
row then fed `place_saved` behaviour (and, through it, the preference profile)
for a place nobody can see. `DELETE /api/admin/places/{id}` also left the
spot's saved rows behind, so every deleted spot became an orphaned saved id
(on SQLite the next spot given that id would even inherit the bookmarks).

## Approach
- The route looks the place up first and asks `_place_visible(place, caller)`
  (#118): approved for everyone, pending for its submitter, otherwise 404 with
  nothing written. Visibility is checked before the duplicate check, so a
  hidden spot answers 404 even to someone who saved it earlier.
- `saved_places.place_id` gets `REFERENCES places(id) ON DELETE CASCADE`.
  CASCADE, not a quarantine: deleting a spot already hard-deletes its ratings,
  visit photos and trailheads, and every other place-keyed table cascades. A
  bookmark of a deleted spot carries nothing the owner can see or restore, and
  Postgres ids are never reused, so there is nothing to keep it for.
- The model declares the key (fresh databases get it from `create_all`); an
  existing Postgres gets it from `_ensure_saved_places_place_fk`, run by
  `_run_additive_migrations` under the schema advisory lock. In one
  transaction: lock `saved_places`, delete the orphans (place_id NULL or no
  such place), add the constraint, log the count. A failure is logged, rolled
  back and retried on the next start.
- The admin delete removes the spot's saved rows itself, for SQLite.
- A save that loses a race with the spot's deletion hits the key: answered 404,
  not "already_saved".

Rejected: quarantining orphans (nothing to restore them to); NOT VALID +
VALIDATE (the table is small, and the orphans are deleted first anyway).

## Scope
In: the save route, the admin place delete, the FK + repair, tests, prod-check.
Out: `rate_app_place` / `recalc_place_rating` (another session); saved rows on
spots that are rejected later (still listed by GET; separate question); the
app's guest migration retrying a 404 forever (app follow-up).

## Other writers
Only `save_user_place` writes `SavedPlace` or `place_saved` behaviour. The
guest migration and the offline store both call that same route; trips write
`SavedItinerary` and `itinerary_*` behaviour, never a saved place.

## Risks
- `ALTER TABLE ... ADD CONSTRAINT` takes SHARE ROW EXCLUSIVE on both tables;
  bounded by `lock_timeout = 10s`, skipped and retried on failure.
