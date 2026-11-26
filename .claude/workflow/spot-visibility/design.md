# Spot visibility: one rule

## Problem

`GET /api/app/places/{id}/photos` listed every photo of a place id whatever its moderation
status. After moderation rejected a previously approved spot, its photos stayed publicly listable.
Check-in, rating and photo upload checked only that the place existed. The hours and trailheads
routes already had the right rule, written out inline twice.

## Approach

`_place_visible(place, caller_key)` is the one copy, used by hours, trailheads, the photo list,
check-in, rating and photo upload:
- **approved:** everyone;
- **pending:** its submitter (`created_by`);
- **anything else:** a 404, as if the spot didn't exist.

Contributors keep a separate authenticated path to their own content:
- **Photo list:** on a hidden spot it returns only the signed-in caller's own photos (or a 404
  when they have none), so they can find them.
- **Replace and delete:** these go by ownership alone, as before.

**Upload:** visibility is asked again after the file is stored, under the check-in lock. A spot
rejected mid-upload refuses the photo and queues the file for deletion.

Rejected:
- *A new `/me/photos` endpoint.* The existing list plus the edit routes already make that path,
  and the app needs no change.
