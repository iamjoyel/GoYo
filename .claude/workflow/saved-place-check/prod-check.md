# Saved-place key — production checks (owner only, read-only)

Run in the Supabase SQL editor. Every query only reads; the `BEGIN READ ONLY`
wrapper makes Postgres refuse anything else. Nothing here was run against
production by Claude.

```sql
BEGIN READ ONLY;

-- 1. BEFORE DEPLOY: the rows the first start will delete -- a saved spot whose
--    place_id is NULL or names no spot. The startup log prints the same number:
--    "[schema] saved_places_place_id_fkey added; removed N orphaned saved_places row(s)".
SELECT count(*) AS orphaned_saved_places
FROM saved_places s
WHERE s.place_id IS NULL
   OR NOT EXISTS (SELECT 1 FROM places p WHERE p.id = s.place_id);

-- 2. AFTER DEPLOY: the key. Expect one row, confdeltype = 'c' (ON DELETE CASCADE).
--    No row means the start could not add it; the log says why
--    ("[schema] could not add saved_places_place_id_fkey: ..."), and the next
--    start tries again.
SELECT conname, confdeltype
FROM pg_constraint
WHERE contype = 'f'
  AND conrelid = 'saved_places'::regclass
  AND confrelid = 'places'::regclass;

-- 3. For information, not changed by this PR: saved rows on spots that exist
--    but are not approved (a spot rejected after it was saved stays saved).
SELECT p.status, count(*) AS saved_rows
FROM saved_places s
JOIN places p ON p.id = s.place_id
WHERE p.status IS DISTINCT FROM 'approved'
GROUP BY p.status;

-- 4. For information, not changed by this PR: place_saved learning events
--    about spots that no longer exist (they expire with the event stream).
SELECT count(*) AS place_saved_events_for_missing_spots
FROM behaviour_events b
WHERE b.event_type = 'place_saved'
  AND NOT EXISTS (SELECT 1 FROM places p WHERE p.id = b.place_id);

ROLLBACK;
```
