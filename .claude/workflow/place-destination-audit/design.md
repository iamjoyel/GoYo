# Place & destination audit trail — design

Approved 2026-10-05 in chat, including the contributor fix.

## Problem

Spot (place) and Top Destination edits and deletes leave no record, yet they release images:
the same path that cost National Museum of Scotland its photo (iamjoyel/GoYo#16). #17 audited
highlights only. While reading the code, a second bug turned up: `update_admin_place` writes
every `PlaceCreateSchema` field, and the dashboard never sends `created_by`. So every admin
edit of a traveller's spot reset its contributor to `None`. The traveller lost the credit on
their Connect profile (`contributions`), and a later rejection would notify nobody.

## Approach

- Same shape as highlights. Each route takes `actor: str = Depends(admin_actor)` before `db`
  and calls `_audit` after its commit:
  - `place_create` / `place_update` / `place_delete`
  - `destination_create` / `destination_update` / `destination_delete`
  - Deletes are warnings.
- Generalise `_highlight_changes` into `_audit_changes(row_id, before, after, fields)`:
  - The `fields` spec is `(key, label, render)`.
  - `render=None` logs long text as "<label> edited" rather than copying it into the trail.
  - `None` and `""` count as the same value, because the dashboard sends `''` for an empty
    description or image where the row holds `None`, and an untouched save must read
    "no changes".
  - Highlights keep their exact current output (pinned by #17's tests).
- Place snapshot covers:
  - name, lat, lon, image, description (edited), paid, 24 hours, opens, closes
  - seed rating and seed count
  - categories (sorted names) and contributor
- Contributor fix: `update_admin_place` writes only the fields the request sent
  (`exclude_unset=True`, and `category_ids` only when sent). This was first done for
  `created_by` alone, then widened in review: it's recurring bug shape 6, rebuilding from
  defaults. The hours/seed validator always sets its four fields, so they behave as before.

Rejected: auditing in a SQLAlchemy `before_flush` listener. It has no actor, and it would also
fire for app-side writes (submissions, rating recalcs) that aren't admin actions.

## Scope

In: the six admin CRUD routes in `backend/main.py`, the `created_by` preservation, and tests.

Out:
- Place review and hours (already audited as `place_approved`/`place_rejected` and
  `place_hours_update`).
- App-side submissions.
- The dashboard (the audit filter is data-driven).

## Data & API changes

None. There's a new injected dependency, and request and response shapes are unchanged. One
behaviour change: an admin place edit no longer clears `created_by`. Production has 0 spots
with a contributor today (33 approved, all `created_by` NULL), so nothing to restore.

## Risks & unknowns

- Direct callers of these route functions must pass `actor`/`db` by keyword (only
  `test_image_variants.py` does).
- Float coordinates are compared after the route's own `round(…, 4)`, so a re-save at the same
  spot reads "no changes".
