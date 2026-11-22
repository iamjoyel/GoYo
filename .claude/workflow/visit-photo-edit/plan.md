# Edit, replace and delete visit photos — plan

Gate note: the owner's request reached this session as a detailed brief from the session that
started it (limit, replace in place, delete, ownership by account id, durable deletion jobs, the
sanitising pipeline, popovers, tests first, PR without merge). That brief is the approved design;
`design.md` records it with what the code showed.

Build note: built in this session rather than one subagent per task. The change is one coherent
block in each of three files, and splitting it would put two agents in the same functions. The
review stages are covered by `/code-review high` (phase 6), which runs its own reviewers.

## Baseline (worktree at origin/main ab4c7d1, 2026-11-22)
- backend, the CI list with the workflow's env and R2/CF/Resend blanked: **2318 passed, 21
  skipped, 2 failed**. Both failures are pre-existing and local only, in `test_r2_client.py`
  (`test_config_checksums_only_when_required`, `test_put_object_is_a_plain_put_with_no_crc_trailer`):
  `TypeError: Got unexpected keyword argument 'request_checksum_calculation'`, because this
  machine has botocore 1.35.99 and CI installs the pinned newer one.
- flutter_app: `flutter analyze --no-fatal-infos` no issues; `flutter test` 1542 passed.

## Backend (`backend/`)
### Task 1 — tests first: `test_visit_photo_edit.py`
- Scratch SQLite DB, R2 / CF / Resend vars blanked, maintenance thread idled.
- Fixtures: two accounts with session tokens (`create_session_token(uid=, es=)`), an approved
  spot, a check-in for the owner.
- Cases: 4th add refused (400, message names replace/delete); replace by owner keeps id and order
  and queues the old keys (original + `_md` + `_th`) in `media_deletion_jobs`; replace / delete by
  another account → 404, row unchanged, no job; no token → 401; delete by owner removes the row
  and queues the keys; a file another row still shows is not queued; GET `mine` + `user_email`
  only for the owner; replace with a bad file → 400 and the old photo kept; the add re-check
  under the lock queues the fresh upload when it loses; rate limit 429.
- Register in `.github/workflows/ci-backend.yml` next to `test_media_erasure.py`.
- **Verify:** `pytest test_visit_photo_edit.py` fails on the missing routes (red).

### Task 2 — routes in `main.py` (visit-photo block only)
- `_VISIT_PHOTO_LIMIT = 3`, `_VISIT_PHOTO_ACCOUNT_LIMIT/_IP_LIMIT/_WINDOW_S` and `_ration`.
- `add_visit_photo`: ration, pre-check, upload, lock `PlaceVisit` FOR UPDATE, re-count, queue the
  upload on refusal; clearer limit message.
- `_my_visit_photo(db, request, place_id, photo_id, lock)`: bearer account → row or 404.
- `replace_visit_photo` (PUT) and `delete_visit_photo` (DELETE).
- GET adds `mine`.
- **Verify:** the new test file green; then the full CI list.

## App (`flutter_app/`) — apple-design skill loaded; popovers, soft.dart
### Task 3 — `lib/services/visit_photos.dart` + `PhotoShape.visit`
- `fetchVisitPhotos` (null on failure), `addVisitPhoto`, `replaceVisitPhoto`, `deleteVisitPhoto`,
  each returning a `VisitPhotoResult(ok, message)`; uploads take JPEG bytes from
  `PhotoCrop.pick(shape: PhotoShape.visit)`.
- `PhotoShape.visit`: free aspect (`locked: false`), 1600 px, quality 85.

### Task 4 — tests first: `test/place_sheet_photos_test.dart`
- Popover (Replace / Delete) only on photos with `mine: true`; long-press and the badge.
- Add hidden at 3 of mine, with the caption.
- Failed replace keeps the old photo (image path unchanged, snack says so).
- Delete asks to confirm; confirming calls delete and the photo goes.

### Task 5 — `place_sheet.dart` photos section + deps
- `PlaceSheetDeps.replacePhoto` / `deletePhoto` (optional, default to the service), fetch returns
  a nullable list (keep the old list on null), `myPhotoCount` from `mine`.
- The photo button hidden at 3 → caption; the wall's own tiles get the badge + long-press popover.
- Explore's and the standalone deps' fetch/upload delegate to the service.
- **Verify:** `flutter analyze --no-fatal-infos`, `flutter test`.

## Finish
- Full backend CI list, `flutter analyze`, `flutter test`, `/code-review high` → `review.md`.
- Commit (`git commit -F`), push, PR against main. No merge, no deploy.
