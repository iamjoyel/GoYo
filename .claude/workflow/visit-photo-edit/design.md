# Edit, replace and delete visit photos — design

## Problem
After completing (checking in at) a spot, a traveller can add up to three visit photos on the
spot card, but a photo cannot be changed once it is up. A blurry shot, the wrong picture, or one
they no longer want public stays there for good. The owner asked (2026-11-22): "make it [so] users
can edit or reupload or delete photos they add after completing a spot. upto 3 photos added by
user can editable and deletable".

## What exists today
- `POST /api/app/places/{id}/photos` (`add_visit_photo`): `require_self` on the `user_email` form
  field, a check-in required, a count-then-insert limit of 3 per account per spot (400 past it),
  `save_upload_image(file, personal=True)` (the audit #10 size/pixel checks, audit #20 still
  re-encode, #96 animation rebuild). No rate limit on it at all (audit #11 covered planning,
  search, geo, support, feedback, telemetry, not uploads).
- The limit is racy: two simultaneous uploads at 2 photos both pass the count and land 4 rows.
- `GET …/photos` echoes `user_email` only on the caller's own rows (by `user_id`, from the token).
- The app: `PlaceSheetDeps.fetchPhotos/uploadPhoto`, implemented twice (Explore's
  `_fetchPlacePhotos`/`_uploadVisitPhoto` and `PlaceSheetDeps.standalone`), both straight
  `ImagePicker` with no crop; `myPhotoCount` compares `user_email` strings; a failed fetch
  returns `[]` (shape #2: a failure reads as "no photos").

## Approach
**Backend** (`backend/main.py`, the visit-photo block):
- `PUT /api/app/places/{place_id}/photos/{photo_id}` (multipart `file`) replaces the file of one
  photo **in place**: same row, same id, so it keeps its position (the wall is ordered by id).
- `DELETE /api/app/places/{place_id}/photos/{photo_id}` removes it.
- Both take the actor from the bearer token (`bearer_account` → account id). No token → 401;
  a photo that is not the caller's, or not at that spot, → 404 "Photo not found" (never says
  whose it is). Ownership is `VisitPhoto.user_id == uid`; legacy/quarantined rows have no
  matching id and so are nobody's to edit.
- The replaced or deleted file goes through `enqueue_media_deletion` in the same transaction
  that drops its reference (original + `_md`/`_th` keys via `media_object_keys`), then
  `_run_media_job_now` after the commit. A file another row still shows (a visit photo promoted
  to the spot's own image) is left alone by `enqueue_media_deletion`'s in-use check (shape #16).
- Races: replace/delete lock the photo row `FOR UPDATE` and read the old URL under the lock, so
  two replaces never orphan a file. Add locks the caller's `PlaceVisit` row `FOR UPDATE` and
  re-counts after the upload, so the 3 limit holds under concurrency. The upload itself happens
  before the lock (no network I/O under a row lock); if the re-check then refuses, or the
  photo vanished meanwhile, or the commit fails, the new upload is queued for deletion.
- Limit message: 400 "You've added 3 photos of this spot, the most there can be. Replace or
  delete one to add another." (stays 400 so builds in the field keep showing `detail`).
- Rate limit: one `_ration("visit_photo", …)` shared by add and replace, 30 an hour per account.
  Delete is not rationed (it costs nothing and must always work).
- GET adds `"mine": true|false`. The app uses it to decide editability; `user_email` stays as it
  is for builds in the field.

**App** (`flutter_app`):
- New `lib/services/visit_photos.dart`: one implementation of fetch / add / replace / delete,
  used by both Explore and the standalone deps (removes the duplicate). Fetch returns `null` on
  failure, so the sheet keeps the list it has instead of showing none.
- Add and Replace go through `PhotoCrop.pick` with a new `PhotoShape.visit` (free aspect, up to
  1600 px, JPEG 85): the crop flow PR #30 added, which also fixes HEIC and EXIF rotation.
- `place_sheet.dart` photos section only: each of the traveller's own photos (`mine`) gets a
  small edit badge and a long-press; both open the house `ActionPopover` (Replace photo, Delete
  photo in red, last), anchored to the photo. Delete asks again in a second popover whose header
  says it cannot be undone. Replace keeps the old photo on screen until the server says yes; on
  any failure the old one stays and a snack says it was not changed.
- The add button is hidden at 3 and replaced by a caption: "3 of 3 photos added. Long-press one
  to replace or delete it." The count is the `mine` count.

Rejected: delete-then-add as "replace" (loses the position, and a failed add after a successful
delete loses the photo — shape #2); a separate edit screen (a menu of two actions is a popover
in this app).

## Scope
In: the two routes, the add-route race and rate limit, `mine` on GET, the app service, the
photos section of the spot card, `PhotoShape.visit`, tests.
Out: the Share button / `_sharePlace` / `/p/<id>` (another session, feat/share-place), admin
moderation of visit photos, captions, reordering.

## Touched surfaces
- backend: `main.py` (visit-photo block ~10350–10400 only), new `test_visit_photo_edit.py`,
  `.github/workflows/ci-backend.yml` (one test name added to the pytest line).
- flutter_app: new `lib/services/visit_photos.dart`, `lib/services/photo_crop.dart`
  (`PhotoShape.visit`), `lib/widgets/place_sheet.dart` (deps fields + photos section only),
  `lib/explore_page.dart` (`_fetchPlacePhotos`/`_uploadVisitPhoto` delegate), new
  `test/place_sheet_photos_test.dart`.

## Data & API changes
No schema change. New routes:
- `PUT /api/app/places/{place_id}/photos/{photo_id}` multipart `file` → `{"status":"replaced","id","image_url"}`
- `DELETE /api/app/places/{place_id}/photos/{photo_id}` → `{"status":"deleted","id"}`
- `GET …/photos` items gain `"mine": bool`.

## Risks & unknowns
- `share-place` edits `place_sheet.dart` too (the Share button in the same Row as the photo
  button). This change keeps to the photo button and the photo wall; textual conflicts, if any,
  are in neighbouring lines.
- Old app builds keep working: they never call the new routes, and the add route's shape is
  unchanged.
- The new rate limit is per worker in memory, like every limiter here.
